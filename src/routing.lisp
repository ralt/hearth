(in-package :hearth)

(defparameter *nginx-route-file* #P"/etc/nginx/conf.d/hearth.conf")
(defparameter *acme-root* #P"/var/www/hearth-acme/")
(defparameter *certificate-root* #P"/etc/letsencrypt/")

(defun public-services (machine)
  (sort (remove-if-not #'service-hostname (copy-list (machine-applications machine)))
        #'string< :key #'service-hostname))

(defun tls-services (machine)
  (remove-if-not (lambda (service) (eq :automatic (service-tls service))) (public-services machine)))

(defun certificate-path (hostname file)
  (merge-pathnames (format nil "live/hearth-~A/~A" hostname file) *certificate-root*))

(defun certificate-ready-p (hostname)
  (and (probe-file (certificate-path hostname "privkey.pem"))
       (probe-file (certificate-path hostname "fullchain.pem"))
       (zerop (nth-value 2
                        (uiop:run-program
                         (list "openssl" "x509" "-in" (namestring (certificate-path hostname "fullchain.pem"))
                               "-noout" "-checkend" "0" "-checkhost" hostname)
                         :output nil :error-output nil :ignore-error-status t)))))

(defun routing-spec (machine)
  (when (public-services machine)
    (list :applications (loop for service in (public-services machine)
                         collect (list :hostname (service-hostname service) :port (service-port service)
                                       :tls (service-tls service) :locations (copy-tree (service-locations service))))
          :acme-email (when (tls-services machine) (machine-acme-email machine))
          :acme-directory (when (tls-services machine) (machine-acme-directory machine)))))

(defun render-proxy-location (service stream scheme &optional (path "/"))
  (format stream "    location ~A {~%        proxy_pass http://127.0.0.1:~D;~%" path (service-port service))
  ;; Debian 12/13 need explicit HTTP/1.1 for WebSocket upgrade forwarding.
  (format stream "        proxy_http_version 1.1;~%        proxy_set_header Host $host;~%        proxy_set_header X-Real-IP $remote_addr;~%        proxy_set_header X-Forwarded-For $remote_addr;~%        proxy_set_header X-Forwarded-Proto ~A;~%        proxy_set_header Upgrade $http_upgrade;~%        proxy_set_header Connection $hearth_connection_upgrade;~%    }~%" scheme))

(defun nginx-argument (value)
  (with-output-to-string (stream)
    (write-char #\" stream)
    (loop for char across value do (when (find char '(#\" #\\ #\$)) (write-char #\\ stream)) (write-char char stream))
    (write-char #\" stream)))

(defun render-service-locations (service stream scheme releases)
  (if (null (service-locations service)) (render-proxy-location service stream scheme)
      (dolist (location (service-locations service))
        (if (eq :proxy (second location))
            (render-proxy-location service stream scheme (first location))
            (let* ((record (find (service-name service) releases :key (lambda (x) (getf x :name)) :test #'equal))
                   (release (or (getf record :release) (format nil "/var/lib/hearth/pending/~A/" (service-name service))))
                   (working (merge-pathnames (uiop:ensure-directory-pathname (service-directory service)) release))
                   (root (merge-pathnames (uiop:ensure-directory-pathname (third location)) working)))
              (format stream "    location ~A {~%        root ~A;~%        index index.html;~%        autoindex off;~%        disable_symlinks on;~%        location ~A { return 404; }~%    }~%"
                      (first location) (nginx-argument (namestring root)) "~ (^|/)\\."))))))

(defun render-routing (machine &key (available-certificates :all) (releases (getf *apply-state* :applications)))
  "Render only Hearth's Nginx fragment. Pending certificates never expose an HTTP application."
  (when (public-services machine)
    (with-output-to-string (stream)
      (format stream "# Managed by Hearth. Edit the machine repository instead.~%map $http_upgrade $hearth_connection_upgrade {~%    default upgrade;~%    '' close;~%}~%server {~%    listen 80 default_server;~%    listen [::]:80 default_server;~%    server_name _;~%    return 404;~%}~%")
      (when (tls-services machine)
        (format stream "server {~%    listen 443 ssl default_server;~%    listen [::]:443 ssl default_server;~%    ssl_reject_handshake on;~%}~%"))
      (dolist (service (public-services machine))
        (let* ((hostname (service-hostname service)) (tls (eq :automatic (service-tls service)))
               (ready (or (eq :all available-certificates) (member hostname available-certificates :test #'equal))))
          (format stream "server {~%    listen 80;~%    listen [::]:80;~%    server_name ~A;~%" hostname)
          (when tls
            (format stream "    location ^~~ /.well-known/acme-challenge/ {~%        root ~A;~%        try_files $uri =404;~%    }~%" (namestring *acme-root*)))
          (cond ((not tls) (render-service-locations service stream "http" releases))
                (ready (format stream "    location / { return 308 https://~A$request_uri; }~%" hostname))
                (t (format stream "    location / { return 503; }~%")))
          (format stream "}~%")
          (when (and tls ready)
            (format stream "server {~%    listen 443 ssl;~%    listen [::]:443 ssl;~%    server_name ~A;~%    ssl_certificate ~A;~%    ssl_certificate_key ~A;~%    ssl_protocols TLSv1.2 TLSv1.3;~%"
                    hostname (namestring (certificate-path hostname "fullchain.pem"))
                    (namestring (certificate-path hostname "privkey.pem")))
            (render-service-locations service stream "https" releases)
            (format stream "}~%")))))))

(defun unit-enabled-p (name)
  (zerop (nth-value 2 (uiop:run-program (list "systemctl" "is-enabled" "--quiet" name)
                                       :output nil :error-output nil :ignore-error-status t))))

(defun routing-observation ()
  (let ((prior (getf *apply-state* :routing)))
    (when (or prior (probe-file *nginx-route-file*))
      (list :spec (getf prior :spec) :pending (getf *apply-state* :routing-pending) :releases (copy-tree (getf *apply-state* :applications))
            :configuration (when (probe-file *nginx-route-file*) (uiop:read-file-string *nginx-route-file*))
            :running (and (system-active-p "nginx.service") (unit-enabled-p "nginx.service"))
            :renewal-enabled (and (system-active-p "certbot.timer") (unit-enabled-p "certbot.timer"))
            :certificates (loop for hostname in (getf prior :tls-hosts)
                                collect (cons hostname (not (null (certificate-ready-p hostname)))))))))

(defun routing-needed-p (machine observed)
  (let ((spec (routing-spec machine)) (tls (tls-services machine)))
    (if spec
        (or (getf observed :pending) (not (equal spec (getf observed :spec)))
            (not (equal (render-routing machine :releases (getf observed :releases)) (getf observed :configuration)))
            (not (getf observed :running))
            (and tls (not (getf observed :renewal-enabled)))
            (some (lambda (service) (not (cdr (assoc (service-hostname service)
                                                   (getf observed :certificates) :test #'equal)))) tls))
        (or (getf observed :pending) (getf observed :configuration) (getf observed :spec)))))

(defun certbot-arguments (machine service)
  (list "certbot" "certonly" "--webroot" "--webroot-path" (namestring *acme-root*)
        "--cert-name" (concatenate 'string "hearth-" (service-hostname service))
        "--domain" (service-hostname service) "--email" (machine-acme-email machine)
        "--server" (machine-acme-directory machine) "--agree-tos" "--non-interactive"
        "--keep-until-expiring" "--deploy-hook" "/usr/sbin/nginx -t && /usr/bin/systemctl reload nginx"))

(defun set-routing-text (text)
  (if text (write-text-file *nginx-route-file* text)
      (when (probe-file *nginx-route-file*) (delete-file *nginx-route-file*))))

(defun activate-routing-text (text)
  (let ((changed (not (equal text (when (probe-file *nginx-route-file*)
                                   (uiop:read-file-string *nginx-route-file*))))))
    (when changed (set-routing-text text))
    (host-command '("nginx" "-t"))
    (when text (host-command '("systemctl" "enable" "--now" "nginx.service")))
    (when (and changed (system-active-p "nginx.service"))
      (host-command '("systemctl" "reload" "nginx.service")))))

(defun renewal-path (hostname)
  (merge-pathnames (format nil "renewal/hearth-~A.conf" hostname) *certificate-root*))

(defun archived-renewal-path (hostname)
  (state-path (format nil "retired-certificates/hearth-~A.conf" hostname)))

(defun archive-retired-renewals (wanted)
  ;; Retain private keys and certificates. Stop asking a CA to renew domains
  ;; which this machine no longer serves. Only touch Hearth's own namespace.
  (dolist (path (directory (merge-pathnames "renewal/hearth-*.conf" *certificate-root*)))
    (let ((hostname (subseq (pathname-name path) (length "hearth-"))))
      (when (and (domain-name-p hostname) (not (member hostname wanted :test #'equal)))
        (let ((archive (archived-renewal-path hostname)))
          (ensure-directories-exist archive)
          (uiop:rename-file-overwriting-target path archive))))))

(defun obtain-certificate (machine service)
  (let* ((spec (list (service-hostname service) (machine-acme-email machine) (machine-acme-directory machine)))
         (retry (getf *apply-state* :certificate-retry)))
    (when (and (equal spec (getf retry :spec)) (> (getf retry :after 0) (get-universal-time)))
      (error "Certificate issuance for ~A is waiting for its retry deadline; the previous route is preserved."
             (service-hostname service)))
    (handler-case (host-command (certbot-arguments machine service))
      (error (condition)
        (save-apply-state :certificate-retry (list :spec spec :after (+ (get-universal-time) 3600)))
        (error condition)))
    (save-apply-state :certificate-retry nil)))

(defun apply-routing (machine)
  (let* ((pending (getf *apply-state* :routing-pending))
         (old (if pending (getf *apply-state* :routing-previous)
                  (when (probe-file *nginx-route-file*) (uiop:read-file-string *nginx-route-file*))))
         (default #P"/etc/nginx/sites-enabled/default")
         (default-target (when (probe-file default) (ignore-errors (sb-posix:readlink default))))
         (disabled-default (getf *apply-state* :routing-default-target))
         (tls-hosts (mapcar #'service-hostname (tls-services machine))))
    ;; Persist the last complete configuration before challenge-only listeners
    ;; are installed. Recovery after a crash reuses the same backup.
    (unless pending
      (save-apply-state :routing-pending t :routing-previous old :routing-default-target nil))
    (handler-case
        (progn
          (when (and (public-services machine)
                     (member default-target '("/etc/nginx/sites-available/default" "../sites-available/default") :test #'equal))
            (save-apply-state :routing-default-target default-target)
            (delete-file default) (setf disabled-default default-target))
          (when (public-services machine)
            (write-text-file #P"/etc/systemd/system/nginx.service.d/hearth-firewall.conf" (firewall-dependency-text))
            (host-command '("systemctl" "daemon-reload"))
            (host-command (list "install" "-d" "-m" "0755" (namestring *acme-root*)))
            (activate-routing-text
             (render-routing machine :available-certificates (remove-if-not #'certificate-ready-p tls-hosts)))
            (dolist (service (tls-services machine))
              (let* ((hostname (service-hostname service)) (archived (archived-renewal-path hostname)))
                (when (and (probe-file archived) (not (probe-file (renewal-path hostname))))
                  (ensure-directories-exist (renewal-path hostname))
                  (uiop:rename-file-overwriting-target archived (renewal-path hostname)))
                ;; Certbot keeps an unexpired certificate and records renewal
                ;; settings. A failed challenge never marks the route ready.
                (obtain-certificate machine service)
                (unless (certificate-ready-p hostname)
                  (error "No valid certificate was installed for ~A." hostname))))
            (activate-routing-text (render-routing machine)))
          (unless (public-services machine)
            (when old (activate-routing-text nil)))
          (archive-retired-renewals tls-hosts)
          (when tls-hosts (host-command '("systemctl" "enable" "--now" "certbot.timer")))
          (save-apply-state :routing (when (public-services machine)
                                      (list :spec (routing-spec machine) :tls-hosts tls-hosts))
                            :routing-pending nil :routing-previous nil :routing-default-target nil))
      (error (condition)
        (set-routing-text old)
        (when (and disabled-default (not (probe-file default)))
          (sb-posix:symlink disabled-default default))
        (when (zerop (host-command '("nginx" "-t") :check nil))
          (when (system-active-p "nginx.service")
            (host-command '("systemctl" "reload" "nginx.service") :check nil)))
        (error condition)))))
