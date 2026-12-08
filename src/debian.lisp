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
                   (uiop:run-program '("dpkg-query" "-W" "-f=${binary:Package}\t${Version}\t${db:Status-Status}\t${Architecture}\n")
                                     :output :string) :separator '(#\Newline)))
      (let ((fields (uiop:split-string line :separator '(#\Tab))))
        (when (and (= (length fields) 4) (equal (third fields) "installed"))
          (push (list (normalize-installed-package (first fields) (fourth fields) native)
                      (second fields)) packages))))
    (list :release (os-release-value "VERSION_CODENAME")
          :packages (sort packages #'string< :key #'first)
          :services nil :reboot-required (not (null (probe-file #P"/run/reboot-required"))))))

(defun normalize-installed-package (name architecture native)
  (let ((colon (position #\: name)))
    (if (and colon (equal architecture native)) (subseq name 0 colon) name)))

(defun unit-argument (value)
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
        (#\$ (write-string "$$" stream))
        (otherwise (write-char char stream))))
    (write-char #\" stream)))

(defun render-service-unit (service &key (release-root #P"/var/lib/hearth/current/"))
  "Render a proposed unit. Never installs or starts it."
  (with-output-to-string (stream)
    (format stream "[Unit]~%Description=Hearth application ~A~%After=network.target~%~%" (service-name service))
    (format stream "[Service]~%Type=simple~%User=~A~%WorkingDirectory=~A~%"
            (service-user service) (unit-argument (namestring (uiop:ensure-directory-pathname release-root))))
    (format stream "ExecStart=~{~A~^ ~}~%Restart=on-failure~%RestartSec=3~%"
            (mapcar #'unit-argument
                    (cons (namestring (merge-pathnames (first (service-run service)) release-root))
                          (rest (service-run service)))))
    (format stream "NoNewPrivileges=true~%PrivateTmp=true~%StandardOutput=journal~%StandardError=journal~%")
    (format stream "SyslogIdentifier=hearth-~A~%~%[Install]~%WantedBy=multi-user.target~%" (service-name service))))

(defun render-units (machine output)
  (let ((directory (uiop:ensure-directory-pathname output)))
    (ensure-directories-exist directory)
    (loop for service in (machine-services machine)
          for path = (merge-pathnames (format nil "hearth-~A.service" (service-name service)) directory)
          do (with-open-file (stream path :direction :output :if-exists :supersede)
               (write-string (render-service-unit service) stream))
          collect path)))
