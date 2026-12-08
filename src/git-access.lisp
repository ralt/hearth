(in-package :hearth)

(defparameter *git-ssh-file* #P"/etc/ssh/sshd_config.d/01-hearth-git.conf")
(defparameter *git-keys-file* #P"/etc/hearth/git-authorized-keys")
(defparameter *git-home* "/var/lib/hearth-git")

(defun authorized-key-first-field (line)
  "OpenSSH options may contain quoted whitespace and escaped quotes."
  (loop with quoted = nil with escaped = nil
        for char across line for index from 0 do
          (cond (escaped (setf escaped nil))
                ((char= char #\\) (setf escaped t))
                ((char= char #\") (setf quoted (not quoted)))
                ((and (not quoted) (find char '(#\Space #\Tab)))
                 (return-from authorized-key-first-field (subseq line 0 index))))
        finally (when quoted (error "Unterminated quote in public-key options.")))
  line)

(defun authorized-key-options (field)
  (loop with start = 0 with quoted = nil with escaped = nil with result = nil
        for char across field for index from 0 do
          (cond (escaped (setf escaped nil))
                ((char= char #\\) (setf escaped t))
                ((char= char #\") (setf quoted (not quoted)))
                ((and (not quoted) (char= char #\,))
                 (push (subseq field start index) result) (setf start (1+ index))))
        finally (return (nreverse (cons (subseq field start) result)))))

(defun validate-git-public-keys (text)
  (when (search "PRIVATE KEY" text) (error "Git authorization requires public keys, never a private key."))
  (let ((keys nil))
    (dolist (raw (uiop:split-string text :separator '(#\Newline)))
      (let ((line (string-trim '(#\Space #\Tab #\Return) raw)))
        (unless (or (zerop (length line)) (char= (char line 0) #\#))
          (when (some (lambda (option) (uiop:string-prefix-p "command=" option))
                      (authorized-key-options (authorized-key-first-field line)))
            (error "A forced-command SSH key is not an unrestricted administrator key. Supply an administrator public-key file with --git-authorized-keys."))
          (uiop:with-temporary-file (:stream stream :pathname path)
            (write-line line stream) (finish-output stream)
            (unless (zerop (nth-value 2 (uiop:run-program (list "ssh-keygen" "-l" "-f" (namestring path))
                                                         :output nil :error-output nil :ignore-error-status t)))
              (error "Invalid SSH public-key entry in Git authorization file.")))
          (push line keys))))
    (unless keys (error "No administrator public keys found. Use --git-authorized-keys FILE to select a public-key file."))
    (format nil "~{~A~%~}" (remove-duplicates (nreverse keys) :test #'equal))))

(defun bootstrap-key-source (root explicit)
  (let* ((record (merge-pathnames "git-transport.sexp" root))
         (source (or explicit (when (probe-file record) (getf (read-observation record) :key-source))
                     "/root/.ssh/authorized_keys")))
    (unless (and (single-line-p source) (uiop:absolute-pathname-p source) (probe-file source))
      (error "Administrator public-key file not found. Use --git-authorized-keys FILE; the default is /root/.ssh/authorized_keys."))
    (values (namestring (truename source)) (validate-git-public-keys (uiop:read-file-string source)))))

(defun git-transport-group (root)
  (when (probe-file (merge-pathnames "git-transport.sexp" root))
    (parse-integer (string-trim '(#\Space #\Newline) (uiop:run-program '("id" "-g" "git") :output :string)))))

(defun render-git-ssh (root)
  (format nil "# Managed by Hearth. Git transport has no interactive shell or tunnels.~%Match User git~%    AuthorizedKeysFile ~A~%    AuthorizedKeysCommand none~%    TrustedUserCAKeys none~%    AuthenticationMethods publickey~%    PasswordAuthentication no~%    KbdInteractiveAuthentication no~%    DisableForwarding yes~%    PermitTTY no~%    PermitUserRC no~%    PermitTunnel no~%    ForceCommand ~A git-shell ~A~%Match all~%"
          *git-keys-file* (shell-word (namestring (controller-location root)))
          (shell-word (namestring (merge-pathnames "repository.git/" root)))))

(defun check-git-ssh-policy (root)
  (let* ((text (uiop:run-program '("/usr/sbin/sshd" "-T" "-C" "user=git,host=localhost,addr=127.0.0.1") :output :string))
         (lines (mapcar (lambda (line) (string-trim '(#\Space #\Tab) line))
                        (uiop:split-string text :separator '(#\Newline)))))
    (unless (every (lambda (line) (member line lines :test #'equal))
                   (list "disableforwarding yes" "permittty no" "permituserrc no"
                         "authenticationmethods publickey" "authorizedkeyscommand none" "trustedusercakeys none"
                         (format nil "authorizedkeysfile ~A" *git-keys-file*)
                         (format nil "forcecommand ~A git-shell ~A" (shell-word (namestring (controller-location root)))
                                 (shell-word (namestring (merge-pathnames "repository.git/" root))))))
      (error "Existing SSH settings override the restricted git account; refusing to reload SSH."))))

(defun ensure-git-account ()
  (multiple-value-bind (record error code)
      (uiop:run-program '("getent" "passwd" "git") :output :string :error-output nil :ignore-error-status t)
    (declare (ignore error))
    (if (zerop code)
        (let ((fields (uiop:split-string (string-trim '(#\Newline) record) :separator '(#\:))))
          (unless (and (= 7 (length fields)) (equal (sixth fields) *git-home*)
                       (equal (seventh fields) "/bin/sh") (not (equal (third fields) "0")))
            (error "An existing git account is not managed by Hearth; refusing to replace it.")))
        (host-command (list "useradd" "--system" "--user-group" "--no-create-home" "--home-dir" *git-home*
                            "--shell" "/bin/sh" "git"))))
  ;; The account cannot install shell startup files or its own authorized keys.
  (host-command (list "install" "-d" "-m" "0755" "-o" "root" "-g" "root" *git-home*)))

(defun install-git-transport (root repository key-source public-keys)
  (ensure-git-account)
  (host-command '("install" "-d" "-m" "0755" "/etc/hearth"))
  (let ((hooks (repository-hooks repository)))
    (host-command (list "install" "-d" "-m" "0755" "-o" "root" "-g" "root" (namestring hooks)))
    (write-text-file (merge-pathnames "post-receive" hooks)
                     (format nil "#!/bin/sh~%exec ~A notify --state-root ~A~%"
                             (shell-word (namestring (controller-location root))) (shell-word (namestring root))) :mode #o755)
    (write-text-file (merge-pathnames "pre-receive" hooks)
                     (format nil "#!/bin/sh~%exec ~A validate-receive ~A --state-root ~A~%"
                             (shell-word (namestring (controller-location root))) (shell-word (namestring repository))
                             (shell-word (namestring root))) :mode #o755))
  (host-command (list "chown" "-R" "git:git" (namestring repository)))
  (host-command (list "chmod" "0700" (namestring repository)))
  ;; A specific trust entry is passed by controller-side commands. No global
  ;; safe.directory exception is installed for other repositories.
  (host-command (list "runuser" "-u" "git" "--" "git" "--git-dir" (namestring repository)
                      "config" "core.hooksPath" (namestring (repository-hooks repository))))
  (let ((old-ssh (when (probe-file *git-ssh-file*) (uiop:read-file-string *git-ssh-file*)))
        (old-keys (when (probe-file *git-keys-file*) (uiop:read-file-string *git-keys-file*))))
    (handler-case
        (progn
          (write-text-file *git-keys-file* public-keys :mode #o644)
          (write-text-file *git-ssh-file* (render-git-ssh root))
          (host-command '("/usr/sbin/sshd" "-t"))
          (check-git-ssh-policy root)
          (host-command '("systemctl" "reload" "ssh.service"))
          (write-observation (merge-pathnames "git-transport.sexp" root)
                             (list :user "git" :key-source key-source :ssh-ports (ssh-listening-ports))))
      (error (condition)
        (if old-ssh (write-text-file *git-ssh-file* old-ssh)
            (when (probe-file *git-ssh-file*) (delete-file *git-ssh-file*)))
        (if old-keys (write-text-file *git-keys-file* old-keys)
            (when (probe-file *git-keys-file*) (delete-file *git-keys-file*)))
        (error condition)))))
