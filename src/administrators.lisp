(in-package :hearth)

(defparameter *administrator-keys-file* #P"/etc/hearth/administrator-authorized-keys")
(defparameter *administrator-ssh-file* #P"/etc/ssh/sshd_config.d/00-hearth-administrators.conf")

(defun ssh-public-key-line-p (line)
  (let* ((first (authorized-key-first-field line))
         (rest (string-left-trim '(#\Space #\Tab) (subseq line (length first))))
         (type (if (some (lambda (prefix) (uiop:string-prefix-p prefix first))
                         '("ssh-" "ecdsa-" "sk-")) first (authorized-key-first-field rest))))
    (and (some (lambda (prefix) (uiop:string-prefix-p prefix type)) '("ssh-ed25519" "ssh-rsa" "ecdsa-sha2-" "sk-"))
         (not (some (lambda (option) (uiop:string-prefix-p "command=" option)) (authorized-key-options first))))))

(defun administrator-keys-text (machine)
  (when (machine-administrators machine)
    (format nil "~{~A~%~}" (remove-duplicates
                           (mapcar (lambda (key) (string-trim '(#\Space #\Tab #\Return) key)) (machine-administrators machine))
                           :test #'equal))))

(defun render-administrator-ssh ()
  (format nil "# Managed administrator keys from hearth.lisp.~%Match User root~%    AuthorizedKeysFile ~A~%    AuthorizedKeysCommand none~%    TrustedUserCAKeys none~%Match all~%" *administrator-keys-file*))

(defun administrators-observation ()
  (list :root (when (probe-file *administrator-keys-file*) (uiop:read-file-string *administrator-keys-file*))
        :git (when (probe-file *git-keys-file*) (uiop:read-file-string *git-keys-file*))
        :ssh (when (probe-file *administrator-ssh-file*) (uiop:read-file-string *administrator-ssh-file*))))

(defun administrators-needed-p (machine observed)
  (let ((keys (administrator-keys-text machine)))
    (and keys (or (not (equal keys (getf observed :root))) (not (equal keys (getf observed :git)))
                  (not (equal (render-administrator-ssh) (getf observed :ssh)))))))

(defun apply-administrators (machine root)
  (let* ((keys (validate-git-public-keys (administrator-keys-text machine)))
         (files (list *administrator-keys-file* *git-keys-file* *administrator-ssh-file*))
         (previous (mapcar (lambda (path) (when (probe-file path) (uiop:read-file-string path))) files)))
    (handler-case
        (progn
          (write-text-file *administrator-keys-file* keys)
          (write-text-file *git-keys-file* keys)
          (write-text-file *administrator-ssh-file* (render-administrator-ssh))
          (host-command '("/usr/sbin/sshd" "-t"))
          (let ((effective (uiop:run-program '("/usr/sbin/sshd" "-T" "-C" "user=root,host=localhost,addr=127.0.0.1") :output :string)))
            (unless (search (format nil "authorizedkeysfile ~A" *administrator-keys-file*) effective)
              (error "Existing root SSH settings override the declared administrator keys.")))
          (host-command '("systemctl" "reload" "ssh.service"))
          (write-observation (merge-pathnames "git-transport.sexp" root)
                             (list :user "git" :key-source (namestring *administrator-keys-file*)
                                   :ssh-ports (ssh-listening-ports))))
      (error (condition)
        (loop for path in files for old in previous do
          (if old (write-text-file path old) (when (probe-file path) (delete-file path))))
        (error condition)))))
