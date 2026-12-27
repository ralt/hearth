(in-package :hearth)

(defun os-release-value (key &optional (path #P"/etc/os-release"))
  (when (probe-file path)
    (with-open-file (stream path)
      (loop for line = (read-line stream nil) while line
            for prefix = (concatenate 'string key "=")
            when (uiop:string-prefix-p prefix line)
              return (string-trim '(#\" #\') (subseq line (length prefix)))))))

(defun observe-debian ()
  "Read package state. This function never asks APT to change the host."
  (unless (equal (os-release-value "ID") "debian")
    (error "Hearth currently targets Debian hosts."))
  (let ((packages nil)
        (native (string-trim '(#\Newline #\Return)
                             (uiop:run-program '("dpkg" "--print-architecture") :output :string))))
    (dolist (line (uiop:split-string
                   (uiop:run-program (list "dpkg-query" "-W"
                                           (format nil "-f=${binary:Package}~C${Version}~C${db:Status-Status}~C${Architecture}~%"
                                                   #\Tab #\Tab #\Tab))
                                     :output :string) :separator '(#\Newline)))
      (let ((fields (uiop:split-string line :separator '(#\Tab))))
        (when (and (= (length fields) 4) (equal (third fields) "installed"))
          (push (list (normalize-installed-package (first fields) (fourth fields) native)
                      (second fields)) packages))))
    (list :name (string-trim '(#\Space #\Newline #\Return) (uiop:read-file-string #P"/etc/hostname"))
          :release (os-release-value "VERSION_CODENAME")
          :apt-policy (observed-apt-policy)
          :packages (sort packages #'string< :key #'first)
          :applications nil :reboot-required (not (null (probe-file #P"/run/reboot-required"))))))

(defun normalize-installed-package (name architecture native)
  (let ((colon (position #\: name)))
    (if (and colon (equal architecture native)) (subseq name 0 colon) name)))

(defun unit-argument (value &key environment)
  "Quote a literal systemd command argument; suppress specifier/env expansion."
  (unless (and (single-line-p value) (plusp (length value)))
    (error "Unit arguments must be nonempty single-line strings."))
  (with-output-to-string (stream)
    (write-char #\" stream)
    (loop for char across value do
      (case char
        (#\" (write-string "\\\"" stream))
        (#\\ (write-string "\\\\" stream))
        (#\% (write-string "%%" stream))
        (#\$ (write-string (if environment "$" "$$") stream))
        (otherwise (write-char char stream))))
    (write-char #\" stream)))

(defun render-service-unit (service &key (release-root
                                          (pathname (format nil "/srv/hearth/deployments/~A/current/"
                                                            (service-name service)))))
  "Render a proposed unit. Never installs or starts it."
  (let ((working (if (equal "." (service-directory service)) release-root
                     (merge-pathnames (uiop:ensure-directory-pathname (service-directory service)) release-root))))
   (with-output-to-string (stream)
    (format stream "[Unit]~%Description=Hearth application ~A~%After=network.target hearth-firewall.service~%Requires=hearth-firewall.service~%AssertPathIsMountPoint=/srv/hearth~%" (service-name service))
    (dolist (unit (append '("hearth-data.service") (service-requires service)
                          (mapcar (lambda (spec) (provider-unit (connection-name spec))) (service-connects-to service))))
      (format stream "Requires=~A~%After=~A~%" unit unit))
    (terpri stream)
    (format stream "[Service]~%Type=simple~%User=~A~%WorkingDirectory=~A~%"
            (service-user service) (unit-directory (namestring working)))
    (format stream "ProtectSystem=strict~%ProtectHome=true~%PrivateDevices=true~%UMask=0077~%")
    (format stream "ReadWritePaths=~A~%" (application-state-path service))
    (loop for (key value) in (runtime-environment service) do
      (format stream "Environment=~A~%" (unit-argument (format nil "~A=~A" key value) :environment t)))
    (format stream "ExecStart=~{~A~^ ~}~%Restart=on-failure~%RestartSec=3~%"
            (mapcar #'unit-argument
                    (cons (namestring (merge-pathnames (first (service-run service)) working))
                          (rest (service-run service)))))
    (format stream "CPUAccounting=true~%MemoryAccounting=true~%IOAccounting=true~%NoNewPrivileges=true~%PrivateTmp=true~%StandardOutput=journal~%StandardError=journal~%")
    (format stream "SyslogIdentifier=hearth-~A~%~%[Install]~%WantedBy=multi-user.target~%" (service-name service)))))

(defun unit-directory (value)
  ;; WorkingDirectory is a path-valued directive, not an ExecStart argument.
  ;; Adding shell-style quotes makes those quotes part of the actual path.
  (unless (and (single-line-p value) (uiop:absolute-pathname-p value))
    (error "Working directory must be an absolute single-line path."))
  (with-output-to-string (stream)
    (loop for char across value do
      (if (char= char #\%) (write-string "%%" stream) (write-char char stream)))))

(defun render-units (machine output)
  (let ((directory (uiop:ensure-directory-pathname output)))
    (ensure-directories-exist directory)
    (flet ((emit (filename text)
             (let ((path (merge-pathnames filename directory)))
               (with-open-file (stream path :direction :output :if-exists :supersede)
                 (write-string text stream))
               path)))
      (append (loop for provider in (machine-services machine)
                    collect (emit (provider-unit (provider-name provider))
                                  (render-provider-unit provider (machine-release machine) machine)))
              (loop for app in (machine-applications machine)
                    when (service-run app)
                      collect (emit (format nil "hearth-~A.service" (service-name app))
                                    (render-service-unit app)))))))
