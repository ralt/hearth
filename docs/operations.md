# Operating Hearth

The target is a dedicated Debian VM with trusted administrators. Changing its
configuration has root-equivalent authority. Applications run as separate users,
but this is not a tenant-isolation product.

## Set up Maple

Use a [source build](development.md) on a dedicated Debian VM with root
SSH key access. From the Hearth checkout on the VM, run the following.

```sh
sudo ./build/hearth bootstrap --name Maple
```

Maple starts with an 8 GiB data volume backed by a sparse file. Adjust its
size and backup schedule in Git whenever needed. To place the volume on a
dedicated empty disk, pass `--volume-config storage.lisp` when creating Maple.
See [storage and backups](backup-recovery.md) for both layouts.

When working over SSH, the initial firewall load can interrupt your session.
To let bootstrap finish independently, run it as a transient unit instead.
Reconnect and check the journal if the connection drops.

```sh
sudo systemd-run --no-block --unit=hearth-bootstrap "$PWD/build/hearth" bootstrap --name Maple
sudo journalctl -fu hearth-bootstrap
```

Bootstrap sets the hostname to `maple`, records the display name, installs
Debian tools needed for future builds, creates the local bare repository, and
enables the persistent `hearth.service`. Repeating it preserves application
services and existing root SSH access. The name appears in the operations view.

The generated `hearth.lisp` lists the SSH listener and the domains used for
Debian downloads and time synchronization. Hearth enables key-only SSH and
Fail2ban. See [network and SSH protection](security.md) before changing openings.

The repository is `/srv/hearth/repository.git`, linked from the controller state directory and owned by a dedicated `git`
account. Bootstrap authorizes Git using the public keys in
`/root/.ssh/authorized_keys` by default:

```sh
git clone git@YOUR-SERVER:maple.git
cd maple
```

Private keys stay with their owners. The server's SSH host key is a separate
identity. Bootstrap records the name and imported public keys in `hearth.lisp`.

The Git account accepts only Git upload/receive commands for the machine's
slug followed by `.git`. Shells, SFTP, PTYs, and forwarding are disabled. The
root controller performs machine management. Application services retain their
separate users. Push access still grants administrative authority through the
trusted machine configuration.

To import another public-key file, use
`sudo hearth bootstrap --git-authorized-keys /path/to/authorized_keys`.
This records the imported list in a new Git commit. Ordinary repeated bootstrap
uses the list already declared in Git, so removing a key is not undone by an
older copy in `/root/.ssh/authorized_keys`. Key restrictions such as `from=` are
preserved; forced-command keys are rejected rather than granting broader access.

Manage access by editing the machine's `:administrators` list:

```lisp
:administrators '("ssh-ed25519 AAAA... alice-laptop"
                  "ssh-ed25519 AAAA... bob-laptop")
```

Use complete public-key lines from the administrators' `.pub` files. A push
updates access for both root SSH and Git. Add a replacement key, verify access
with it, then remove the old key in another commit. An empty administrator list
is rejected. Hearth writes managed authorization files under `/etc/hearth/`;
the original `/root/.ssh/authorized_keys` file is retained but no longer grants
additional access once the declared list manages root authentication.

Repeating bootstrap reuses the machine name. Use Git pushes for routine changes.

## Deploy the whole machine

Add an application and edit the existing `hearth.lisp` on the repository's main branch, then push.
The root-owned post-receive hook runs as `git` and sends a notification to a
local Unix socket accessible only to root and the Git transport group.
The running controller snapshots the exact commit into a Git worktree, plans
changes, and reconciles the machine. Git acceptance and deployment success are
separate states. Another push during a build is reconciled afterward.

Before accepting a change to `main`, the pre-receive hook evaluates its
`hearth.lisp` as the restricted Git user. Syntax, schema, public-key entries,
working directories, and an SSH-preserving firewall policy are checked. Invalid
changes and deletion of `main` are rejected without advancing the branch.
Feature branches can contain work in progress. This validates trusted
administrator code; it is not a sandbox. Builds and runtime health checks still
happen after acceptance and can report a separate deployment failure.

