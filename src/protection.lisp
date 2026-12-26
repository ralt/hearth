(in-package :hearth)

(defparameter *ssh-policy-file* #P"/etc/ssh/sshd_config.d/00-hearth.conf")
(defparameter *ssh-jail-file* #P"/etc/fail2ban/jail.d/hearth.local")

(defun render-ssh-policy ()
  (format nil "# Managed by Hearth. Administrators authenticate using SSH keys.~%PasswordAuthentication no~%KbdInteractiveAuthentication no~%AuthenticationMethods publickey~%PubkeyAuthentication yes~%PermitRootLogin prohibit-password~%"))

(defun render-ssh-jail (policy ports)
  (format nil "# Managed by Hearth. Native nftables bans; no global ruleset flush.~%[sshd]~%enabled = true~%backend = systemd~%usedns = no~%mode = aggressive~%port = ~{~D~^,~}~%banaction = nftables[type=multiport]~%maxretry = ~D~%findtime = ~D~%bantime = ~D~%ignoreip = 127.0.0.1/8 ::1~%"
          ports (ssh-protection-max-retries policy) (ssh-protection-find-time policy) (ssh-protection-ban-time policy)))

(defun ssh-effective-policy ()
  (handler-case (uiop:run-program '("/usr/sbin/sshd" "-T") :output :string :error-output nil)
    (error () "")))

(defun ssh-key-only-p (text)
  (every (lambda (line) (member line (uiop:split-string text :separator '(#\Newline)) :test #'equal))
         '("passwordauthentication no" "kbdinteractiveauthentication no" "authenticationmethods publickey"
           "pubkeyauthentication yes" "permitrootlogin without-password")))

(defun fail2ban-value (name)
  (handler-case
      (string-trim '(#\Space #\Newline #\Return)
                   (uiop:run-program (list "fail2ban-client" "get" "sshd" name) :output :string :error-output nil))
    (error () nil)))

(defun ssh-protection-observation ()
  (list :ssh (when (probe-file *ssh-policy-file*) (uiop:read-file-string *ssh-policy-file*))
        :jail (when (probe-file *ssh-jail-file*) (uiop:read-file-string *ssh-jail-file*))
        :ports (ignore-errors (ssh-listening-ports))
        :key-only (ssh-key-only-p (ssh-effective-policy))
        :running (and (system-active-p "fail2ban.service") (unit-enabled-p "fail2ban.service"))
        :max-retries (fail2ban-value "maxretry") :find-time (fail2ban-value "findtime") :ban-time (fail2ban-value "bantime")))

(defun ssh-protection-needed-p (policy observed)
  (or (not (equal (render-ssh-policy) (getf observed :ssh)))
      (not (equal (render-ssh-jail policy (getf observed :ports)) (getf observed :jail)))
      (not (getf observed :key-only)) (not (getf observed :running))
      (not (equal (princ-to-string (ssh-protection-max-retries policy)) (getf observed :max-retries)))
      (not (equal (princ-to-string (ssh-protection-find-time policy)) (getf observed :find-time)))
      (not (equal (princ-to-string (ssh-protection-ban-time policy)) (getf observed :ban-time)))))

(defun apply-ssh-protection (policy)
  (let ((old (when (probe-file *ssh-policy-file*) (uiop:read-file-string *ssh-policy-file*))))
    (handler-case
        (progn
          (write-text-file *ssh-policy-file* (render-ssh-policy))
          (host-command '("/usr/sbin/sshd" "-t"))
          (unless (ssh-key-only-p (ssh-effective-policy))
            (error "Existing SSH configuration overrides Hearth's key-only policy; resolve it before continuing."))
          (host-command '("systemctl" "reload" "ssh.service")))
      (error (condition)
        (if old (write-text-file *ssh-policy-file* old)
            (when (probe-file *ssh-policy-file*) (delete-file *ssh-policy-file*)))
        (error condition))))
  (let ((old (when (probe-file *ssh-jail-file*) (uiop:read-file-string *ssh-jail-file*))))
    (handler-case
        (progn
          (write-text-file *ssh-jail-file* (render-ssh-jail policy (ssh-listening-ports)))
          (host-command '("fail2ban-client" "--test"))
          (host-command '("systemctl" "enable" "--now" "fail2ban.service"))
          ;; Bookworm starts the daemon asynchronously. Keep the journal
          ;; backend configuration in place while it reads the jail.
          (unless (loop repeat 50
                        when (zerop (host-command '("fail2ban-client" "ping") :check nil)) return t
                        do (sleep .2))
            (error "Fail2ban did not become ready."))
          (host-command '("fail2ban-client" "reload" "sshd"))
          (unless (loop repeat 10
                        when (not (ssh-protection-needed-p policy (ssh-protection-observation))) return t
                        do (sleep .1))
            (error "Effective SSH protection differs from the Git policy; check conflicting Fail2ban configuration.")))
      (error (condition)
        (if old (write-text-file *ssh-jail-file* old)
            (when (probe-file *ssh-jail-file*) (delete-file *ssh-jail-file*)))
        (error condition)))))
