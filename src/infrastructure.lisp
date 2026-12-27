(in-package :hearth)

(defparameter *helper-directory* #P"/usr/local/lib/hearth/")
(defvar *bootstrap-volume* nil)

(defun helper-command (file &rest arguments)
  (append (list "/usr/bin/python3" (namestring (merge-pathnames file *helper-directory*))) arguments))

(defun configure-apt-schedule (&optional (file #P"/etc/apt/apt.conf.d/99-hearth-offline"))
  ;; apt.systemd.daily can otherwise install upgrades or clean the
  ;; downloaded archives between staging and the offline boot.
  (let ((policy (format nil "APT::Periodic::Enable \"0\";~%APT::Periodic::Unattended-Upgrade \"0\";~%")))
    (unless (and (probe-file file) (equal (uiop:read-file-string file) policy))
      (write-text-file file policy))))

(defun install-helpers ()
  (configure-apt-schedule)
  (dolist (name '("volume.py" "backup.py" "offline.py"))
    (let ((text (cdr (assoc (concatenate 'string "src/" name) *embedded-controller-files* :test #'equal))))
      (unless text (error "Missing embedded ~A." name))
      (write-text-file (merge-pathnames name *helper-directory*) text))))

(defun install-unit (name text)
  (let ((file (merge-pathnames name #P"/etc/systemd/system/")))
    (unless (and (probe-file file) (equal (uiop:read-file-string file) text))
      (write-text-file file text)
      (host-command '("systemctl" "daemon-reload"))
      t)))

(defun local-guest-p () (probe-file #P"/etc/hearth/local"))

(defun verify-volume (volume)
  (host-command (apply #'helper-command "volume.py" "verify"
                       (unless (local-guest-p) (list (volume-source volume))))))

(defun bootstrap-volume (root volume)
  (install-helpers)
  (let ((repository (merge-pathnames "repository.git" root)))
    (when (and (probe-file repository)
               (not (sb-posix:s-islnk (sb-posix:stat-mode (sb-posix:lstat repository)))))
      (error "Existing repository outside the data volume. Bootstrap requires a fresh host."))
    (host-command (helper-command "volume.py" "init" (volume-source volume)))
    (ensure-directories-exist #P"/srv/hearth/repository.git/")
    (write-observation (merge-pathnames "storage.sexp" root)
                       (list :source (volume-source volume)) :mode #o644)
    (install-unit "hearth-data.service"
                  "[Unit]
Description=Attach and verify Hearth storage
After=local-fs.target
Before=hearth.service
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/bin/python3 /usr/local/lib/hearth/volume.py mount
[Install]
WantedBy=multi-user.target
")
    (host-command '("systemctl" "enable" "--now" "hearth-data.service"))
    (unless (probe-file repository)
      (unless (zerop (host-command (list "test" "-L" (namestring repository)) :check nil))
        (sb-posix:symlink "/srv/hearth/repository.git" repository)))
    (unless (equal (sb-posix:readlink repository) "/srv/hearth/repository.git")
      (error "Unexpected repository location."))))

(defun disable-automatic-cluster ()
  ;; Debian normally creates an unrelated cluster on the root filesystem.
  (write-text-file #P"/etc/postgresql-common/createcluster.d/hearth.conf"
                   (format nil "create_main_cluster = false~%")))

(defun prepare-provider-packages (machine)
  (when (some #'postgresql-p (machine-services machine)) (disable-automatic-cluster))
  (when (some #'valkey-p (machine-services machine))
    (when (system-active-p "valkey-server.service")
      (error "Stop the unmanaged Valkey instance before provisioning."))
    (unless (probe-file #P"/etc/systemd/system/valkey-server.service")
      (host-command '("systemctl" "mask" "valkey-server.service")))))

(defun socket-access (provider machine)
  ;; A fresh RuntimeDirectory is private on every boot. Only declared
  ;; consumers receive search permission, without directory listing rights.
  (let ((users (when machine
                 (loop for app in (machine-applications machine)
                       when (find (provider-name provider) (service-connects-to app)
                                  :key #'connection-name :test #'equal)
                         collect (service-user app)))))
    (with-output-to-string (out)
      (format out "RuntimeDirectoryMode=0700~%")
      (when users
        (format out "ExecStartPost=+/usr/bin/setfacl -m ~{u:~A:--x~^,~} /run/hearth-~A~%"
                users (provider-name provider))))))

(defun pg-path (db) (format nil "/srv/hearth/services/~A/data" (provider-name db)))
(defun pg-socket (db) (format nil "/run/hearth-~A" (provider-name db)))

(defun pg-command (db &rest args)
  (append (list "runuser" "-u" "postgres" "--" "psql" "-XAt" "-v" "ON_ERROR_STOP=1"
                "-h" (pg-socket db) "-d" "postgres") args))

(defun pg-query (db query &optional database)
  (string-trim '(#\Newline)
               (uiop:run-program (apply #'pg-command db (append (when database (list "-d" database))
                                                               (list "-c" query)))
                                 :directory #P"/" :output :string :error-output *error-output*)))

(defmethod provider-healthy-p ((db postgresql))
  (and (system-active-p (provider-unit (provider-name db)))
       (ignore-errors (equal "1" (pg-query db "SELECT 1")))))

(defmethod render-provider-unit ((db postgresql) release &optional machine)
  (format nil "[Unit]
Description=Hearth PostgreSQL ~A
Requires=hearth-data.service
After=hearth-data.service
AssertPathIsMountPoint=/srv/hearth
[Service]
Type=notify
User=postgres
RuntimeDirectory=hearth-~A
~AExecStart=/usr/lib/postgresql/~A/bin/postgres -D ~A -k ~A -c listen_addresses= -p 5432
KillSignal=SIGINT
TimeoutStopSec=180
Restart=on-failure
ProtectSystem=strict
ReadWritePaths=~A
PrivateTmp=true
NoNewPrivileges=true
[Install]
WantedBy=multi-user.target
" (provider-name db) (provider-name db) (socket-access db machine) (pg-version release) (pg-path db) (pg-socket db) (pg-path db)))

(defun pg-consumers (db machine database)
  (loop for app in (machine-applications machine)
        when (and (find (provider-name db) (service-connects-to app) :key #'connection-name :test #'equal)
                  (equal database (second (assoc "PGDATABASE" (service-bindings app) :test #'equal))))
          collect (service-user app)))

(defun render-peer-access (db machine)
  ;; Make removing a connection effective for new sessions without dropping
  ;; a role, database or objects that still belong to that role.
  (with-output-to-string (stream)
    (format stream "local all postgres peer~%")
    (dolist (database (postgresql-databases db))
      (dolist (user (pg-consumers db machine database))
        (format stream "local \"~A\" \"~A\" peer~%" database user)))
    (format stream "local all all reject~%")))

(defmethod provision ((db postgresql) machine)
  (let* ((path (pg-path db)) (version (pg-version (machine-release machine)))
         (marker (pathname (concatenate 'string path "/PG_VERSION")))
         (unit (provider-unit (provider-name db))))
    (host-command (list "install" "-d" "-m" "0700" "-o" "postgres" "-g" "postgres" path))
    (cond ((not (probe-file marker))
           (host-command (list "runuser" "-u" "postgres" "--" (format nil "/usr/lib/postgresql/~A/bin/initdb" version)
                               "-D" path "--auth-local=peer" "--auth-host=reject" "--locale=C.UTF-8") :directory #P"/"))
          ((not (equal version (first (uiop:read-file-lines marker))))
           (error "PostgreSQL major version changed. Migrate ~A before starting." path)))
    (when (and (local-guest-p) (not (system-active-p unit)))
      (host-command (list "chown" "-R" "postgres:postgres" path)))
    (let* ((hba (pathname (concatenate 'string path "/pg_hba.conf")))
           (rules (render-peer-access db machine))
           (reload (not (and (probe-file hba) (equal (uiop:read-file-string hba) rules))))
           (changed (install-unit unit (render-provider-unit db (machine-release machine) machine))))
      (when reload (write-text-file hba rules))
      (if (system-active-p unit)
          (cond (changed (host-command (list "systemctl" "restart" unit)))
                (reload (pg-query db "SELECT pg_reload_conf()")))
          (host-command (list "systemctl" "enable" "--now" unit))))
    (unless (provider-healthy-p db) (error "Unhealthy PostgreSQL service ~A." unit))
    ;; Identifiers are restricted to lowercase letters, digits and hyphens.
    (dolist (user (postgresql-users db))
      (unless (equal "1" (pg-query db (format nil "SELECT 1 FROM pg_roles WHERE rolname='~A'" user)))
        (pg-query db (format nil "CREATE ROLE \"~A\" LOGIN" user))))
    (dolist (database (postgresql-databases db))
      (unless (equal "1" (pg-query db (format nil "SELECT 1 FROM pg_database WHERE datname='~A'" database)))
        (pg-query db (format nil "CREATE DATABASE \"~A\"" database)))
      (pg-query db (format nil "REVOKE ALL ON DATABASE \"~A\" FROM PUBLIC" database))
      (let ((consumers (pg-consumers db machine database)))
        (dolist (user (postgresql-users db))
          (let ((grant (member user consumers :test #'equal)))
            (pg-query db (format nil "~A CONNECT ON DATABASE \"~A\" ~A \"~A\""
                                 (if grant "GRANT" "REVOKE") database (if grant "TO" "FROM") user))
            (pg-query db (format nil "~A CREATE ON SCHEMA public ~A \"~A\""
                                 (if grant "GRANT" "REVOKE") (if grant "TO" "FROM") user) database)))))))

(defun valkey-path (store)
  (format nil "/srv/hearth/services/~A/valkey" (provider-name store)))

(defmethod render-provider-unit ((store valkey) release &optional machine)
  (declare (ignore release))
  (format nil "[Unit]
Description=Hearth Valkey ~A
Requires=hearth-data.service
After=hearth-data.service
AssertPathIsMountPoint=/srv/hearth
[Service]
Type=notify
User=valkey
RuntimeDirectory=hearth-~A
~AExecStart=/usr/bin/valkey-server --supervised systemd --daemonize no --port 0 --unixsocket ~A --unixsocketperm 777 --dir ~A --appendonly yes
Restart=on-failure
ProtectSystem=strict
ReadWritePaths=~A
PrivateTmp=true
NoNewPrivileges=true
[Install]
WantedBy=multi-user.target
" (provider-name store) (provider-name store) (socket-access store machine)
    (valkey-socket store) (valkey-path store) (valkey-path store)))

(defmethod provider-healthy-p ((store valkey))
  (and (system-active-p (provider-unit (provider-name store)))
       (ignore-errors
         (equal '("PONG") (uiop:run-program (list "valkey-cli" "-s" (valkey-socket store) "PING")
                                            :output :lines)))))

(defmethod provision ((store valkey) machine)
  (let ((unit (provider-unit (provider-name store))) (path (valkey-path store)))
    (host-command (list "install" "-d" "-m" "0700" "-o" "valkey" "-g" "valkey" path))
    (when (and (local-guest-p) (not (system-active-p unit)))
      (host-command (list "chown" "-R" "valkey:valkey" path)))
    (let ((changed (install-unit unit (render-provider-unit store (machine-release machine) machine))))
      (if (system-active-p unit)
          (when changed (host-command (list "systemctl" "restart" unit)))
          (host-command (list "systemctl" "enable" "--now" unit))))
    (unless (provider-healthy-p store) (error "Unhealthy Valkey service ~A." unit))))

(defun apply-providers (machine)
  (let ((desired (mapcar #'provider-data (machine-services machine))))
    (dolist (provider (machine-services machine)) (provision provider machine))
    (dolist (prior (getf *apply-state* :services))
      (unless (find (getf prior :name) desired :key (lambda (item) (getf item :name)) :test #'equal)
        (host-command (list "systemctl" "disable" "--now" (provider-unit (getf prior :name))))))
    (save-apply-state :services desired)))

(defun install-offline-unit ()
  (install-unit "hearth-offline-upgrade.service"
                "[Unit]
Description=Install Hearth's prepared Debian transaction
DefaultDependencies=no
Requires=sysinit.target
After=sysinit.target system-update-pre.target
Before=system-update.target
ConditionPathExists=/var/lib/hearth-offline/transaction.json
ConditionPathIsSymbolicLink=/system-update
FailureAction=reboot
SuccessAction=reboot
[Service]
Type=oneshot
TimeoutStartSec=infinity
ExecStart=/usr/bin/python3 /usr/local/lib/hearth/offline.py apply
")
  (let ((link #P"/etc/systemd/system/system-update.target.wants/hearth-offline-upgrade.service"))
    (ensure-directories-exist link)
    (unless (probe-file link)
      (sb-posix:symlink "../hearth-offline-upgrade.service" link)
      (host-command '("systemctl" "daemon-reload")))))

(defun record-offline-result ()
  (let ((result #P"/var/lib/hearth-offline/result"))
    (when (probe-file result)
      (unless (equal (uiop:read-file-string result) "success")
        (error "Offline upgrade failed. Inspect journalctl -b -1 -u hearth-offline-upgrade before clearing ~A." result))
      (let ((boot (first (uiop:read-file-lines #P"/proc/sys/kernel/random/boot_id"))))
        (when (equal boot (getf *apply-state* :upgrade-boot))
          (error "Offline upgrade reported success without a reboot."))
        (save-apply-state :last-package-upgrade (get-universal-time) :last-package-check (get-universal-time)
                          :phase :packages-upgraded :offline-pending nil :verified-boot boot))
      (delete-file result))))

(defun prepare-offline (machine reboot arguments)
  (install-offline-unit)
  (host-command (apply #'helper-command "offline.py" "prepare" arguments))
  (when (probe-file #P"/var/lib/hearth-offline/transaction.json")
    (save-apply-state :phase :waiting-for-reboot :offline-pending arguments
                      :upgrade-boot (first (uiop:read-file-lines #P"/proc/sys/kernel/random/boot_id")))
    (when (and reboot (maintenance-open-p (machine-maintenance machine)))
      (sb-posix:symlink "/var/lib/hearth-offline" "/system-update")
      (handler-case (host-command '("systemctl" "reboot"))
        (error (condition) (sb-posix:unlink "/system-update") (error condition))))
    t))

(defun installation-upgrades-p (packages)
  (let ((lines (uiop:run-program (append '("env" "LC_ALL=C" "apt-get" "-s" "install") packages)
                                 :output :lines)))
    (some (lambda (line) (or (uiop:string-prefix-p "Remv " line)
                             (and (uiop:string-prefix-p "Inst " line) (search " [" line :end2 (position #\( line)))))
          lines)))

(defun install-new-packages (packages)
  (apply #'apt-command "install" "--no-remove" "--no-upgrade" "-o"
         "DPkg::Pre-Install-Pkgs::=/usr/bin/python3 /usr/local/lib/hearth/offline.py guard" packages))

(defun effective-machine (machine)
  ;; A local copy cannot change the guest's SSH keys, firewall or public routes.
  (when (local-guest-p)
    (setf (machine-administrators machine) nil
          (machine-name machine) nil
          (machine-firewall machine) (firewall :incoming '((:tcp 22))
                                              :outgoing '((:udp 53) (:tcp 53) (:tcp 80) (:tcp 443)))
          (getf (machine-data-volume machine) :backup) nil)
    (dolist (app (machine-applications machine))
      (setf (service-tls app) :off)
      (when (service-hostname app)
        (pushnew '(:tcp 80) (firewall-incoming (machine-firewall machine)) :test #'equal))))
  machine)

(defun record-deployment (machine revision)
  (let ((directory #P"/srv/hearth/deployments/"))
    ;; A later force-push must not leave the recovery revision subject to GC.
    (when (and *management-root* (not (local-guest-p)))
      (host-command (list "runuser" "-u" "git" "--" "git" "-c" "core.hooksPath=/dev/null"
                          "--git-dir=/srv/hearth/repository.git" "update-ref" "refs/hearth/active" revision)))
    (write-observation (merge-pathnames "active.sexp" directory)
                       (list :revision revision :applications (getf *apply-state* :applications)
                             :services (getf *apply-state* :services)))
    (write-text-file (merge-pathnames "active.json" directory)
                     (json-text (json-object "revision" revision "release" (machine-release machine)
                                             "postgres" (when (some #'postgresql-p (machine-services machine)) (pg-version (machine-release machine)))))
                     :mode #o600)))

(defun configure-backup (machine)
  (let ((policy (getf (machine-data-volume machine) :backup)))
    (cond (policy
           (install-unit "hearth-backup.service"
                         (format nil "[Unit]
Description=Snapshot and back up Hearth
Requires=hearth-data.service
After=hearth-data.service network-online.target
AssertPathIsMountPoint=/srv/hearth
[Service]
Type=oneshot
TimeoutStartSec=infinity
MemoryHigh=192M
UMask=0077
EnvironmentFile=-/etc/hearth/backup.env
ExecStart=/usr/bin/python3 /usr/local/lib/hearth/backup.py ~A ~A ~A ~A
ExecStopPost=/usr/bin/python3 /usr/local/lib/hearth/backup.py cleanup
" (unit-argument (namestring *apply-root*)) (getf policy :bucket)
 (unit-argument (concatenate 'string (getf policy :prefix) "hearth/")) (getf policy :retain)))
           (let ((changed (install-unit "hearth-backup.timer"
                                        (format nil "[Unit]
Description=Periodic Hearth backup
[Timer]
OnActiveSec=~A
OnUnitInactiveSec=~A
[Install]
WantedBy=timers.target
" (getf policy :interval) (getf policy :interval)))))
             (host-command '("systemctl" "enable" "--now" "hearth-backup.timer"))
             (when changed (host-command '("systemctl" "restart" "hearth-backup.timer")))))
          ((probe-file #P"/etc/systemd/system/hearth-backup.timer")
           (host-command '("systemctl" "disable" "--now" "hearth-backup.timer"))))
    (save-apply-state :backup policy)))

(defun local-command (arguments)
  (let ((dir (uiop:ensure-directory-pathname
              (first (uiop:run-program '("mktemp" "-d" "/tmp/hearth-local-XXXXXXXX") :output :lines)))))
    (unwind-protect
         (progn
           (dolist (name '("local.py" "volume.py" "backup.py"))
             (write-text-file (merge-pathnames name dir)
                              (cdr (assoc (concatenate 'string "src/" name) *embedded-controller-files* :test #'equal))))
           (sb-ext:process-exit-code
            (sb-ext:run-program "python3"
                                (append (list (namestring (merge-pathnames "local.py" dir))
                                              (namestring (truename sb-ext:*runtime-pathname*))) arguments)
                                :search t :input t :output t :error t :wait t)))
      (uiop:delete-directory-tree dir :validate t))))

(defun prepare-local-guest (command path)
  (unless (and (zerop (sb-posix:geteuid)) (local-guest-p)) (error "Only available inside a local guest."))
  (cond ((equal command "local-storage")
         (let ((root #P"/var/lib/hearth/"))
           (ensure-directories-exist root)
           (install-helpers)
           (when (equal path "restore")
             (host-command (helper-command "volume.py" "init" "8" "/dev/vdc")))
           (bootstrap-volume root (data-volume))
           (unless (probe-file #P"/srv/hearth/repository.git/HEAD")
             (initialize-repository #P"/srv/hearth/repository.git/"))))
        (t
         (let* ((machine (effective-machine (load-configuration path)))
                (missing (set-difference (required-packages machine)
                                         (mapcar #'first (getf (observe-debian) :packages)) :test #'equal)))
           (unless (equal (machine-release machine) (os-release-value "VERSION_CODENAME"))
             (error "Guest image and configuration release must match."))
           (reconcile-apt-policy machine)
           (prepare-provider-packages machine)
           (when missing (install-new-packages missing)))))
  0)

(defun verify-machine (machine)
  "Check installed packages, providers and each running application's mount namespace."
  (verify-volume (machine-data-volume machine))
  (unless (equal (desired-apt-policy machine) (observed-apt-policy)) (error "APT repository or pin drift."))
  (let ((missing (set-difference (required-packages machine) (mapcar #'first (getf (observe-debian) :packages))
                                 :test #'equal)))
    (when missing (error "Missing packages: ~{~A~^ ~}" missing)))
  (dolist (provider (machine-services machine))
    (unless (provider-healthy-p provider) (error "Unhealthy provider ~A." (provider-name provider))))
  (dolist (app (machine-applications machine))
    (when (service-run app)
      (let* ((unit (application-unit-name (service-name app)))
             (pid (first (uiop:run-program (list "systemctl" "show" "-p" "MainPID" "--value" unit) :output :lines))))
        (unless (and (plusp (parse-integer pid)) (service-healthy-p app)) (error "~A is unhealthy." unit))
        (host-command (helper-command "volume.py" "isolation" pid (service-user app) (application-state-path app))))))
  (write-line "Hearth volume, dependencies and application isolation verified."))