Reconciliation also runs at startup and maintenance deadlines, with periodic
rechecks of outstanding work. The hook isn't the only opportunity to deploy.
Application services continue independently of controller restarts.

An optional `:name` in the configuration changes the display name. Hearth uses
its slug as the hostname and as the Git path, with `.git` appended. For example,
`Café & Co.` becomes `cafe-co.git`. If the name produces no ASCII letters or
digits, Hearth uses `pet-` followed by a short hash. If a rename changes the
slug, update your local Git remote after the change applies. Omitting `:name`
preserves the bootstrap name. Application commands are argument arrays.
Hearth checks HTTP applications at `/` on their loopback listener. Keep
secrets outside Git and plan database migrations separately.

Builds run as the application user. The running application sees its release as read-only. A failed health check restores the prior unit and attempts
to restart its release. Removing an application stops and disables it, preserving
its data and release directories.

## Give an application a public address

Maple’s [example website](../examples/hearth.lisp) listens on loopback.
To serve it publicly, point your domain’s A/AAAA records at the VM and set
`:hostname` and `:acme-email`. Preserve the administrator list and SSH port
in your machine file. Here are the relevant settings for a public website.

```lisp
(machine
 :acme-email "admin@example.com"
 :firewall (firewall :incoming '((:tcp 22) (:tcp 80) (:tcp 443))
                     :outgoing '(("deb.debian.org" :tcp 80 443)
                                 ("security.debian.org" :tcp 443)
                                 ("debian.pool.ntp.org" :udp 123)))
 :applications
 (list (application "website"
                    :directory "native-app"
                    :packages '("build-essential" "pkg-config" "libssl-dev")
                    :build '(("make"))
                    :run '("./bin/website")
                    :port 8080 :hostname "app.example.com")))
```

The application must listen on `127.0.0.1:8080`. Debian's Nginx receives public
HTTP/HTTPS and proxies to it, including WebSocket upgrades. Unrecognized hostnames
are rejected. Debian's Certbot obtains a certificate using HTTP-01 and renews it
through `certbot.timer`; successful renewals validate and reload Nginx. HTTP
redirects to HTTPS while challenge URLs remain available. Port 80 must stay
reachable for renewal. Creating a route never opens the firewall implicitly.

Automatic TLS is the default when `:hostname` is present. Use `:tls :off` to
explicitly request plain HTTP. For staging or a private ACME authority, set the
machine's `:acme-directory` HTTPS URL. The default is Let's Encrypt production.
Declaring automatic HTTPS agrees to that authority's subscriber terms.

A domain without its certificate serves challenge files and returns 503 for
application requests. Invalid proxy configuration or failed certificate issuance
restores the previous complete Nginx fragment. Certificate failures have a
one-hour retry delay for the same domain/contact/authority to avoid hammering
the CA; changing that request can retry immediately. The operations view reports
the failure separately from Git acceptance.

Hearth manages `/etc/nginx/conf.d/hearth.conf` and disables Debian's stock
default-site symlink. Other Nginx fragments remain in place and must not conflict
with the declared ports or domains. Removing a route stops serving it and
archives its renewal configuration under `/var/lib/hearth/retired-certificates/`.
Certificates and private keys remain on disk. Re-adding a domain restores its
renewal configuration.

## Declare applications and workers

