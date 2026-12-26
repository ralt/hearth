(in-package :hearth)

(defparameter *firewall-file* #P"/etc/hearth/firewall.nft")
(defparameter *firewall-unit* #P"/etc/systemd/system/hearth-firewall.service")

(defun firewall-dependency-text ()
  (format nil "[Unit]~%Requires=hearth-firewall.service~%After=hearth-firewall.service~%"))

(defun firewall-dependency-files ()
  '(#P"/etc/systemd/system/ssh.service.d/hearth-firewall.conf"
    #P"/etc/systemd/system/hearth.service.d/hearth-firewall.conf"))

(defun render-firewall (policy)
  "Replace only our inet table atomically; preserve other tables, including bans."
  (with-output-to-string (stream)
    (format stream "# Managed by Hearth. Both address families, both directions.~%add table inet hearth~%delete table inet hearth~%table inet hearth {~%")
    (dolist (direction '(:incoming :outgoing))
      (let ((input (eq direction :incoming)))
        (format stream "    chain ~A {~%        type filter hook ~A priority -10; policy drop;~%        ct state established,related accept~%        ct state invalid drop~%        ~A lo accept~%"
                (if input "input" "output") (if input "input" "output") (if input "iifname" "oifname"))
        (unless input
          (format stream "        meta skuid 0 accept~%"))
        ;; Error messages and link-local control are not public application
        ;; listeners. Preserve PMTU, IPv6 neighbor discovery, and DHCP leases.
        (format stream "        ip protocol icmp icmp type { destination-unreachable, time-exceeded, parameter-problem } accept~%        meta l4proto ipv6-icmp icmpv6 type { destination-unreachable, packet-too-big, time-exceeded, parameter-problem } accept~%        ip6 hoplimit 255 icmpv6 type { nd-router-solicit, nd-router-advert, nd-neighbor-solicit, nd-neighbor-advert } accept~%")
        (if input
            (format stream "        udp sport 67 udp dport 68 accept~%        ip6 saddr fe80::/10 udp sport 547 udp dport 546 accept~%")
            (format stream "        udp sport 68 udp dport 67 accept~%        ip6 daddr ff02::1:2 udp sport 546 udp dport 547 accept~%"))
        (dolist (protocol '(:tcp :udp))
          (let ((ports (sort (loop for (kind port) in (if input (firewall-incoming policy) (firewall-outgoing policy))
                                  when (eq kind protocol) collect port) #'<)))
            (when ports
              (format stream "        ~A dport { ~{~D~^, ~} } accept~%" (string-downcase (symbol-name protocol)) ports))))
        (format stream "    }~%")))
    (format stream "    chain forward {~%        type filter hook forward priority -10; policy drop;~%    }~%}~%")))

(defun render-firewall-unit ()
  (format nil "[Unit]~%Description=Hearth default-deny network policy~%DefaultDependencies=no~%After=local-fs.target systemd-modules-load.service nftables.service~%Before=network-pre.target shutdown.target~%Wants=network-pre.target~%Conflicts=shutdown.target~%OnFailure=emergency.target~%OnFailureJobMode=isolate~%~%[Service]~%Type=oneshot~%ExecStart=/usr/sbin/nft -f ~A~%ExecReload=/usr/sbin/nft -f ~A~%RemainAfterExit=yes~%~%[Install]~%WantedBy=multi-user.target~%"
          *firewall-file* *firewall-file*))

(defun current-firewall ()
  (handler-case
      (multiple-value-bind (out error code)
          (uiop:run-program '("/usr/sbin/nft" "-n" "-s" "list" "table" "inet" "hearth")
                            :output :string :error-output nil :ignore-error-status t)
        (declare (ignore error)) (when (zerop code) out))
    (error () nil)))

(defun firewall-observation ()
  (let ((record (state-path "firewall.sexp")))
    (list :configuration (when (probe-file *firewall-file*) (uiop:read-file-string *firewall-file*))
          :unit (when (probe-file *firewall-unit*) (uiop:read-file-string *firewall-unit*))
          :dependencies (every (lambda (path) (and (probe-file path)
                                                   (equal (firewall-dependency-text) (uiop:read-file-string path))))
                               (firewall-dependency-files))
          :kernel (current-firewall)
          :expected (when (probe-file record) (getf (read-observation record) :kernel))
          :running (and (system-active-p "hearth-firewall.service") (unit-enabled-p "hearth-firewall.service")))))

(defun firewall-needed-p (policy observed)
  (or (not (equal (render-firewall policy) (getf observed :configuration)))
      (not (equal (render-firewall-unit) (getf observed :unit)))
      (not (getf observed :dependencies))
      (not (getf observed :kernel))
      (not (equal (getf observed :expected) (getf observed :kernel)))
      (not (getf observed :running))))

(defun ssh-listening-ports ()
  (let ((ports
          (loop for line in (uiop:split-string
                             (uiop:run-program '("/usr/sbin/sshd" "-T") :output :string)
                             :separator '(#\Newline))
                when (uiop:string-prefix-p "port " line) collect (parse-integer line :start 5))))
    (or ports (error "Cannot determine SSH ports; refusing to risk administrator access."))))

(defun check-firewall-management-access (policy)
  (unless (some (lambda (port) (member (list :tcp port) (firewall-incoming policy) :test #'equal))
                (ssh-listening-ports))
    (error "The Git configuration must explicitly allow an active SSH TCP port before network policy can change.")))

(defun apply-firewall (policy)
  (check-firewall-management-access policy)
  (let* ((text (render-firewall policy))
         (candidate (state-path "firewall-candidate.nft")))
    (write-text-file candidate text)
    (host-command (list "/usr/sbin/nft" "--check" "--file" (namestring candidate)))
    ;; Persist before applying. A crash at any later step leaves a validated
    ;; default-deny policy for the next boot. Never flush the global ruleset.
    (write-text-file *firewall-file* text)
    (host-command (list "/usr/sbin/nft" "--file" (namestring *firewall-file*)))
    (write-text-file *firewall-unit* (render-firewall-unit))
    (dolist (path (firewall-dependency-files)) (write-text-file path (firewall-dependency-text)))
    (host-command '("systemctl" "daemon-reload"))
    (host-command '("systemctl" "enable" "--now" "hearth-firewall.service"))
    (write-observation (state-path "firewall.sexp") (list :kernel (current-firewall)))))
