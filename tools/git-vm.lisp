(in-package :hearth-tools)

(defun git-ssh-arguments (&optional key)
  (let ((arguments (copy-list (ssh-arguments))))
    (setf (car (last arguments)) "git@127.0.0.1")
    (when key (setf (third arguments) (namestring key)))
    arguments))

(defun git-transport-prefix (&optional key)
  (list "env" (concatenate 'string "GIT_SSH_COMMAND="
                           (format nil "~{~A~^ ~}" (mapcar #'hearth::shell-word (butlast (git-ssh-arguments key)))))
        "git"))

(defun ssh-git-rejected-p (arguments &optional key)
  (not (zerop (nth-value 1 (command (append (git-ssh-arguments key) arguments) :check nil)))))

(defun prepare-legacy-git-fixture ()
  "Reset only the disposable VM to the publicly released 0.2.0 layout."
  (command (append (ssh-arguments) '("cat > /tmp/hearth-legacy.deb")) :input (project "build/packages/hearth_0.2.0_amd64.deb"))
  (command (append (ssh-arguments) '("cat > /tmp/hearth-legacy.lisp")) :input (make-string-input-stream (routing-fixture nil)))
  (guest "systemctl stop hearth.service"
         "rm -f /etc/ssh/sshd_config.d/01-hearth-git.conf /etc/ssh/sshd_config.d/00-hearth-administrators.conf"
         "systemctl reload ssh.service"
         "chown -R root:root /var/lib/hearth/repository.git"
         "git -c core.hooksPath=/dev/null --git-dir=/var/lib/hearth/repository.git worktree add --detach /opt/hearth-legacy-fixture main"
         "cp /tmp/hearth-legacy.lisp /opt/hearth-legacy-fixture/hearth.lisp"
         "git -C /opt/hearth-legacy-fixture add hearth.lisp"
         "git -C /opt/hearth-legacy-fixture -c core.hooksPath=/dev/null -c user.name=Hearth -c user.email=test@example.invalid commit --allow-empty -m 'Prepare the legacy migration fixture'"
         "hearth_legacy_commit=$(git -C /opt/hearth-legacy-fixture rev-parse HEAD); git --git-dir=/var/lib/hearth/repository.git update-ref refs/heads/main \"$hearth_legacy_commit\""
         "git --git-dir=/var/lib/hearth/repository.git worktree remove /opt/hearth-legacy-fixture"
         "rm -f /var/lib/hearth/git-transport.sexp"
         "DEBIAN_FRONTEND=noninteractive apt-get install -y --allow-downgrades /tmp/hearth-legacy.deb > /opt/hearth/build/legacy-install.log 2>&1"
         "/usr/bin/hearth bootstrap --name Maple > /opt/hearth/build/legacy-bootstrap.log 2>&1")
  (vm-wait-ready))

(fiveam:in-suite vm-integration)
(fiveam:test git-account-migration
  (prepare-legacy-git-fixture)
  (fiveam:is (equal (format nil "0.2.0~%") (guest "/usr/bin/hearth --version")))
  (let ((head (guest "git --git-dir=/var/lib/hearth/repository.git rev-parse main"))
        (keys (guest "sha256sum /root/.ssh/authorized_keys"))
        (application (guest "systemctl show hearth-example.service --property=MainPID --value")))
    (command (append (ssh-arguments) '("cat > /tmp/hearth-upgrade.deb"))
             :input (project (format nil "build/packages/hearth_~A_amd64.deb" hearth::+version+)))
    (guest "DEBIAN_FRONTEND=noninteractive apt-get install -y /tmp/hearth-upgrade.deb > /opt/hearth/build/git-package-upgrade.log 2>&1")
    (fiveam:is (equal application (guest "systemctl show hearth-example.service --property=MainPID --value")))
    (fiveam:is (equal (format nil "inactive~%") (guest "systemctl is-active hearth.service || true")))
    (format t "~&Upgraded the package; migrating with plain hearth bootstrap.~%") (finish-output)
    (guest "/usr/bin/hearth bootstrap > /opt/hearth/build/git-bootstrap.log 2>&1")
    (vm-wait-ready)
    (fiveam:is (equal "" (guest (format nil "runuser -u git -- git --git-dir=/var/lib/hearth/repository.git merge-base --is-ancestor ~A main"
                                        (string-trim '(#\Newline) head)))))
    (fiveam:is (not (null (search ":name \"Maple\"" (guest "runuser -u git -- git --git-dir=/var/lib/hearth/repository.git show main:hearth.lisp")))))
    (fiveam:is (equal keys (guest "sha256sum /root/.ssh/authorized_keys")))
    (fiveam:is (equal (format nil "git:git~%") (guest "stat -c '%U:%G' /var/lib/hearth/repository.git")))
    (fiveam:is (equal (format nil "root:git:660~%") (guest "stat -c '%U:%G:%a' /var/lib/hearth/control.sock"))))
  (with-temporary-directory (directory "hearth-git-user")
    (let ((checkout (merge-pathnames "maple/" directory)))
      (command (append (git-transport-prefix) (list "clone" "git@127.0.0.1:maple.git" checkout)))
      (fiveam:is (not (null (search "main.c" (command (list "git" "-C" checkout "ls-files"))))))
      (fiveam:is (ssh-git-rejected-p '("id")))
      (fiveam:is (ssh-git-rejected-p '("git-upload-pack '/etc'")))
      (fiveam:is (ssh-git-rejected-p '("git-upload-pack 'maple.git'; id")))
      (fiveam:is (not (zerop (nth-value 1
                                       (command (append (butlast (git-ssh-arguments))
                                                        '("-s" "git@127.0.0.1" "sftp")) :check nil)))))
      (fiveam:is (not (zerop (nth-value 1
                                       (command (append (butlast (git-ssh-arguments))
                                                        '("-W" "127.0.0.1:7474" "git@127.0.0.1")) :check nil)))))
      (fiveam:is (not (null (search "ok"
                                   (command (append (butlast (ssh-arguments))
                                                    '("-W" "127.0.0.1:7474" "root@127.0.0.1"))
                                            :input (make-string-input-stream (format nil "GET /health HTTP/1.0~C~CHost: localhost~C~C~C~C" #\Return #\Newline #\Return #\Newline #\Return #\Newline)))))))
      (fiveam:is (equal (format nil "blocked~%")
                       (guest "if runuser -u git -- test -w /var/lib/hearth/git-hooks; then echo writable; else echo blocked; fi")))
      (fiveam:is (equal (format nil "blocked~%")
                       (guest "if runuser -u nobody -- /usr/bin/hearth notify 2>/dev/null; then echo allowed; else echo blocked; fi")))
      (format t "~&Git SSH rejects shells, foreign paths, injection, SFTP, and forwarding; root tunneling still works.~%") (finish-output)
      ;; Keep the hook root-owned, and record the actual receiver identity.
      (guest "sed -i '2i id -u > /tmp/hearth-git-receiver.uid' /var/lib/hearth/git-hooks/post-receive")
      (text-file (merge-pathnames "git-user-probe.txt" checkout) "Delivered through the dedicated Git account.")
      (command (list "git" "-C" checkout "add" "git-user-probe.txt"))
      (command (list "git" "-C" checkout "-c" "user.name=Hearth" "-c" "user.email=test@example.invalid"
                      "commit" "--allow-empty" "-m" "Deploy through the restricted Git account"))
      (let ((revision (string-trim '(#\Newline) (command (list "git" "-C" checkout "rev-parse" "HEAD")))))
        (command (append (git-transport-prefix) (list "-C" checkout "push" "origin" "main")))
        (vm-wait-ready revision)
        (fiveam:is (equal (guest "id -u git") (guest "cat /tmp/hearth-git-receiver.uid"))))
      (let ((pid (guest "systemctl show hearth-example.service --property=MainPID --value")))
        (guest "/usr/bin/hearth bootstrap >> /opt/hearth/build/git-bootstrap.log 2>&1")
        (vm-wait-ready)
        (fiveam:is (equal pid (guest "systemctl show hearth-example.service --property=MainPID --value")))))
    (let ((key (merge-pathnames "alternate" directory)))
      (command (list "ssh-keygen" "-q" "-t" "ed25519" "-N" "" "-f" key))
      (command (append (ssh-arguments) '("cat > /root/hearth-git-alternate.pub"))
               :input (pathname (concatenate 'string (namestring key) ".pub")))
      (unwind-protect
           (progn
             (guest "/usr/bin/hearth bootstrap --git-authorized-keys /root/hearth-git-alternate.pub >> /opt/hearth/build/git-bootstrap.log 2>&1")
             (let ((*vm-administrator-key* key))
               (vm-wait-ready)
               (fiveam:is (ssh-git-rejected-p '("git-upload-pack 'maple.git'") (vm-path "id_ed25519")))
               (fiveam:is (not (null (search "refs/heads/main"
                                           (command (append (git-transport-prefix key) '("ls-remote" "git@127.0.0.1:maple.git")))))))
               (guest "/usr/bin/hearth bootstrap >> /opt/hearth/build/git-bootstrap.log 2>&1")
               (vm-wait-ready)
               (fiveam:is (not (null (search "refs/heads/main"
                                           (command (append (git-transport-prefix key) '("ls-remote" "git@127.0.0.1:maple.git")))))))))
        (handler-case
            (let ((*vm-administrator-key* key))
              (guest "/usr/bin/hearth bootstrap --git-authorized-keys /root/.ssh/authorized_keys >> /opt/hearth/build/git-bootstrap.log 2>&1"))
          (error () (guest "/usr/bin/hearth bootstrap --git-authorized-keys /root/.ssh/authorized_keys >> /opt/hearth/build/git-bootstrap.log 2>&1")))
        (guest "rm -f /root/hearth-git-alternate.pub /tmp/hearth-git-receiver.uid /tmp/hearth-upgrade.deb /tmp/hearth-legacy.deb")
        (vm-wait-ready))))
  (format t "~&PASS: 0.2.0 package migration, preserved history/root keys, non-root receive/deployment, SSH restrictions, key override/revocation, and repeated bootstrap.~%"))
