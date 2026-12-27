(in-package :hearth-tools)

(defun prepare-network-probes ()
  (guest "install -d -m 0700 /opt/hearth-network"
         "ip netns del hearth-probe 2>/dev/null || true"
         "ip link del hth-host 2>/dev/null || true"
         "ip netns add hearth-probe"
         "ip link add hth-host type veth peer name hth-peer"
         "ip link set hth-peer netns hearth-probe"
         "ip addr add 192.0.2.1/24 dev hth-host"
         "ip -6 addr add fd42:6865:6172::1/64 dev hth-host nodad"
         "ip link set hth-host up"
         "ip -n hearth-probe addr add 192.0.2.2/24 dev hth-peer"
         "ip -n hearth-probe -6 addr add fd42:6865:6172::2/64 dev hth-peer nodad"
         "ip -n hearth-probe link set hth-peer up"
         "ip -n hearth-probe link set lo up")
  (dolist (item '(("in4" "socat TCP4-LISTEN:19080,bind=192.0.2.1,reuseaddr,fork EXEC:/bin/cat")
                  ("in6" "socat TCP6-LISTEN:19080,bind=[fd42:6865:6172::1],reuseaddr,fork EXEC:/bin/cat")
                  ("out4" "ip netns exec hearth-probe socat TCP4-LISTEN:19081,bind=192.0.2.2,reuseaddr,fork EXEC:/bin/cat")
                  ("out6" "ip netns exec hearth-probe socat TCP6-LISTEN:19081,bind=[fd42:6865:6172::2],reuseaddr,fork EXEC:/bin/cat")))
    (guest (format nil "systemctl stop hearth-test-~A.service 2>/dev/null || true" (first item))
           (format nil "systemctl reset-failed hearth-test-~A.service 2>/dev/null || true" (first item))
           (format nil "systemd-run --unit=hearth-test-~A ~A" (first item) (second item)))))

(defun stop-network-probes ()
  (guest "systemctl stop hearth-test-in4.service hearth-test-in6.service hearth-test-out4.service hearth-test-out6.service 2>/dev/null || true"
         "ip netns del hearth-probe 2>/dev/null || true"
         "ip link del hth-host 2>/dev/null || true"))

(defun network-probe (incoming ipv6 &key root)
  (guest (format nil "~A sh -c ~A"
                 (cond (incoming "ip netns exec hearth-probe") (root "") (t "runuser -u nobody --"))
                 (hearth::shell-word
                  (format nil "printf hearth-probe | timeout 4 socat -t 1 - ~A:~A:~D,connect-timeout=2 2>/dev/null || true"
                          (if ipv6 "TCP6" "TCP4")
                          (if ipv6 (if incoming "[fd42:6865:6172::1]" "[fd42:6865:6172::2]")
                              (if incoming "192.0.2.1" "192.0.2.2"))
                          (if incoming 19080 19081))))))

(defun network-fixture (open)
  (let ((text (routing-fixture nil)))
    (if open
        (cl-ppcre:regex-replace "\\(\"deb.debian.org\" :tcp 80 443\\)"
                               (cl-ppcre:regex-replace "\\(:tcp 22\\)" text "(:tcp 22) (:tcp 19080)")
                               "(\"deb.debian.org\" :tcp 80 443) (\"192.0.2.2\" :tcp 19081) (\"fd42:6865:6172::2\" :tcp 19081)") text)))

