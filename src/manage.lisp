(in-package :hearth)

(defvar *management-running* nil)
(defvar *notification-socket* nil)
(defvar *notification-thread* nil)
(defvar *reconciliation-thread* nil)
(defvar *reconciliation-lock* (sb-thread:make-mutex :name "hearth reconciliation"))
(defvar *reconciliation-waiters* (sb-thread:make-waitqueue :name "hearth reconciliation notifications"))
(defvar *reconciliation-pending* t)

(defun request-reconciliation ()
  (sb-thread:with-mutex (*reconciliation-lock*)
    (setf *reconciliation-pending* t)
    (sb-thread:condition-notify *reconciliation-waiters*)))

(defun control-path (root) (namestring (merge-pathnames "control.sock" root)))

(defun receive-control-byte (socket)
  (let ((buffer (make-array 1 :element-type '(unsigned-byte 8))))
    (multiple-value-bind (received count) (sb-bsd-sockets:socket-receive socket buffer 1)
      (unless (= count 1) (error "Incomplete controller notification."))
      (aref received 0))))

(defun notify (&key (state-root #P"/var/lib/hearth/"))
  "Signal the running controller through its local notification socket."
  (let ((socket (make-instance 'sb-bsd-sockets:local-socket :type :stream)))
    (unwind-protect
         (progn
           (sb-bsd-sockets:socket-connect socket (control-path (uiop:ensure-directory-pathname state-root)))
           (sb-bsd-sockets:socket-send socket (make-array 1 :element-type '(unsigned-byte 8) :initial-element 1) 1)
           (unless (= (receive-control-byte socket) 1) (error "Controller did not acknowledge notification.")))
      (sb-bsd-sockets:socket-close socket)))
  :queued)

(defun notification-loop ()
  (loop while *management-running* do
    (handler-case
        (let ((client (sb-bsd-sockets:socket-accept *notification-socket*)))
          (unwind-protect
               (sb-sys:with-deadline (:seconds 2)
                 (let ((byte (receive-control-byte client)))
                   (when (= byte 1)
                     (request-reconciliation)
                     (sb-bsd-sockets:socket-send client (make-array 1 :element-type '(unsigned-byte 8) :initial-element 1) 1))))
            (sb-bsd-sockets:socket-close client)))
      (error (condition)
        (when *management-running* (format *error-output* "~&Notification error: ~A~%" condition))))))

(defun checkout-revision (root repository revision)
  (let ((checkout (merge-pathnames (format nil "checkouts/~A/" revision) root)))
    (unless (probe-file (merge-pathnames ".git" checkout))
      (ensure-directories-exist (merge-pathnames "checkouts/" root))
      (host-command (append '("git") (trusted-git-options repository)
                            (list "--git-dir" (namestring repository) "worktree" "add" "--detach"
                                  (namestring checkout) revision))))
    checkout))

(defun reconcile-repository ()
  (let* ((root *management-root*) (repository (merge-pathnames "repository.git/" root))
         (revision (handler-case (repository-head repository) (uiop:subprocess-error () nil))))
    (unless revision
      (setf *management-status* (list :phase :waiting-for-first-push))
      (return-from reconcile-repository nil))
    (let* ((checkout (checkout-revision root repository revision))
           (configuration (merge-pathnames "hearth.lisp" checkout)))
      (setf *management-status* (list :phase :reconciling :desired-revision revision)
            *configuration* (effective-machine (load-configuration configuration))
            *configuration-path* configuration)
      (let* ((*apply-root* root)
             (*apply-state* (when (probe-file (state-path "state.sexp")) (read-observation (state-path "state.sexp")))))
        (setf *current-plan* (make-plan *configuration* (managed-observation) :revision revision)))
      (let ((result (apply-configuration configuration checkout :state-root root)))
        (when (probe-file (merge-pathnames "identity.sexp" root))
          (setf *machine-name* (getf (read-observation (merge-pathnames "identity.sexp" root)) :name)))
        (setf *management-status* (list :phase result :desired-revision revision
                                        :journal (read-observation (merge-pathnames "state.sexp" root))))
        (let* ((*apply-root* root)
               (*apply-state* (read-observation (state-path "state.sexp"))))
          (setf *current-plan* (make-plan *configuration* (managed-observation) :revision revision)))))))

(defun reconciliation-delay ()
  ;; Wait for notifications, while also checking outstanding work after errors
  ;; and at the maintenance deadline. A missed hook is never the only chance.
  (if *configuration*
      (let* ((now (local-time:now))
             (window (machine-maintenance *configuration*)))
        (if (maintenance-open-p window now) 60
            (max 1 (min 3600 (- (local-time:timestamp-to-unix (next-maintenance window now))
                                (local-time:timestamp-to-unix now))))))
      3600))

(defun reconciliation-loop ()
  (loop while *management-running* do
    (let ((started (get-internal-real-time)))
      (count-statistic :reconciliations)
      (unwind-protect
           (handler-case (reconcile-repository)
             (error (condition)
               (count-statistic :reconciliation-errors)
               (setf *management-status* (list :phase :failed
                                              :desired-revision (getf *management-status* :desired-revision)
                                              :error (princ-to-string condition)))
               (format *error-output* "~&Reconciliation failed: ~A~%" condition)))
        (set-statistic :last-reconciliation-seconds (/ (- (get-internal-real-time) started)
                                                      (float internal-time-units-per-second)))))
    (sb-thread:with-mutex (*reconciliation-lock*)
      (unless *reconciliation-pending*
        (sb-thread:condition-wait *reconciliation-waiters* *reconciliation-lock*
                                  :timeout (reconciliation-delay)))
      (setf *reconciliation-pending* nil))))

(defun stop-management ()
  (setf *management-running* nil *stop-management-hook* nil)
  (request-reconciliation)
  (when *notification-thread*
    (when (sb-thread:thread-alive-p *notification-thread*) (sb-thread:terminate-thread *notification-thread*))
    (setf *notification-thread* nil))
  (when *notification-socket*
    (sb-bsd-sockets:socket-close *notification-socket*) (setf *notification-socket* nil))
  (when (and *management-root* (probe-file (control-path *management-root*)))
    (delete-file (control-path *management-root*))))

(defun manage (&key (state-root #P"/var/lib/hearth/") (port 7474) (swank-port 4005))
  (unless (zerop (sb-posix:geteuid)) (error "Machine management requires root."))
  (setf *management-root* (uiop:ensure-directory-pathname state-root)
        *management-running* t *reconciliation-pending* nil)
  (ensure-directories-exist *management-root*)
  (when (probe-file (merge-pathnames "identity.sexp" *management-root*))
    (setf *machine-name* (getf (read-observation (merge-pathnames "identity.sexp" *management-root*)) :name)))
  (unless (probe-file (merge-pathnames "repository.git/HEAD" *management-root*))
    (error "Initialize the managed repository with hearth bootstrap first."))
  (let ((path (control-path *management-root*)))
    (when (probe-file path)
      ;; Do not unlink the endpoint of another running controller.
      (let ((live (handler-case (progn (notify :state-root *management-root*) t) (error () nil))))
        (when live (error "Another Hearth controller owns ~A." path)))
      (delete-file path))
    (setf *notification-socket* (make-instance 'sb-bsd-sockets:local-socket :type :stream))
    (sb-bsd-sockets:socket-bind *notification-socket* path)
    (let ((group (git-transport-group *management-root*)))
      (when group (sb-posix:chown path 0 group))
      (sb-posix:chmod path (if group #o660 #o600)))
    (sb-bsd-sockets:socket-listen *notification-socket* 8))
  (handler-case
      (progn
        (serve nil :port port :swank-port swank-port)
        (setf *stop-management-hook* #'stop-management
              *notification-thread* (sb-thread:make-thread #'notification-loop :name "hearth Git notifications")
              *reconciliation-thread* (sb-thread:make-thread #'reconciliation-loop :name "hearth machine caretaker")))
    (error (condition) (stop-management) (stop-server) (error condition)))
  *http-server*)

(defun initial-machine-configuration (name release ports &optional keys)
  (format nil "(in-package :hearth-user)~%~%;; List the domains your apps and Debian tools need under :outgoing.~%(machine :name ~S :release ~S~%~A~A :firewall (firewall :incoming '(~{(:tcp ~D)~^ ~})~%                     :outgoing '((\"deb.debian.org\" :tcp 80 443)~%                                 (\"security.debian.org\" :tcp 443)~%                                 (\"debian.pool.ntp.org\" :udp 123))))~%"
          name release (if *bootstrap-volume*
                           (let ((*print-case* :downcase))
                             (format nil " :data-volume (data-volume ~S ~S~@[ :backup (s3 ~{~S ~S~^ ~})~])~%"
                                     (first *bootstrap-volume*) (second *bootstrap-volume*)
                                     (getf *bootstrap-volume* :backup))) "")
          (if keys (format nil " :administrators '~S~%" keys) "") ports))

(defun bootstrap-repository (root repository name release &optional keys)
  (unless (handler-case (repository-head repository) (uiop:subprocess-error () nil))
    (let ((checkout (merge-pathnames "initial-configuration/" root)))
      (ensure-directories-exist checkout)
      (host-command (list "git" "init" "-b" "main" (namestring checkout)))
      (write-text-file (merge-pathnames "hearth.lisp" checkout)
                       (initial-machine-configuration name release (ssh-listening-ports) keys))
      (host-command '("git" "add" "hearth.lisp") :directory checkout)
      (host-command '("git" "-c" "user.name=Hearth" "-c" "user.email=hearth@localhost"
                       "commit" "-m" "Give this pet a name and explicit network policy") :directory checkout)
      (host-command (list "git" "push" (namestring repository) "HEAD:main") :directory checkout)))
  (load-configuration (merge-pathnames "hearth.lisp" (checkout-revision root repository (repository-head repository)))))

(defun bootstrap-install (name root key-source public-keys)
  "Install Hearth on a dedicated Debian VM. Existing root SSH access is retained."
  (unless (zerop (sb-posix:geteuid)) (error "Bootstrapping a machine requires root."))
  (unless name (error "Every pet needs a name. Use hearth bootstrap --name Maple."))
  (validate-machine-name name)
  (observe-debian)
  (let* ((repository (merge-pathnames "repository.git/" root)) (machine nil))
    (unless (and (uiop:absolute-pathname-p root) (single-line-p (namestring root)))
      (error "State root must be an absolute single-line path."))
    (ensure-directories-exist root)
    (set-machine-name name root)
    ;; These Debian packages supply both bootstrap tools and the source/runtime
    ;; needed to rebuild this single executable after an OS upgrade.
    (let* ((*apply-root* root)
           (*apply-state* (when (probe-file (state-path "state.sexp")) (read-observation (state-path "state.sexp")))))
      (apt-command "update")
      (install-helpers)
      (install-new-packages '("lvm2" "e2fsprogs" "python3" "git" "curl" "ca-certificates" "sbcl" "build-essential" "libssl-dev"
                                       "nftables" "dnsmasq-base" "fail2ban" "python3-systemd" "openssh-server")))
    (bootstrap-volume root (or *bootstrap-volume* (data-volume)))
    (unless (probe-file (merge-pathnames "HEAD" repository)) (initialize-repository repository))
    (let* ((*apply-root* root))
      (setf machine (bootstrap-repository root repository name (os-release-value "VERSION_CODENAME") (public-key-lines public-keys)))
      (setf machine (record-bootstrap-configuration root repository machine name (public-key-lines public-keys)))
      (check-firewall-management-access (machine-firewall machine))
      (apply-firewall (machine-firewall machine))
      (apply-ssh-protection (machine-ssh-protection machine)))
    (let* ((current (truename sb-ext:*runtime-pathname*))
           (target (cond ((equal (namestring current) "/usr/bin/hearth") #P"/usr/bin/hearth")
                         ((probe-file (merge-pathnames "controller-location.sexp" root)) (controller-location root))
                         (t #P"/usr/local/bin/hearth")))
           (temporary (make-pathname :type "new" :defaults target)))
      (write-observation (merge-pathnames "controller-location.sexp" root) (list :path (namestring target)))
      ;; Copy the image actually executing, even if an older daemon replaced
      ;; its pathname while this upgrade waited for the apply lock.
      (ensure-directories-exist temporary)
      (host-command (list "install" "-m" "0755" (format nil "/proc/~D/exe" (sb-posix:getpid)) (namestring temporary)))
      (uiop:rename-file-overwriting-target temporary (exact-target-pathname target)))
    (install-git-transport root repository key-source public-keys)
    (when (machine-administrators machine) (apply-administrators machine root))
    (write-text-file #P"/etc/systemd/system/hearth.service"
                     (format nil "[Unit]~%Description=Hearth machine caretaker~%After=network-online.target hearth-firewall.service hearth-data.service~%Requires=hearth-data.service~%AssertPathIsMountPoint=/srv/hearth~%Wants=network-online.target~%Requires=hearth-firewall.service~%~%[Service]~%Type=simple~%ExecStart=~A manage --state-root ~A~%Restart=on-failure~%RestartSec=5~%KillMode=control-group~%TimeoutStopSec=180~%~%[Install]~%WantedBy=multi-user.target~%"
                             (unit-argument (namestring (controller-location root))) (unit-argument (namestring root))))
    (host-command '("systemctl" "daemon-reload"))
    (host-command '("systemctl" "enable" "hearth.service"))
    (host-command '("systemctl" "restart" "hearth.service"))
    (format t "~&~A has a home with Hearth.~%Git: git@YOUR-SERVER:~A~%Administrator public keys: ~A~%"
            name (machine-repository-name name) key-source)
    :ready))

(defun bootstrap (&key name volume (state-root #P"/var/lib/hearth/") git-authorized-keys)
  "Bootstrap or migrate without changing repository history or root SSH keys."
  (unless (zerop (sb-posix:geteuid)) (error "Bootstrapping a machine requires root."))
  (let* ((root (uiop:ensure-directory-pathname state-root))
         (identity (merge-pathnames "identity.sexp" root)))
    (unless (and (single-line-p (namestring root)) (uiop:absolute-pathname-p root))
      (error "State root must be an absolute single-line path."))
    (ensure-directories-exist root)
    (with-open-file (lock (merge-pathnames "apply.lock" root) :direction :output
                            :if-exists :append :if-does-not-exist :create)
        (sb-posix:lockf (sb-sys:fd-stream-fd lock) sb-posix:f-lock 0)
        (unwind-protect
             (let* ((repository (merge-pathnames "repository.git/" root))
                    (revision (when (probe-file (merge-pathnames "HEAD" repository))
                                (handler-case (repository-head repository) (uiop:subprocess-error () nil))))
                    (machine (when revision (load-configuration (merge-pathnames "hearth.lisp" (checkout-revision root repository revision)))))
                    (display-name (or name (when (probe-file identity) (getf (read-observation identity) :name))
                                      (when machine (machine-name machine)))))
               (unless display-name (error "Every pet needs a name. On first bootstrap, use --name NAME."))
               (validate-machine-name display-name)
               ;; Validate keys before changing SSH or stopping the controller.
               (multiple-value-bind (key-source public-keys)
                   (if (and (not git-authorized-keys) machine (machine-administrators machine))
                       (values (namestring *administrator-keys-file*) (validate-git-public-keys (administrator-keys-text machine)))
                       (bootstrap-key-source root git-authorized-keys))
                 (let ((*bootstrap-volume* (or volume (when machine (machine-data-volume machine))))
                       (running (system-active-p "hearth.service")))
                   (when running (host-command '("systemctl" "stop" "hearth.service")))
                   (handler-case (bootstrap-install display-name root key-source public-keys)
                     (error (condition)
                       (when running (host-command '("systemctl" "start" "hearth.service") :check nil))
                       (error condition))))))
          (sb-posix:lockf (sb-sys:fd-stream-fd lock) sb-posix:f-ulock 0)))))

(defun shell-word (value)
  "Quote a literal generated hook argument. Client commands never reach this."
  (with-output-to-string (stream)
    (write-char #\' stream)
    (loop for char across value do
      (if (char= char #\') (write-string "'\"'\"'" stream) (write-char char stream)))
    (write-char #\' stream)))
