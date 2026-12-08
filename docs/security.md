# Network and SSH protection

Hearth manages a dedicated VM for trusted administrators. Its firewall denies
new incoming connections, outgoing connections, and forwarding by default,
for IPv4 and IPv6. Openings belong in the machine's Git configuration:

```lisp
(machine
 :firewall
 (firewall :incoming '((:tcp 22) (:tcp 80) (:tcp 443))
           :outgoing '((:udp 53) (:tcp 53) (:tcp 80) (:tcp 443) (:udp 123)))
 :ssh-protection (ssh-protection :max-retries 5 :find-time 600 :ban-time 3600)
 ;; Applications and other machine settings go here.
 )
```

Each pair names a transport protocol and destination port. These rules apply
to the whole VM and both address families. Outgoing DNS, HTTP/HTTPS package
downloads, and NTP are explicit in this example. Builds using another registry
or protocol need the corresponding outgoing opening. Allowed ports are not
restricted to particular remote hosts. This is a host firewall, not isolation
between applications sharing an allowed port.

Established connections and their replies, loopback, DHCP client exchanges,
necessary ICMP errors, and IPv6 neighbor/router discovery remain allowed.
Unsolicited ping requests are denied. Essential network control traffic does
not create a general allowance for new application connections.

## First boot and changes

Bootstrap creates the first Git commit with explicit SSH and outgoing
maintenance rules. The incoming SSH port comes from the machine's OpenSSH
configuration. Clone that repository and edit its existing `hearth.lisp`.
Adding a website's hostname does not add firewall openings: HTTP requires an
explicit incoming TCP 80 rule; automatic HTTPS requires TCP 80 and 443.

A configuration that closes every configured SSH port is rejected before
network changes. Existing SSH sessions survive ordinary policy changes.
Firewall changes apply before application activation and do not wait for
unrelated package work when the required firewall package is already present.

Hearth loads a dedicated nftables `inet hearth` table in one transaction.
It never flushes the global ruleset. Reconciliation compares the persistent
configuration and live table with the last successfully applied policy, then
repairs drift. Other tables, including Fail2ban's bans, are preserved.

`hearth-firewall.service` loads the validated policy before networking at boot.
SSH and Hearth application units depend on it. Stopping the firewall service
does not flush its rules. A boot-time policy-load failure requests emergency
mode rather than proceeding with ordinary services exposed.

## SSH login protection

Hearth requires SSH public-key authentication and disables password and
keyboard-interactive authentication. Root key access and SSH tunnels remain
available. Its drop-in is `/etc/ssh/sshd_config.d/00-hearth.conf`. The effective
configuration is checked before SSH is reloaded; incompatible earlier settings
cause a clear failure.

Debian's Fail2ban watches the SSH journal with its aggressive SSH filter. By
default it bans an address for one hour after five failures within ten minutes.
Its nftables action covers the configured SSH ports, for IPv4 and IPv6. Policy
is in `/etc/fail2ban/jail.d/hearth.local`; reconciliation restores stopped
protection or changed settings. This protection targets SSH abuse; it does not
claim to inspect application requests or provide an application firewall.

```sh
sudo fail2ban-client status sshd
sudo nft list table inet hearth
sudo journalctl -u fail2ban.service
```

Existing administrators retain root-equivalent access. They can inspect or
change the host directly; persistent policy changes should be committed to Git.
The operations view and Swank continue to bind only to localhost and require an
explicit SSH tunnel. Their loopback access is not a boundary between local
processes on this trusted machine.

For a pre-0.2 configuration, add the explicit firewall policy before deploying
the new controller. Missing SSH access is rejected rather than silently opened.