(fiveam:in-suite vm-integration)
(fiveam:test secured-vm
  (guest "DEBIAN_FRONTEND=noninteractive apt-get install -y socat iproute2 > /opt/hearth/build/network-fixtures.log 2>&1")
  (with-temporary-directory (directory "hearth-security")
    (let* ((checkout (merge-pathnames "maple/" directory))
           (transport (format nil "~{~A~^ ~}" (mapcar #'hearth::shell-word (butlast (ssh-arguments)))))
           (original nil))
      (command (list "env" (concatenate 'string "GIT_SSH_COMMAND=" transport) "git" "clone"
                      "git@127.0.0.1:maple.git" checkout))
      (setf original (uiop:read-file-string (merge-pathnames "hearth.lisp" checkout)))
      (unwind-protect
           (progn
             (vm-wait-ready (push-vm-configuration checkout (network-fixture nil) "Keep incoming and outgoing traffic closed by default"))
             (prepare-network-probes)
             (format t "~&Testing default-deny against real IPv4 and IPv6 listeners in both directions.~%") (finish-output)
             (dolist (incoming '(t nil))
               (dolist (ipv6 '(nil t)) (fiveam:is (equal "" (network-probe incoming ipv6)))))
             (dolist (ipv6 '(nil t))
               (fiveam:is (equal "hearth-probe" (network-probe nil ipv6 :root t))))
             (vm-wait-ready (push-vm-configuration checkout (network-fixture t) "Explicitly allow the probe ports"))
             (dolist (incoming '(t nil))
               (dolist (ipv6 '(nil t)) (fiveam:is (equal "hearth-probe" (network-probe incoming ipv6)))))
             (fiveam:is (not (null (search "authenticationmethods publickey" (guest "/usr/sbin/sshd -T")))))
             (format t "~&Generating failed SSH logins from the separate network namespace.~%") (finish-output)
             (guest "for attempt in 1 2 3 4 5 6; do ip netns exec hearth-probe ssh -o ConnectTimeout=2 -o ConnectionAttempts=1 -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o PubkeyAuthentication=no invalid-hearth@192.0.2.1 true >> /opt/hearth-network/failed-logins.log 2>&1 || true; done")
             (wait-guest-output "fail2ban-client status sshd" "192.0.2.2")
             (fiveam:is (equal "" (guest "ip netns exec hearth-probe ssh-keyscan -T 2 192.0.2.1 2>/dev/null || true")))
             (guest "for attempt in 1 2 3 4 5 6; do ip netns exec hearth-probe ssh -6 -o ConnectTimeout=2 -o ConnectionAttempts=1 -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o PubkeyAuthentication=no invalid-hearth@fd42:6865:6172::1 true >> /opt/hearth-network/failed-logins.log 2>&1 || true; done")
             (wait-guest-output "fail2ban-client status sshd" "fd42:6865:6172::2")
             (fiveam:is (equal "" (guest "ip netns exec hearth-probe ssh-keyscan -6 -T 2 fd42:6865:6172::1 2>/dev/null || true")))
             (guest "nft add rule inet hearth input tcp dport 19082 accept" (format nil "~A notify" (vm-controller)))
             (assert-that (loop repeat 60 when (not (search "19082" (guest "nft list table inet hearth"))) return t do (sleep 2))
                          "Firewall drift was not repaired")
             (fiveam:is (not (null (search "192.0.2.2" (guest "nft list table inet f2b-table")))))
             (fiveam:is (not (null (search "fd42:6865:6172::2" (guest "nft list table inet f2b-table")))))
             (vm-wait-ready (push-vm-configuration checkout (network-fixture nil) "Close the probe ports again"))
             (dolist (incoming '(t nil))
               (dolist (ipv6 '(nil t)) (fiveam:is (equal "" (network-probe incoming ipv6)))))
             (guest "fail2ban-client set sshd unbanip 192.0.2.2")
             (guest "fail2ban-client set sshd unbanip fd42:6865:6172::2")
             (stop-network-probes)
             (let ((boot (guest "cat /proc/sys/kernel/random/boot_id")))
               (format t "~&Rebooting the disposable VM to verify persistent protection.~%") (finish-output)
               (vm-script (format nil "systemctl reboot~%") :check nil)
               (assert-that (loop repeat 180 for current = (ignore-errors (guest "cat /proc/sys/kernel/random/boot_id"))
                                  when (and current (not (equal boot current))) return t do (sleep 2)) "VM did not reboot")
               (vm-wait-ready)
               (fiveam:is (not (null (search "hook output priority -10; policy drop;" (guest "nft -n list table inet hearth")))))
               (fiveam:is (not (null (search "Status for the jail: sshd" (guest "fail2ban-client status sshd")))))
               (prepare-network-probes)
               (dolist (incoming '(t nil))
                 (dolist (ipv6 '(nil t)) (fiveam:is (equal "" (network-probe incoming ipv6))))))
             (format t "~&PASS: bidirectional default-deny, IPv4/IPv6, explicit Git openings/closures, key-only SSH, automatic bans, drift repair preserving bans, and protected reboot.~%"))
        (stop-network-probes)
        (vm-wait-ready (push-vm-configuration checkout original "Restore the test machine's network policy"))))))

(defun run-vm-security (&optional background-p)
  (if background-p (background "scripts/vm-security.lisp" nil (vm-path "security-driver.log"))
      (unless (fiveam:run! 'secured-vm) (error "Security VM regression failed"))))

(fiveam:test bootstrap-network-policy
  (let ((pid (guest "systemctl show hearth-example.service --property=MainPID --value")))
    (unwind-protect
         (progn
           (guest (format nil "~A bootstrap --name Maple --state-root /var/lib/hearth-bootstrap-probe/ > /opt/hearth/build/bootstrap-network.log 2>&1" (vm-controller)))
           (vm-wait-ready)
           (let* ((seed (guest "runuser -u git -- git --git-dir=/var/lib/hearth-bootstrap-probe/repository.git show main:hearth.lisp"))
                  (head (guest "runuser -u git -- git --git-dir=/var/lib/hearth-bootstrap-probe/repository.git rev-parse main")))
             (text-file (vm-path "bootstrap-config.lisp") seed)
             (fiveam:is (not (null (search ":incoming '((:tcp 22))" seed))))
             (fiveam:is (not (null (search ":outgoing" seed))))
             (guest (format nil "~A bootstrap --name Maple --state-root /var/lib/hearth-bootstrap-probe/ >> /opt/hearth/build/bootstrap-network.log 2>&1" (vm-controller)))
             (vm-wait-ready)
             (fiveam:is (equal head (guest "runuser -u git -- git --git-dir=/var/lib/hearth-bootstrap-probe/repository.git rev-parse main"))))
           (fiveam:is (equal pid (guest "systemctl show hearth-example.service --property=MainPID --value"))))
      (guest (format nil "~A bootstrap --name Maple >> /opt/hearth/build/bootstrap-network.log 2>&1" (vm-controller)))
      (vm-wait-ready)
      (guest "rm -rf /var/lib/hearth-bootstrap-probe")))
  (format t "~&PASS: bootstrap records explicit network openings in Git, repeats without a new commit, and preserves running applications.~%"))
