(in-package :hearth-tools)
(defvar *apt-url* "https://margaine.com/hearth/apt")

(fiveam:in-suite vm-integration)
(fiveam:test signed-apt-installation
  (assert-that (and (or (uiop:string-prefix-p "https://" *apt-url*)
                       (uiop:string-prefix-p "http://10.0.2.2:" *apt-url*))
                    (hearth::single-line-p *apt-url*)) "Expected the hosted repository or the local VM fixture")
  (let ((script (format nil "install -d -m 0755 /etc/apt/keyrings~%curl -fsSL ~A -o /etc/apt/keyrings/hearth.asc~%cat > /etc/apt/sources.list.d/hearth.list <<'HEARTH_APT_SOURCE'~%deb [arch=amd64 signed-by=/etc/apt/keyrings/hearth.asc] ~A trixie main~%HEARTH_APT_SOURCE~%apt-get -o DPkg::Lock::Timeout=120 update~%DEBIAN_FRONTEND=noninteractive apt-get -y -o DPkg::Lock::Timeout=120 install --reinstall hearth~%"
                        (hearth::shell-word (concatenate 'string *apt-url* "/hearth.asc")) *apt-url*)))
    (text-file (vm-path "apt-install.log") (vm-script script))
    (fiveam:is (equal hearth::+version+ (string-trim '(#\Newline) (guest "/usr/bin/hearth --version")))))
  (let ((policy (guest "apt-cache policy hearth")))
    (fiveam:is (not (null (search *apt-url* policy))))
    (text-file (vm-path "apt-policy.txt") policy))
  (fiveam:is (equal "" (guest "dpkg -V hearth")))
  (fiveam:is (equal "" (guest "runuser -u nobody -- test -r /usr/share/doc/hearth/copyright")))
  (format t "~&PASS: signed APT update, package selection from ~A, installation, executable, and installed-file verification.~%" *apt-url*))

(defun run-vm-apt (&optional (url "https://margaine.com/hearth/apt"))
  (let ((*apt-url* (string-right-trim "/" url)))
    (unless (fiveam:run! 'signed-apt-installation) (error "APT repository regression failed"))))
