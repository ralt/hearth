(in-package :hearth-tools)

(defun prepare-test-acme ()
  (let ((root (project ".tools/pebble-2.10.3/")))
    (ensure-directories-exist root)
    (dolist (item '(("pebble.tar.gz" "https://github.com/letsencrypt/pebble/releases/download/v2.10.3/pebble-linux-amd64.tar.gz"
                    "7e33cf3e426b67e9e647c44e8cc91683caa8ab331f7a99e5e27fcee291c4c7e2")
                   ("ca.pem" "https://raw.githubusercontent.com/letsencrypt/pebble/v2.10.3/test/certs/pebble.minica.pem"
                    "0c502e52627ff7de972c7e9e065640103b4589b4e2d23d3fcf21bef1e3c8c67c")
                   ("cert.pem" "https://raw.githubusercontent.com/letsencrypt/pebble/v2.10.3/test/certs/localhost/cert.pem"
                    "c87fb918d9bac8db11aa54493b5f0cf6e0725a3fe73f617d1c64737e1ab4caf9")
                   ("key.pem" "https://raw.githubusercontent.com/letsencrypt/pebble/v2.10.3/test/certs/localhost/key.pem"
                    "0977979255b0e0721c17335c056b627f66a43cf56e5a52f3cda81fb111ecf00e")))
      (let ((path (merge-pathnames (first item) root)))
        (unless (probe-file path)
          (command (list "curl" "--fail" "--location" "--proto" "=https" (second item) "-o" path)))
        (assert-that (equal (third item) (subseq (command (list "sha256sum" path)) 0 64)) "Pebble fixture checksum mismatch")))
    (command (list "tar" "-xzf" (merge-pathnames "pebble.tar.gz" root) "-C" root))
    (sb-posix:chmod (merge-pathnames "pebble-linux-amd64/linux/amd64/pebble" root) #o755)
    (text-file (merge-pathnames "config.json" root)
               "{\"pebble\":{\"listenAddress\":\"127.0.0.1:14000\",\"managementListenAddress\":\"127.0.0.1:15000\",\"certificate\":\"/opt/hearth-pebble/cert.pem\",\"privateKey\":\"/opt/hearth-pebble/key.pem\",\"httpPort\":80,\"tlsPort\":443,\"domainBlocklist\":[\"blocked-domain.example\"],\"retryAfter\":{\"authz\":1,\"order\":1}}}")
    (command (list "tar" "-czf" (vm-path "pebble.tar.gz") "-C" root "."))
    (guest "install -d -m 0700 /opt/hearth-pebble")
    (command (append (ssh-arguments) '("tar -xz --no-same-owner -C /opt/hearth-pebble")) :input (vm-path "pebble.tar.gz"))
    (guest "sed -i '/# hearth-routing-test$/d' /etc/hosts"
           "rm -rf /etc/letsencrypt/live/hearth-app.hearth.test /etc/letsencrypt/archive/hearth-app.hearth.test /etc/letsencrypt/accounts/localhost:14000"
           "rm -f /etc/letsencrypt/renewal/hearth-app.hearth.test.conf /var/lib/hearth/retired-certificates/hearth-app.hearth.test.conf"
           "echo '127.0.0.1 app.hearth.test blocked-domain.example # hearth-routing-test' >> /etc/hosts"
           "mkdir -p /etc/systemd/system/hearth.service.d"
           "printf '[Service]\\nEnvironment=REQUESTS_CA_BUNDLE=/opt/hearth-pebble/ca.pem\\n' > /etc/systemd/system/hearth.service.d/routing-test.conf"
           "systemctl daemon-reload"
           "systemctl restart hearth.service"
           "systemctl stop hearth-test-acme.service 2>/dev/null || true"
           "systemctl reset-failed hearth-test-acme.service 2>/dev/null || true"
           "systemd-run --unit=hearth-test-acme --setenv=PEBBLE_VA_NOSLEEP=1 --setenv=PEBBLE_WFE_NONCEREJECT=0 /opt/hearth-pebble/pebble-linux-amd64/linux/amd64/pebble -config /opt/hearth-pebble/config.json -strict=false")
    (assert-that (loop repeat 30 when (handler-case (guest "curl -fsS --cacert /opt/hearth-pebble/ca.pem https://localhost:14000/dir")
                                       (error () nil)) return t do (sleep 1)) "Test ACME server did not start")
    (guest "curl -fsS --cacert /opt/hearth-pebble/ca.pem https://localhost:15000/roots/0 > /opt/hearth-pebble/issuer.pem")))

(defun routing-fixture (hostname &optional (tls :automatic))
  (format nil "(in-package :hearth-user)~%(machine :release \"trixie\" :acme-email \"test@example.com\" :acme-directory \"https://localhost:14000/dir\"~% :firewall (firewall :incoming '((:tcp 22)~A) :outgoing '((:tcp 80 \"deb.debian.org\") (:tcp 443 \"deb.debian.org\") (:tcp 443 \"security.debian.org\") (:udp 123 \"debian.pool.ntp.org\")))~% :maintenance (maintenance :start \"00:00\" :end \"23:59\" :timezone \"UTC\")~% :packages '(\"curl\" \"git\")~% :applications (list (application \"example\" :packages '(\"build-essential\" \"pkg-config\" \"libssl-dev\") :build '((\"make\")) :run '(\"./bin/website\") :port 8080~A)))~%"
          (if hostname " (:tcp 80) (:tcp 443)" "")
          (if hostname (format nil " :hostname ~S :tls ~S" hostname tls) "")))

(defun push-vm-configuration (checkout text message)
  (text-file (merge-pathnames "hearth.lisp" checkout) text)
  (command (list "git" "-C" checkout "add" "hearth.lisp"))
  (command (list "git" "-C" checkout "-c" "user.name=Hearth" "-c" "user.email=test@example.invalid"
                  "commit" "--allow-empty" "-m" message))
  (let* ((transport (format nil "~{~A~^ ~}" (mapcar #'hearth::shell-word (butlast (ssh-arguments)))))
         (revision (string-trim '(#\Newline) (command (list "git" "-C" checkout "rev-parse" "HEAD")))))
    (command (list "env" (concatenate 'string "GIT_SSH_COMMAND=" transport) "git" "-C" checkout "push" "origin" "main"))
    revision))

(defun wait-guest-output (script expected)
  (or (loop repeat 180 for text = (handler-case (vm-script script) (error () ""))
            when (search expected text) return text do (sleep 2))
      (error "VM output did not contain ~S: ~A" expected script)))

(fiveam:in-suite vm-integration)
(fiveam:test routed-vm
  (format t "~&Preparing the local ACME authority. Challenge validation stays enabled.~%") (finish-output)
  (prepare-test-acme)
  (with-temporary-directory (directory "hearth-routing")
    (let* ((checkout (merge-pathnames "maple/" directory))
           (transport (format nil "~{~A~^ ~}" (mapcar #'hearth::shell-word (butlast (ssh-arguments)))))
           (original nil))
      (command (list "env" (concatenate 'string "GIT_SSH_COMMAND=" transport) "git" "clone"
                      "git@127.0.0.1:maple.git" checkout))
      (setf original (uiop:read-file-string (merge-pathnames "hearth.lisp" checkout)))
      (unwind-protect
           (progn
             (format t "~&Deploying an explicit HTTP route through SSH Git.~%") (finish-output)
             (vm-wait-ready (push-vm-configuration checkout (routing-fixture "app.hearth.test" :off) "Give the app an HTTP address"))
             (fiveam:is (not (null (search "GLIBC_RUNTIME=" (guest "curl -fsS -H 'Host: app.hearth.test' http://127.0.0.1/")))))
             (fiveam:is (equal "404" (guest "curl -s -o /dev/null -w '%{http_code}' -H 'Host: unknown.hearth.test' http://127.0.0.1/")))
             (format t "~&Requesting and validating an HTTPS certificate through real HTTP-01.~%") (finish-output)
             (vm-wait-ready (push-vm-configuration checkout (routing-fixture "app.hearth.test") "Give the app HTTPS"))
             (fiveam:is (not (null (search "GLIBC_RUNTIME=" (guest "curl -fsS --cacert /opt/hearth-pebble/issuer.pem --resolve app.hearth.test:443:127.0.0.1 https://app.hearth.test/")))))
             (fiveam:is (not (null (search "Location: https://app.hearth.test/a?b=c"
                                         (guest "curl -sI -H 'Host: app.hearth.test' 'http://127.0.0.1/a?b=c'")))))
             (let ((configuration (guest "cat /etc/nginx/conf.d/hearth.conf")))
               (format t "~&Checking failed issuance preserves the previous HTTPS listener.~%") (finish-output)
               (push-vm-configuration checkout (routing-fixture "blocked-domain.example") "Request an intentionally blocked certificate")
               (wait-guest-output "curl -fsS http://127.0.0.1:7474/status" ":PHASE :FAILED")
               (fiveam:is (equal configuration (guest "cat /etc/nginx/conf.d/hearth.conf")))
               (fiveam:is (not (null (search "GLIBC_RUNTIME=" (guest "curl -fsS --cacert /opt/hearth-pebble/issuer.pem --resolve app.hearth.test:443:127.0.0.1 https://app.hearth.test/")))))
               (vm-wait-ready (push-vm-configuration checkout (routing-fixture "app.hearth.test") "Return to the working domain"))
               (guest "printf '# drift\\n' > /etc/nginx/conf.d/hearth.conf"
                      "systemctl stop nginx.service" "systemctl disable --now certbot.timer" (format nil "~A notify" (vm-controller)))
               (wait-guest-output "curl -fsS --cacert /opt/hearth-pebble/issuer.pem --resolve app.hearth.test:443:127.0.0.1 https://app.hearth.test/" "GLIBC_RUNTIME=")
               (wait-guest-output "systemctl is-enabled certbot.timer" "enabled")
               (vm-wait-ready)
               (fiveam:is (equal configuration (guest "cat /etc/nginx/conf.d/hearth.conf")))
               (fiveam:is (equal (format nil "enabled~%") (guest "systemctl is-enabled certbot.timer"))))
             (format t "~&Renewing through Certbot and verifying Nginx serves the replacement certificate.~%") (finish-output)
             (let ((old (guest "openssl x509 -in /etc/letsencrypt/live/hearth-app.hearth.test/fullchain.pem -noout -serial")))
               (guest "REQUESTS_CA_BUNDLE=/opt/hearth-pebble/ca.pem certbot renew --cert-name hearth-app.hearth.test --force-renewal --non-interactive --no-random-sleep-on-renew > /opt/hearth-pebble/renewal.log 2>&1")
               (let ((new (guest "openssl x509 -in /etc/letsencrypt/live/hearth-app.hearth.test/fullchain.pem -noout -serial")))
                 (fiveam:is (not (equal old new)))
                 (fiveam:is (equal new (guest "set -o pipefail; openssl s_client -connect 127.0.0.1:443 -servername app.hearth.test -CAfile /opt/hearth-pebble/issuer.pem -verify_return_error < /dev/null 2>/dev/null | openssl x509 -noout -serial")))))
             (vm-wait-ready (push-vm-configuration checkout (routing-fixture nil) "Retire the public route"))
             (fiveam:is (equal "" (guest "test ! -e /etc/nginx/conf.d/hearth.conf")))
             (fiveam:is (equal "" (guest "test ! -e /etc/letsencrypt/renewal/hearth-app.hearth.test.conf; test -r /var/lib/hearth/retired-certificates/hearth-app.hearth.test.conf; test -r /etc/letsencrypt/live/hearth-app.hearth.test/privkey.pem")))
             (format t "~&PASS: HTTP routing, ACME issuance, HTTPS verification, rollback, drift recovery, renewal, and retirement.~%"))
        (format t "~&Restoring the test VM's original machine configuration.~%") (finish-output)
        (vm-wait-ready (push-vm-configuration checkout original "Restore the native test machine"))
        (guest "systemctl stop hearth-test-acme.service"
               "rm -f /etc/systemd/system/hearth.service.d/routing-test.conf"
               "sed -i '/# hearth-routing-test$/d' /etc/hosts"
               "systemctl daemon-reload" "systemctl restart hearth.service")))))

(defun run-vm-routing (&optional background-p)
  (if background-p (background "scripts/vm-routing.lisp" nil (vm-path "routing-driver.log"))
      (unless (fiveam:run! 'routed-vm) (error "Routing VM regression failed"))))
