# Network and SSH protection

Hearth manages a dedicated VM for trusted administrators. Its firewall denies
new incoming connections, non-root outgoing connections, and forwarding by default,
for IPv4 and IPv6. Suppose Maple’s website needs an HTTPS API at
`api.example.org`. Add the domain to the machine’s outgoing destinations.

```lisp
(machine
 :firewall
 (firewall :incoming '((:tcp 22) (:tcp 80) (:tcp 443))
           :outgoing '(("api.example.org" :tcp 443)
                       ("deb.debian.org" :tcp 80 443)
                       ("security.debian.org" :tcp 443)
                       ("debian.pool.ntp.org" :udp 123)))
 :ssh-protection (ssh-protection :max-retries 5 :find-time 600 :ban-time 3600)
 ;; Applications and other machine settings go here.
 )
```

Hearth permits outbound traffic from all sockets owned by UID 0. This lets
the backup service reach an S3 endpoint on any port without giving that
access to applications. Incoming and forwarded traffic have no root exemption.

Start each outgoing rule with a domain or IP address, followed by the
protocol and one or more ports. For example, `("deb.debian.org" :tcp 80 443)`
covers both HTTP and HTTPS for the Debian mirror. Incoming rules specify
a listener’s protocol and port. Outgoing rules
apply to all non-root users, including builds, apps and APT's `_apt` helper.
Include the hosts used for repository downloads and redirects.

Hearth redirects ordinary non-root DNS queries on port 53 to a private
dnsmasq listener on loopback port 5354. Its `nftset` rules populate separate
IPv4 and IPv6 sets for each configured domain and its subdomains. Entries
expire after an hour. Only the dnsmasq account and root can query upstream
DNS directly. Clients using an independent DNS cache may need to resolve
again after a policy change. Use `sudo nft list table inet hearth` to see
the addresses and `sudo journalctl -u hearth-dns` for resolver problems.

Filtering happens at the IP address and port. Two sites sharing an address
and port can both be reachable. This does not inspect TLS names or HTTP
requests. DNS lookups themselves are allowed.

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

Bootstrap imports public keys from `/root/.ssh/authorized_keys` by default, or
an explicit `--git-authorized-keys FILE`, and records them in `hearth.lisp`.
The machine's `:administrators` list then manages both root SSH and Git access.
The original root file remains on disk but no longer grants additional access.
To rotate a key, add its replacement in Git, verify access, then remove the old
one in a second push. Invalid keys and an explicitly empty list are rejected.
Ordinary repeated bootstrap uses the declared list rather than reimporting
revoked keys from the original file.

Git transport uses a dedicated `git` user and a URL such as
`git@server:maple.git` for a machine named Maple. The bare
repository lives at `/srv/hearth/repository.git`. Root-owned receive hooks
live outside the Git-writable tree. OpenSSH's forced command allows only Git
upload/receive for that repository. Shells, PTYs, SFTP, and forwarding are
disabled for `git`. Root SSH retains tunnels for operations and Swank. Push
access remains root-equivalent through trusted configuration; this account
separation is not a sandbox for untrusted administrators.

Before accepting `main`, the receive hook checks configuration syntax/schema,
public keys, working directories, and explicit SSH firewall access. Rejected
pushes do not change the branch. Feature branches can contain work in progress.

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

## Application and backup boundaries

Applications have distinct system accounts. Existing accounts must be managed
by Hearth for that application. The systemd unit grants persistent writes to
the entire `/srv/hearth/applications/<name>/` directory and provides private
temporary storage. The runtime sees releases as read-only. Managed services listen on Unix sockets in private runtime directories.
Hearth grants directory traversal only to connected application users.
PostgreSQL also checks the peer identity. These controls are separate from
the IP firewall.
The build runs as the application account with a writable build directory.

Configuration and environment values are visible to administrators. Keep
credentials out of Git and use a root-only backup environment file or instance
role. Treat raw snapshots and local VM disks like production data. See
[backup and recovery](backup-recovery.md) before granting storage access.
