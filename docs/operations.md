# Operating Hearth

The target is a dedicated Debian VM with trusted administrators. Changing its
configuration has root-equivalent authority. Applications run as separate users,
but this is not a tenant-isolation product.

## Name your pet

Install the Debian package using the [installation page](https://margaine.com/hearth/install.html), then:

```sh
sudo hearth bootstrap --name Maple
```

Bootstrap sets the hostname to `maple`, records the display name, installs
Debian tools needed for future builds, creates the local bare repository, and
enables the persistent `hearth.service`. Repeating it preserves application
services and existing root SSH access. The name appears in the operations view.

The repository is `/var/lib/hearth/repository.git`. It uses ordinary root
OpenSSH access, so the administrator's existing public keys also authorize Git:

```sh
git clone root@server:/var/lib/hearth/repository.git maple
```

Private keys stay with their owners. The server's SSH host key is a separate
identity. Automated root-key rotation from the configuration isn't implemented.

## Deploy the whole machine

Put an application and `hearth.lisp` on the repository's main branch and push.
The post-receive hook sends a notification to a root-only local Unix socket.
The running controller snapshots the exact commit into a Git worktree, plans
changes, and reconciles the machine. Git acceptance and deployment success are
separate states. Another push during a build is reconciled afterward.

Reconciliation also runs at startup and maintenance deadlines, with periodic
rechecks of outstanding work. The hook isn't the only opportunity to deploy.
Application services continue independently of controller restarts.

An optional `:name` in the configuration changes the machine name and hostname;
omitting it preserves the bootstrap name. Service commands are argument arrays.
The prototype supports native build/run commands, package requirements, service
accounts, persistent directories, and a loopback HTTP root for health checks.
Public routing (`:hostname`) is rejected before host changes. Secret injection,
database migration recipes, custom health paths, firewall management, and TLS
provisioning remain unfinished.

Builds run as the service user. Finished release directories become root-owned
before activation. A failed health check restores the prior unit and attempts
to restart its release. Removing a service stops and disables it, preserving
its data and release directories.

## Inspect the machine

The operations HTTP listener is loopback-only. Open a tunnel:

```sh
ssh -N -L 127.0.0.1:7474:127.0.0.1:7474 root@server
```

Visit `http://127.0.0.1:7474`. The first view shows the machine's name, latest
operation, change count, load, and links to application logs. It refreshes when
you request it; there is no browser polling loop. `/status` and `/plan` expose
inspectable S-expression data; `/health` reports listener availability, not
application/deployment success.

![Maple’s operations page after a Git deployment, showing zero planned changes and application log downloads](images/operations.png)

This screenshot comes from the running test VM after its Debian 12 to 13 upgrade
and an SSH Git deployment. The operations interface is still an early prototype.

Read `/logs?service=example`, or download
`/logs?service=example&download=1`. Exports contain the latest 1,000 journal
entries for that declared service. They are real journal output, not the
illustrated dashboard on the marketing site.

For full history and live following:

```sh
journalctl -u hearth.service -f
journalctl -u hearth-example.service -f
journalctl -u hearth-example.service --since today --output short-iso > example.log
```

## Maintenance and release upgrades

Normal maintenance defaults to **04:00–05:00 Europe/Paris**. Set the timezone
and hours explicitly for the machine's actual off-hours. The test example's
all-day UTC window is only for disposable regression VMs.

Hearth checks Debian package updates during the window, at most once per 24
hours. After changes it reobserves versions, rebuilds applications when their
inputs changed, and rebuilds/restarts the controller when needed. Qlot-pinned
Lisp dependencies change through reviewed lockfile updates and a rebuild; APT
updates the system's native libraries.

Changing `:release` from `"bookworm"` to `"trixie"` requests a distribution
upgrade through the same reconciliation path. The recipe currently supports
official Debian archives and the `main`/`non-free-firmware` components. Held
packages or unsupported archives block the transition. Original source files
are retained under `/var/lib/hearth/apt-before-upgrade/`.

The executor upgrades packages, rebuilds its own binary against the new runtime
using its embedded source and Qlot lockfile, rebuilds applications, and checks
their health. The journal is `/var/lib/hearth/state.sexp`; an OS-released lock
excludes concurrent apply processes. An older manually installed controller uses
`/usr/local/bin/hearth`; a packaged installation stays at `/usr/bin/hearth`.

Reboot permission is checked immediately before requesting a reboot. If an
upgrade runs beyond the window, reboot stays pending until another window.
After reboot the controller resumes reconciliation and verifies the new boot.
Package changes and database migrations aren't reversed by application rollback.
Use recoverable backups before taking this preview beyond disposable machines.

## Live workshop

Swank is included in the executable and **always binds to `127.0.0.1`**. Open an
explicit SSH tunnel:

```sh
ssh -N -L 127.0.0.1:4005:127.0.0.1:4005 root@server
```

Connect with `M-x slime-connect` on local port 4005, using a compatible SLIME
client. Inspect `hearth:*configuration*` and `hearth:*current-plan*`, trace a
reconciliation function, or redefine an HTTP handler while the image runs.
The same image executes Git-triggered reconciliation, so live changes can be
observed in the actual controller.

The REPL has the process's full authority, including root. Loopback prevents
direct remote connections but doesn't isolate it from other VM processes.
Swank's secret-file mechanism can add local authentication. Live redefinitions
need saving to source and rebuilding to survive a restart.

For a read-only development preview, `hearth serve CONFIG` starts the same
HTTP/Swank workshop without enabling host mutation. To apply manually, use
`hearth apply CONFIG --source CLEAN-GIT-CHECKOUT`; the source must be committed.
