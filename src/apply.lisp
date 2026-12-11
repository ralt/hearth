(in-package :hearth)

(defvar *embedded-controller-files* nil
  "Alist of (relative-path . file-contents), populated by scripts/build.lisp before saving the executable.
It carries Hearth's source and Qlot lockfile so a binary-only installation can rebuild itself after Debian upgrades.")
(defvar *controller-package-fingerprint* nil
  "Hash of the installed Debian package inventory when scripts/build.lisp saved this executable.
Compared with the running VM's inventory to conservatively trigger a rebuild when shared libraries may have changed.")
(defvar *apply-state* nil)
(defvar *apply-root* nil)

(defun host-command (arguments &key directory (check t))
  (format t "~&; ~{~A~^ ~}~%" arguments) (finish-output)
  (multiple-value-bind (output error code)
      (uiop:run-program arguments :directory directory :output *standard-output*
                                  :error-output *error-output* :ignore-error-status t)
    (declare (ignore output error))
    (when (and check (not (zerop code)))
      (error "Command exited with status ~D: ~{~A~^ ~}" code arguments))
    code))

(defun state-path (relative) (merge-pathnames relative *apply-root*))

(defun controller-location (&optional (root *apply-root*))
  (let* ((record (merge-pathnames "controller-location.sexp" root))
         (path (if (probe-file record) (getf (read-observation record) :path) "/usr/local/bin/hearth")))
    (unless (member path '("/usr/bin/hearth" "/usr/local/bin/hearth") :test #'equal)
      (error "Invalid controller installation path: ~S" path))
    (pathname path)))

(defun save-apply-state (&rest properties)
  (loop for (key value) on properties by #'cddr do (setf (getf *apply-state* key) value))
  (write-observation (state-path "state.sexp") *apply-state*))

(defun write-text-file (path text &key (mode #o644))
  (ensure-directories-exist path)
  (uiop:with-temporary-file (:stream stream :pathname temporary
                            :directory (uiop:pathname-directory-pathname path) :keep t)
    (unwind-protect
         (progn (write-string text stream) (finish-output stream) (close stream)
                (sb-posix:chmod temporary mode)
                (uiop:rename-file-overwriting-target temporary (exact-target-pathname path)))
      (when (probe-file temporary) (delete-file temporary))))
  path)

(defun system-active-p (name)
  (zerop (nth-value 2 (uiop:run-program (list "systemctl" "is-active" "--quiet" name)
                                       :ignore-error-status t :output nil :error-output nil))))

(defun application-unit-name (name) (format nil "hearth-~A.service" name))

(defun managed-observation ()
  (let ((observed (observe-debian)))
    (when (probe-file (state-path "identity.sexp"))
      (setf (getf observed :name) (getf (read-observation (state-path "identity.sexp")) :name)))
    (setf (getf observed :administrators) (administrators-observation)
          (getf observed :ssh-ports) (ssh-listening-ports)
          (getf observed :ssh-protection) (ssh-protection-observation)
          (getf observed :firewall) (firewall-observation)
          (getf observed :routing) (routing-observation)
          (getf observed :services)
          (loop for prior in (getf *apply-state* :services)
                for copy = (copy-tree prior)
                do (setf (getf copy :running) (if (getf copy :static) (not (null (probe-file (getf copy :release))))
                                                (system-active-p (application-unit-name (getf copy :name)))))
                collect copy))
    observed))

(defun set-machine-name (name root)
  (let* ((hostname (machine-slug name))
         (identity (list :name name :hostname hostname))
         (path (merge-pathnames "identity.sexp" root)))
    (unless (equal hostname (string-trim '(#\Space #\Newline #\Return)
                                         (uiop:read-file-string #P"/etc/hostname")))
      (host-command (list "hostnamectl" "set-hostname" hostname)))
    ;; The restricted Git account reads the public machine name for SSH dispatch.
    (unless (and (probe-file path) (equal identity (read-observation path))
                 (= #o644 (logand #o777 (sb-posix:stat-mode (sb-posix:stat path)))))
      (write-observation path identity :mode #o644))
    identity))

(defun apt-command (&rest arguments)
  (let ((started (get-universal-time))
        (command (format nil "apt-get ~{~A~^ ~}" arguments)))
    (labels ((record (status &optional error)
               (when *apply-root*
                 (save-apply-state :package-operation
                                   (list :command command :started started :finished (unless (eq status :running) (get-universal-time))
                                         :status status :owner (sb-posix:getpid) :error error)))))
      (record :running)
      (handler-case
          (prog1
              (host-command (append '("env" "DEBIAN_FRONTEND=noninteractive" "NEEDRESTART_MODE=l"
                          "apt-get" "-y" "-o" "DPkg::Lock::Timeout=120"
                          "-o" "Dpkg::Options::=--force-confdef" "-o" "Dpkg::Options::=--force-confold")
                        ;; A partially failed refresh must not advance the
                        ;; successful-index timestamp while leaving stale lists.
                        (when (equal (first arguments) "update") '("--error-on=any"))
                        arguments))
            (when *apply-root*
              (cond ((equal (first arguments) "update") (save-apply-state :last-index-refresh (get-universal-time)))
                    ((member (first arguments) '("upgrade" "dist-upgrade") :test #'equal)
                     (save-apply-state :last-package-upgrade (get-universal-time)))))
            (record :success))
        (error (condition) (record :failed (princ-to-string condition)) (error condition))))))

(defun apt-source-files ()
  (append (when (probe-file #P"/etc/apt/sources.list") (list #P"/etc/apt/sources.list"))
          (directory #P"/etc/apt/sources.list.d/*.list")
          (directory #P"/etc/apt/sources.list.d/*.sources")))

(defun verify-debian-sources ()
  "Only official Debian archives are supported by the initial upgrade recipe."
  (dolist (path (append (apt-source-files)
                       (remove-if-not #'probe-file '(#P"/etc/apt/mirrors/debian.list"
                                                      #P"/etc/apt/mirrors/debian-security.list"))))
    (dolist (word (uiop:split-string (uiop:read-file-string path)
                                    :separator '(#\Space #\Tab #\Newline #\Return)))
      (when (or (uiop:string-prefix-p "http:" word) (uiop:string-prefix-p "https:" word)
                (uiop:string-prefix-p "mirror+" word) (uiop:string-prefix-p "file:" word))
        (unless (or (some (lambda (prefix) (uiop:string-prefix-p prefix word))
                          '("http://deb.debian.org/" "https://deb.debian.org/"
                            "http://security.debian.org/" "https://security.debian.org/"))
                    (member word '("mirror+file:/etc/apt/mirrors/debian.list"
                                   "mirror+file:/etc/apt/mirrors/debian-security.list"
                                   "mirror+file:///etc/apt/mirrors/debian.list"
                                   "mirror+file:///etc/apt/mirrors/debian-security.list") :test #'equal))
          (error "Release upgrade needs a recipe for this APT source: ~A (~A)." word path)))))
  (let ((held (string-trim '(#\Space #\Newline #\Return)
                           (uiop:run-program '("apt-mark" "showhold") :output :string))))
    (unless (zerop (length held)) (error "Release upgrade blocked by held packages: ~A" held))))

(defun configure-release-sources (target)
  (verify-debian-sources)
  (let ((backup (state-path "apt-before-upgrade/")))
    (ensure-directories-exist backup)
    ;; Preserve original files once; repeated reconciliation never replaces the
    ;; original recovery evidence with an already modified copy.
    (dolist (path (apt-source-files))
      (let ((saved (merge-pathnames (file-namestring path) backup)))
        (unless (probe-file saved) (uiop:copy-file path saved))))
    (write-text-file #P"/etc/apt/sources.list.d/hearth.sources"
                     (format nil "Types: deb~%URIs: https://deb.debian.org/debian~%Suites: ~A ~A-updates~%Components: main non-free-firmware~%Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg~%~%Types: deb~%URIs: https://deb.debian.org/debian-security~%Suites: ~A-security~%Components: main non-free-firmware~%Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg~%" target target target))
    (dolist (path (apt-source-files))
      (unless (equal (file-namestring path) "hearth.sources")
        (delete-file path)))))

(defun upgrade-release (from target)
  (unless (and (equal from "bookworm") (equal target "trixie"))
    (error "No release recipe for ~A to ~A." from target))
  (save-apply-state :phase :upgrading-release :release-from from :release-target target
                    :controller-rebuilt nil :reboot-after-upgrade t
                    :upgrade-boot (string-trim '(#\Newline) (uiop:read-file-string #P"/proc/sys/kernel/random/boot_id")))
  ;; Finish an interrupted dpkg transaction before attempting APT again.
  (host-command '("env" "DEBIAN_FRONTEND=noninteractive" "dpkg" "--force-confdef" "--force-confold" "--configure" "-a"))
  (configure-release-sources target)
  (apt-command "update")
  (apt-command "upgrade")
  (apt-command "dist-upgrade")
  (unless (equal (os-release-value "VERSION_CODENAME") target)
    (error "APT finished, but the observed Debian release is not ~A." target))
  (save-apply-state :phase :packages-upgraded :last-package-check (get-universal-time)))

(defun rebuild-controller ()
  ;; The VM need not have a development checkout. Restore the source/lockfile
  ;; bundle carried by this executable, then build it with the updated Debian
  ;; runtime and shared libraries. Lisp dependencies remain Qlot-pinned.
  (unless *embedded-controller-files*
    (error "This executable has no embedded source bundle for rebuilding the controller."))
  (let ((source (state-path "controller/source/")))
    (dolist (file *embedded-controller-files*)
      ;; Paths are relative to the build checkout; contents are embedded text,
      ;; so rebuilding does not depend on the original checkout still existing.
      (write-text-file (merge-pathnames (car file) source) (cdr file)))
    (host-command (list "env" (format nil "XDG_CACHE_HOME=~A" (state-path "controller/cache/"))
                        "sbcl" "--no-userinit" "--non-interactive" "--load" "scripts/build.lisp") :directory source)
    (let* ((target (controller-location))
           (new (make-pathname :type "new" :defaults target)))
      (ensure-directories-exist new)
      (uiop:copy-file (merge-pathnames "build/hearth" source) new)
      (sb-posix:chmod new #o755)
      (uiop:rename-file-overwriting-target new (exact-target-pathname target)))
    (save-apply-state :phase :controller-rebuilt :controller-rebuilt t)))

(defun ensure-service-user (service)
  (let ((user (service-user service)))
    (unless (zerop (host-command (list "id" "-u" user) :check nil))
      (host-command (list "useradd" "--system" "--no-create-home" "--shell" "/usr/sbin/nologin" user)))
    (when (service-state-directory service)
      (host-command (list "install" "-d" "-m" "0750" "-o" user
                          (service-state-directory service))))))

(defun source-revision (source)
  (let ((dirty (uiop:run-program (append '("git") (trusted-git-options source)
                                         '("status" "--porcelain" "--untracked-files=normal"))
                                 :directory source :output :string)))
    (unless (zerop (length dirty)) (error "Application source must be a clean Git checkout.")))
  (string-trim '(#\Newline #\Return)
               (uiop:run-program (append '("git") (trusted-git-options source) '("rev-parse" "--verify" "HEAD^{commit}"))
                                 :directory source :output :string)))

(defun build-service (service source revision input)
  (let* ((name (service-name service))
         (release (state-path (format nil "releases/~A/~A/" name input)))
         (marker (merge-pathnames ".hearth-built" release))
         (archive (state-path (format nil "~A-source.tar" name))))
    (ensure-service-user service)
    (unless (probe-file marker)
      (when (probe-file release) (uiop:delete-directory-tree release :validate t))
      (ensure-directories-exist release)
      (host-command (append '("git") (trusted-git-options source)
                            (list "archive" "--format=tar" (format nil "--output=~A" archive) revision)) :directory source)
      (unwind-protect
           (host-command (list "tar" "--extract" "--file" (namestring archive) "--no-same-owner"
                               "--directory" (namestring release)))
        (when (probe-file archive) (delete-file archive)))
      (host-command (list "chown" "-R" (service-user service) (namestring release)))
      (dolist (command (service-build service))
        (host-command (append (list "runuser" "-u" (service-user service) "--" "env" "HOME=/tmp"
                                    "PATH=/usr/local/bin:/usr/bin:/bin") command)
                       :directory (service-working-directory service release)))
      ;; Application users can execute the finished release, but cannot modify
      ;; its contents after the build or forge the build-complete marker.
      (host-command (list "chown" "-R" "root:root" (namestring release)))
      (write-text-file marker (format nil "~A~%" input)))
    release))

(defun service-working-directory (service release)
  (let ((working (truename (merge-pathnames (uiop:ensure-directory-pathname (service-directory service)) release))))
    (unless (uiop:subpathp working (truename release))
      (error "Service directory escapes its release through a symbolic link."))
    working))

(defun service-healthy-p (service)
  (when (null (service-run service))
    (return-from service-healthy-p
      (let ((prior (find (service-name service) (getf *apply-state* :services) :key (lambda (x) (getf x :name)) :test #'equal)))
        (and (getf prior :static) (getf prior :release) (probe-file (getf prior :release))))))
  (and (system-active-p (application-unit-name (service-name service)))
       (or (not (service-port service))
           (zerop (nth-value 2
                             (uiop:run-program (list "curl" "--fail" "--silent" "--max-time" "2"
                                                      (format nil "http://127.0.0.1:~D/" (service-port service)))
                                               :output nil :error-output nil :ignore-error-status t))))))

(defun activate-service (service release)
  (service-working-directory service release)
  (let* ((unit (application-unit-name (service-name service)))
         (path (merge-pathnames unit #P"/etc/systemd/system/"))
         (old (when (probe-file path) (uiop:read-file-string path))))
    (handler-case
        (progn
          (write-text-file path (render-service-unit service :release-root release))
          (host-command '("systemctl" "daemon-reload"))
          (host-command (list "systemctl" "enable" unit))
          (host-command (list "systemctl" "restart" unit))
          (unless (loop repeat 30 when (service-healthy-p service) return t do (sleep 1))
            (error "Health check failed for ~A." unit)))
      (error (condition)
        (if old (write-text-file path old) (when (probe-file path) (delete-file path)))
        (host-command '("systemctl" "daemon-reload") :check nil)
        (host-command (list "systemctl" (if old "restart" "stop") unit) :check nil)
        (error condition)))))

(defun apply-services (machine observed source revision)
  (dolist (service (machine-services machine))
    (let* ((input (build-input service observed revision (machine-release machine)))
           (prior (find (service-name service) (getf *apply-state* :services)
                         :key (lambda (x) (getf x :name)) :test #'equal)))
      (when (or (not (equal input (getf prior :build-input))) (not (service-healthy-p service)))
        (let ((release (build-service service source revision input)))
          (prepare-static-roots service release)
          (if (service-run service) (activate-service service release)
              (when (and prior (not (getf prior :static)))
                (host-command (list "systemctl" "disable" "--now" (application-unit-name (service-name service))))))
          (save-apply-state :services
                            (cons (list :name (service-name service) :build-input input
                                         :configuration (service-data service) :release (namestring release)
                                         :static (null (service-run service)))
                                  (remove (service-name service) (getf *apply-state* :services)
                                          :key (lambda (x) (getf x :name)) :test #'equal)))))
      (let ((record (find (service-name service) (getf *apply-state* :services)
                          :key (lambda (x) (getf x :name)) :test #'equal)))
        (when (and (getf record :release)
                   (not (equal (service-locations service) (getf (getf record :configuration) :locations))))
          (prepare-static-roots service (pathname (getf record :release))))
        (unless (equal (getf record :configuration) (service-data service))
          (setf (getf record :configuration) (service-data service))
          (save-apply-state :services (getf *apply-state* :services))))))
  (dolist (prior (copy-list (getf *apply-state* :services)))
    (unless (find (getf prior :name) (machine-services machine) :key #'service-name :test #'equal)
      (unless (getf prior :static)
        (host-command (list "systemctl" "disable" "--now" (application-unit-name (getf prior :name)))))
      ;; Keep release directories and state; stopping a service is not data deletion.
      (save-apply-state :services (remove prior (getf *apply-state* :services))))))

(defun apply-configuration (configuration source &key (state-root #P"/var/lib/hearth/") (reboot t))
  "Apply a trusted configuration to this dedicated Debian host. Requires root.
The caller must deliberately choose this entry point; planning never calls it."
  (unless (zerop (sb-posix:geteuid)) (error "Applying a machine configuration requires root."))
  (let* ((*apply-root* (uiop:ensure-directory-pathname (truename (ensure-directories-exist
                                                                                (uiop:ensure-directory-pathname state-root)))))
         (*apply-state* (if (probe-file (state-path "state.sexp"))
                            (read-observation (state-path "state.sexp")) nil))
         (machine (load-configuration configuration))
         (revision (source-revision source)))
    ;; POSIX advisory locking releases automatically on crash or reboot.
    (with-open-file (lock (state-path "apply.lock") :direction :output :if-exists :append :if-does-not-exist :create)
      (sb-posix:lockf (sb-sys:fd-stream-fd lock) sb-posix:f-tlock 0)
      (unwind-protect
           (handler-case
               (let* ((observed (managed-observation))
                      (plan (make-plan machine observed :revision revision))
                      (open (maintenance-open-p (machine-maintenance machine)))
                      (target (machine-release machine))
                      (upgrading (or (not (equal target (getf observed :release)))
                                     (and (getf *apply-state* :release-target)
                                          (not (getf *apply-state* :controller-rebuilt)))))
                      (missing (set-difference (required-packages machine) (mapcar #'first (getf observed :packages)) :test #'equal))
                      (controller-rebuilt-now nil))
                 (when (plan-blockers plan) (error "Blocked: ~{~A~^; ~}" (plan-blockers plan)))
                 (when (administrators-needed-p machine (administrators-observation))
                   (apply-administrators machine *apply-root*))
                 (check-firewall-management-access (machine-firewall machine))
                 ;; Tighten policy even when unrelated package work must wait
                 ;; for off-hours. Bootstrap installs nftables before handing
                 ;; management to this loop.
                 (when (and (find "nftables" (getf observed :packages) :key #'first :test #'equal)
                            (firewall-needed-p (machine-firewall machine) (firewall-observation)))
                   (apply-firewall (machine-firewall machine)))
                 (when (and (or upgrading missing) (not open))
                   (save-apply-state :phase :waiting-for-maintenance)
                   (return-from apply-configuration :deferred))
                 (when (machine-name machine) (set-machine-name (machine-name machine) *apply-root*))
                 (when upgrading
                   (upgrade-release (or (getf *apply-state* :release-from) (getf observed :release)) target)
                   (rebuild-controller))
                 (when (and open (not upgrading)
                            (>= (- (get-universal-time) (getf *apply-state* :last-package-check 0)) (* 24 60 60)))
                   (apt-command "update") (apt-command "upgrade")
                   (save-apply-state :last-package-check (get-universal-time)))
                 (when missing
                   (apt-command "update") (apply #'apt-command "install" missing))
                 (when (firewall-needed-p (machine-firewall machine) (firewall-observation))
                   (apply-firewall (machine-firewall machine)))
                 (when (ssh-protection-needed-p (machine-ssh-protection machine) (ssh-protection-observation))
                   (apply-ssh-protection (machine-ssh-protection machine)))
                 (let ((after (managed-observation)))
                   ;; Compare against the inventory captured when THIS image
                   ;; was built, not merely before/after this APT invocation.
                   ;; This also retries a rebuild interrupted on an earlier run.
                   ;; All packages participate for now, including unrelated ones.
                   (when (and (not upgrading)
                              (not (equal *controller-package-fingerprint*
                                          (digest-data (getf after :packages)))))
                     (rebuild-controller)
                     (setf controller-rebuilt-now t))
                   (setf observed after))
                 (save-apply-state :phase :applying-services :desired-revision revision)
                 (apply-services machine observed source revision)
                 (when (routing-needed-p machine (routing-observation))
                   (save-apply-state :phase :configuring-routing)
                   (apply-routing machine))
                 (save-apply-state :phase :ready :active-revision revision :last-error nil
                                   :generation (plan-generation (make-plan machine (managed-observation) :revision revision)))
                 (let* ((boot (string-trim '(#\Newline) (uiop:read-file-string #P"/proc/sys/kernel/random/boot_id")))
                        (pending (and (getf *apply-state* :reboot-after-upgrade)
                                      (equal boot (getf *apply-state* :upgrade-boot)))))
                   (when (and (getf *apply-state* :reboot-after-upgrade) (not pending))
                     (save-apply-state :reboot-after-upgrade nil :phase :verified-after-reboot))
                   (when (and reboot (or pending (getf observed :reboot-required)))
                     ;; Recheck wall time at the last possible moment: a long
                     ;; upgrade must not carry a reboot beyond the window.
                     (if (maintenance-open-p (machine-maintenance machine))
                         (progn (save-apply-state :phase :reboot-requested)
                                (host-command '("systemctl" "reboot")))
                         (save-apply-state :phase :waiting-for-reboot)))
                   (when (and controller-rebuilt-now (not pending)
                              (probe-file #P"/etc/systemd/system/hearth.service"))
                     (host-command '("systemctl" "try-restart" "--no-block" "hearth.service"))))
                 :ready)
             (error (condition)
               (save-apply-state :last-error (princ-to-string condition))
               (error condition)))
        (sb-posix:lockf (sb-sys:fd-stream-fd lock) sb-posix:f-ulock 0)))))
