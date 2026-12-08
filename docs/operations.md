# Operating the prototype

The current target is a dedicated Debian VM with trusted administrators. Every
administrator allowed to change the machine configuration has root-equivalent
authority. This prototype does not provide tenant isolation.

## Preview and apply

Build a binary on a compatible Debian release as described in
[development](development.md). Start with a clean application Git checkout
containing a configuration such as `examples/native-app/hearth.lisp`.

```sh
hearth plan /srv/application/hearth.lisp
sudo hearth apply /srv/application/hearth.lisp --source /srv/application
```

`apply` changes the current host. It installs required packages, builds each
application under its service user, writes systemd units, starts services, and
checks their HTTP root path when a port is declared. Build outputs live under
`/var/lib/hearth/releases/`. Mutable application data belongs in its separately
declared state directory. A failed activation restores the prior unit and
attempts to restart the prior release.

The first executor supports native services with `:run`, optional `:build`,
Debian package requirements, and a loopback HTTP port for health checks. Public
routing (`:hostname`) is rejected before host changes. Secret injection,
database migrations, custom health paths, firewall management, and TLS
provisioning remain unfinished.

The example's all-day UTC maintenance window is for the disposable regression
VM. Normal configurations default to **04:00–05:00 Europe/Paris**. Set the
timezone explicitly for the machine's actual off-hours.

## Reboots and distribution upgrades

Changing `:release` from `"bookworm"` to `"trixie"` requests a distribution
upgrade through the same apply operation. The initial recipe supports official
Debian APT archives, with the `main` and `non-free-firmware` components. Held
packages and unsupported archives block the transition. Original APT source
files are retained under `/var/lib/hearth/apt-before-upgrade/`.

The executor upgrades packages, rebuilds its own binary against the new Debian
runtime and packaged Lisp dependencies, rebuilds applications, and checks
services. Its journal is `/var/lib/hearth/state.sexp`; operations take an
OS-released advisory lock to exclude concurrent apply processes.

Reboot authorization is checked immediately before requesting a reboot. If an
upgrade runs beyond the window, the reboot remains pending. Missing a window
does not authorize a daytime catch-up. Run `apply` again after reboot to verify
the active release and clear the pending reboot state. Until automatic
reconciliation is implemented, an operator must invoke that follow-up.

Package upgrades and data migrations are not rolled back by switching an
application release. Interrupted upgrades can require recovery; the current
journal and retry path are a foundation, not a fully validated recovery system.
Keep a recoverable VM backup before using this prototype beyond disposable
tests.

## SSH and Git

Use the existing OpenSSH daemon. Administrator public keys used for root access
also work for Git over that root connection. Private keys remain with their
owners; the server's SSH host key is a separate identity.

```sh
hearth init-repo /var/lib/hearth/repository.git
git clone root@server:/var/lib/hearth/repository.git
```

This creates ordinary repository storage; deployment hooks and automatic
checkout are not installed yet. A push currently changes Git state only.

For a restricted Git endpoint, `hearth git-shell /var/lib/hearth/repository.git`
accepts only Git upload/receive commands for the logical path `vm.git` through
`SSH_ORIGINAL_COMMAND`. It forwards the actual stdin/stdout descriptors to Git
without a shell or character transcoding. Other paths and appended commands
are rejected. An administrator may still choose ordinary root SSH access.

## Swank and live operation

Swank is part of the executable and **always binds to `127.0.0.1`**. Open an
explicit tunnel:

```sh
ssh -N -L 127.0.0.1:4005:127.0.0.1:4005 root@server
```

Then use `M-x slime-connect` to connect to local port 4005, using a SLIME client
compatible with the server version. From the REPL you can inspect
`hearth:*configuration*`, inspect `hearth:*current-plan*`, trace functions, and
redefine HTTP handlers and controller functions without restarting the image.

The REPL has the process's full authority, including root when started as root.
Loopback binding prevents direct remote access; it does not isolate the REPL
from other processes on the VM. Keep this dedicated-machine trust model in
mind. Swank's existing secret-file mechanism can add local authentication.

Live changes disappear on restart unless saved into source and rebuilt. An
application service has its own systemd unit and continues independently of the
planning HTTP server.

## Logs

Application units send stdout and stderr to the journal:

```sh
journalctl -u hearth-example.service -f
journalctl -u hearth-example.service --since today --output short-iso > example.log
```

Browser log streaming/export, metrics, and bounded process tracing remain on
the dashboard roadmap. The marketing illustration is not that dashboard.