`hearth.lisp` returns one `machine`. Its `:applications` list can contain multiple
applications and workers in the same repository. Each receives its own release
directory and, when it has a `:run` command, a systemd unit. The
[configuration reference](https://margaine.com/hearth/reference.html) lists every field.

![The configuration reference on Hearth's website](images/configuration-reference.png)

### Working directory, user, and commands

```lisp
(application "api"
 :user "api"
 :directory "apps/api"
 :packages '("build-essential" "libssl-dev")
 :build '(("make"))
 :run '("./bin/api" "--listen" "127.0.0.1:8080")
 :port 8080
 :hostname "api.example.com")
```

This example assumes the repository contains `apps/api/Makefile` and the build
creates `apps/api/bin/api`. Both the build and running process use `apps/api`
inside the release as their working directory. `:directory` defaults to `"."`,
the repository root. It must be relative, must already exist in the source,
and cannot escape the release through `..` or a directory symlink.

The application's user defaults to its name, so `:user "api"` is optional here.
Hearth creates a system account if needed, with no interactive login shell.
Build commands and the running application use that account. The Git transport
account is reserved and cannot be used for applications. Hearth extracts the archive as the app user. The root-owned `releases/`
directory grants traversal to the app group and to Nginx for static sites.
The runtime sandbox makes the code read-only without changing ownership
throughout the build tree.

`:build` is a list of argument arrays, executed in order. `:run` is one argument
array. Shell syntax is not interpreted: `"cd"`, `"&&"`, and `"$HOME"` are not
special arguments. Choose `:directory` for the working directory. If a build
genuinely needs a shell, request it explicitly, for example
`:build '(("/bin/sh" "-c" "make clean && make"))`.

An absolute executable such as `/usr/bin/node` runs that Debian-provided program.
A relative executable such as `./bin/api` resolves under the working directory.
`:packages` declares Debian build and runtime requirements; it does not install
language dependencies from a remote registry. Those belong in explicit build
commands. Include the registry domain in `:outgoing`, for example
`("registry.npmjs.org" :tcp 443)`. Allow any separate download hosts too.

`:port` tells Hearth where to check the application over HTTP on localhost.
The application must actually bind there; Hearth does not inject a port into
its environment or rewrite its command. A public hostname requires explicit
firewall openings and, for automatic HTTPS, the machine's ACME email address.
Failed activation health checks attempt to restore the previous release.

### Serve a static site directly with Nginx

```lisp
(application "docs"
 :directory "sites/docs"
 :hostname "docs.example.com"
 :locations '(("/" :root "public")))
```

Put the site's files under `sites/docs/public/`, including `index.html`.
No application process or localhost port is needed: Debian's Nginx serves the
files from the built release. If a site generator is needed, add `:packages`
and `:build` commands just as for another application. Build output can create
the public directory; the application's working directory must exist in Git.

Locations map directly to Nginx prefix `location` blocks. `:root` has Nginx's
meaning: the request URI is appended to that directory, relative to the
application's working directory. A missing file returns 404; it does not silently
fall through to an application. Directory indexes use `index.html`; directory
listings, dotfile serving, and symlink serving are disabled for static locations.
Only explicitly exported trees become readable by the web worker.

### Serve assets with Nginx and proxy the application

```lisp
(application "web"
 :directory "apps/web"
 :packages '("nodejs" "npm")
 :build '(("npm" "ci"))
 :run '("/usr/bin/node" "server.js")
 :port 3000
 :hostname "www.example.com"
 :locations '(("/assets/" :root "public")
              ("/" :proxy t)))
```

The Node server must listen on `127.0.0.1:3000`. `/assets/logo.svg` reads
`apps/web/public/assets/logo.svg`; other requests reach the application with
their URI unchanged. The longest matching prefix wins, as in Nginx. Each
declared location is either `:root` or `:proxy`, and paths begin and end with
`/`. If `:locations` is omitted, the whole hostname proxies to `:port`.
WebSocket upgrades are forwarded. There are no PHP-specific rules or implicit
rewrite/fallback behavior.

### A worker with persistent data

```lisp
(application "worker"
 :directory "jobs/processor"
 :packages '("python3")
 :run '("/usr/bin/python3" "worker.py" "--data-dir" "/srv/hearth/applications/worker"))
```

This is a long-running worker, with no public hostname or HTTP health check.
Its standard output and error go to `hearth-worker.service` in the journal.
Failures restart after three seconds; a successful exit stops the process.
Scheduled jobs and one-shot task definitions are not implemented yet.

Every application automatically owns `/srv/hearth/applications/<name>/`
with mode 0700. Give the app this absolute path through its own settings,
as the worker does with `--data-dir`. It can create files anywhere in the
directory. The working directory stays in a separate read-only release under
`/srv/hearth/deployments/<name>/releases/`. Private temporary storage is
disposable. Removing the application preserves its files. After activation, Hearth keeps
the current and previous releases under `/srv/hearth/deployments/<name>/`,
linked as `current` and `previous`. To undo a code change, use `git revert`
and push to `main`. Hearth builds the new commit. This does not undo data
migrations or package upgrades.

### Connect to a managed service

```lisp
:services (list (valkey "cache")
                (postgresql "db" :users '("api") :databases '("api")))
:applications
(list (application "api" :connects-to '("cache" "db")
                          :environment '(("LOG_LEVEL" "info"))
                          :run '("./start")))
```

Each service uses a private Unix socket. Hearth grants access to the named
applications when starting the service. An app without a connection cannot
open that socket. Changing the list of consumers restarts the provider.

On Debian 13, `(valkey "cache")` provides a persistent key-value store.
Hearth disables the distribution's default instance. The managed instance
writes its append-only log under `/srv/hearth/services/cache/valkey`.
Connected apps get `VALKEY_SOCKET=/run/hearth-cache/valkey.sock`. Test with
`runuser -u api -- valkey-cli -s /run/hearth-cache/valkey.sock PING`.

Hearth provisions a socket-only PostgreSQL cluster in
`/srv/hearth/services/db/data`. It creates declared roles and databases and
grants connected users database access and schema creation. The Unix user must
match the PostgreSQL role. The default database name is the app name.
To select another declared database, use
`:connects-to '(("db" :database "shop" :user "api"))`. Connection settings
populate PGHOST, PGPORT, PGUSER and PGDATABASE. Each app supports one set
of libpq variables. For external systemd dependencies, add
`:requires '("wg-quick@private.service")` and supply the VPN configuration
separately. Database and role deletion and schema migrations remain manual.

Run `sudo hearth verify hearth.lisp` on the VM to check storage, packages,
providers, application health and effective filesystem access. See
[local development](local-development.md) for a recovery rehearsal.

### Logs and useful commands

```sh
systemctl status hearth-api.service
journalctl -u hearth-api.service -f
systemctl show hearth-api.service -p User -p WorkingDirectory -p ExecStart
```

The operations view offers the latest application journal entries and a download
link. A static-only site has no application journal; its export uses the shared
Nginx service journal. HTTP access/error logs are in `/var/log/nginx/`.

## Inspect the machine

The operations HTTP listener is loopback-only. Open a tunnel:

```sh
ssh -N -L 127.0.0.1:7474:127.0.0.1:7474 root@server
```

Visit `http://127.0.0.1:7474`. The operations interface has six read-only views:

- **Overview:** live CPU, memory, network and disk I/O graphs, load, uptime,
  filesystem space, service state, and the busiest processes.
- **Applications:** each application's declared user, source directory, packages,
  build/run commands, persistent data, hostname, HTTPS and Nginx locations,
  alongside its observed systemd state, PID, CPU, memory, and actual directory.
- **Machine:** a readable map of the evaluated `hearth.lisp`: machine settings,
  maintenance, network openings, SSH protection, administrators and ACME contact.
- **Changes:** desired and last applied commits, the current plan, blockers,
  deployment failures, and the latest commits from the VM's own repository.
- **Updates:** cached upgrade candidates and versions, holds, last successful
  check, next eligible check, the latest APT operation/transaction, and pending reboot.
- **Logs:** read the latest journal entries or download them.

Observations are collected every five seconds, independently of browser tabs.
One server-sent event stream pushes updates; there is no browser polling loop.
Hearth keeps up to 720 samples (roughly an hour) in memory. Restarting the
collector starts new history rather than inventing older measurements. Declared
policy is labeled separately from observed state; a failed deployment retains
the previous active commit and application's observed state.

`/api/overview` returns a JSON snapshot for read-only inspection. The older
`/status` and `/plan` S-expression endpoints remain available for tooling;
they are not the interface's navigation. `/health` reports listener
availability, not deployment success. Requests with a non-loopback Host are
rejected. All listeners remain localhost-only.

![Maple’s live operations view, with resource graphs, service state and process observations](images/operations.png)

This screenshot comes from the running disposable VM after its Debian 12 to 13
upgrade. Its measurements are real; the interface does not generate demo data.

For an app named `website`, read `/logs?service=website` or download
`/logs?service=website&download=1`. Exports contain the latest 1,000 journal
entries for that application. They are real journal output, not the
illustrated dashboard on the marketing site.

For full history and live following:

```sh
journalctl -u hearth.service -f
journalctl -u hearth-website.service -f
journalctl -u hearth-website.service --since today --output short-iso > website.log
```

## Select packages from additional Debian repositories

Declare `:repositories` and `:pins` on the machine. Package requests can live
on the machine or an application. Pins select versions without requesting an
installation. For example, take only tmux from Trixie backports.

```lisp
:packages '("tmux")
:repositories
(list (apt-repository :uri "https://deb.debian.org/debian"
                      :suite "trixie-backports"
                      :signed-by "/usr/share/keyrings/debian-archive-keyring.gpg"))
:pins
(list (apt-pin '("tmux") :release "n=trixie-backports" :priority 990)
      (apt-pin '("*") :release "n=trixie-backports" :priority -1))
```

Check `apt-cache policy tmux curl`. The specific record prefers the backport
for tmux. The negative record excludes other backports, even dependencies.
Add any needed exceptions explicitly. An unavailable backport can leave the
stable version as the candidate. Changing a pin does not remove packages.

Sources use deb822 with `:components '("main")` by default. Flat suites end
in a slash and require `:components nil`. For `:signed-by`, give a readable
keyring in `/usr/share/keyrings/` or `/etc/apt/keyrings/`, or supply the
ASCII-armored public key as a multiline string. External keyrings must exist
on every fresh guest before use. Verify the key before trusting a repository.
Allow the repository host through the firewall for APT's download user.

Choose one selector per pin, such as `:release "o=Debian,n=trixie"`,
`:origin "packages.example.org"` or `:version "2.*"`. Order matters. Follow
[APT preferences](https://manpages.debian.org/trixie/apt/apt_preferences.5.en.html)
for matching and priority rules. Use nonzero integer priorities. Avoid
priorities above 1000 unless you understand downgrade behavior.

Hearth manages `/etc/apt/sources.list.d/hearth-extra.sources` and
`/etc/apt/preferences.d/hearth.pref`. It refreshes indexes after changes and
restores the previous files if the refresh fails. Installed package upgrades
still wait for offline maintenance. Remove extra sources and pins in a separate
successful deployment before changing Debian releases. Reintroduce compatible
sources after the transition.

## Maintenance and release upgrades

Normal maintenance defaults to **04:00–05:00 Europe/Paris**. Set the timezone
and hours explicitly for the machine's actual off-hours. The test example's
all-day UTC window is only for disposable regression VMs.

Bootstrap disables APT's periodic jobs, including unattended upgrades, in
`/etc/apt/apt.conf.d/99-hearth-offline`. Hearth takes over scheduling. Avoid
running another package manager while a transaction is staged.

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

Hearth installs new packages immediately only when existing packages need no
upgrade. Upgrades download first. At the maintenance window the controller
arms systemd's offline update target. The offline unit checks the transaction
again and runs APT without downloading anything. A second boot returns to
normal operation. Inspect `journalctl -b -1 -u hearth-offline-upgrade` and
`/var/lib/hearth-offline/result` on failure. Repair package state and clear
the failed result only after inspection. PostgreSQL major upgrades require
manual migration and block automatic release changes.

The executor rebuilds its own binary against the new runtime
using its embedded source and Qlot lockfile, rebuilds applications, and checks
their health. The journal is `/var/lib/hearth/state.sexp`; an OS-released lock
excludes concurrent apply processes. A manually installed controller uses
`/usr/local/bin/hearth`; a packaged installation stays at `/usr/bin/hearth`.

Reboot permission is checked immediately before requesting a reboot. If preparation
finishes late, the update boot waits for another window. Once started, the
offline transaction finishes and boots normally even if the window closes.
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

The interface reads the same global observations you can inspect through Swank:

```lisp
hearth:*metrics-snapshot*       ; latest sample, processes, disks and systemd state
hearth:*metric-counters*        ; raw /proc counters before calculating deltas
hearth:*process-counters*       ; cumulative CPU ticks keyed by PID/start time
hearth:*deployment-journal*    ; latest observed persistent apply journal
hearth:*statistics*            ; controller-lifetime counts and apply-cycle duration
hearth:*package-observation*   ; cached APT simulation, holds and last transaction
hearth:*request-statistics*    ; per-route counts, errors, in-flight work and duration
(hearth:metric-history-snapshot) ; oldest-first copy of the bounded history
(hearth:statistics-snapshot)     ; locked copy of the statistics table

(gethash :observations hearth:*statistics*)
(gethash :reconciliation-errors hearth:*statistics*)
(gethash "sample" hearth:*metrics-snapshot*)
(gethash "/events" hearth:*request-statistics*)
(trace hearth::metric-sample hearth::reconcile-repository)
```

Globals carry docstrings, remain in the image during live redefinition, and
are guarded by the collector/statistics locks. Use the snapshot functions when
you need a consistent copy. Counters describe this controller process and reset
on process restart; Git and the apply journal retain deployment state. See
[observability](observability.md) for units, aggregation, and collector details.

## Package status and the next update

![Package status and maintenance windows in the Updates page](images/updates.png)

The Updates page reads local package indexes every minute in a separate Lisp
observer. It never runs `apt update` or installs a package because you opened
the page. Counts and candidates therefore mean **known to the current cache**,
not a claim that every repository has just been contacted. The cache-observation
time and last recorded index refresh are shown separately.

Last successful check refers to Hearth's completed scheduled package check.
The next eligible check respects both the configured maintenance window and
the minimum 24 hours since that success. A check can be eligible now without
being an exact wall-clock appointment; failures can still block upgrades.
Package operations record start, finish, success/failure and an error in the
apply journal. A failure does not replace the previous successful timestamps.
The latest completed transaction from the current APT history log also covers
administrator-run package changes; its dates use the server's local time.
Repository refreshes fail if any source fails, so a partially refreshed cache
does not acquire a misleading successful-refresh timestamp.

Holds and normal-upgrade kept-back packages are shown separately. A pending reboot means
Hearth's offline transaction or the system's
reboot marker requests one; it is not a prediction based on package names.

The REPL has the process's full authority, including root. Loopback prevents
direct remote connections but doesn't isolate it from other VM processes.
Swank's secret-file mechanism can add local authentication. Live redefinitions
need saving to source and rebuilding to survive a restart.

For a read-only development preview, `hearth serve CONFIG` starts the same
HTTP/Swank workshop without enabling host mutation. To apply manually, use
`hearth apply CONFIG --source CLEAN-GIT-CHECKOUT`; the source must be committed and Hearth storage must already be mounted.
