# Architecture

See [reproducibility](reproducibility.md) for what a rebuild needs and how
to test recovery on a workstation.

Hearth manages one dedicated Debian VM, independently of a central control
plane. Its repository is hosted on that VM. OpenSSH and Git supply transport
and storage; Debian supplies packages and shared libraries; systemd supervises
application services.

The core model is **configuration → observation → plan → apply → observation**.
Notifications should wake this loop, with outstanding work derived from actual
state. The persistent root controller handles notifications through a local
Unix socket shared only with the dedicated Git transport group, and snapshots
exact commits into worktrees. It also reconciles at
startup and maintenance deadlines. The apply CLI exposes the same operation on
demand.

## Model before transport

A machine contains a name, target Debian release, packages, applications, infrastructure services, storage, maintenance
policy, and administrator public keys. An application contains a user, build
commands, runtime command, required packages, working directory, optional HTTP
port/hostname and web locations, and managed connections. Static-only sites
have a built release and Nginx route without an application process or unit.

A plan contains a generation fingerprint, ordered actions, and blockers.
Actions distinguish package installation, release transition, build,
activation, ensuring a service is running, service retirement, and reboot.
The executor reobserves package state after APT changes before computing build
inputs. A pre-upgrade fingerprint never certifies a post-upgrade build.

Configuration is trusted Lisp code that produces inspectable data. Construction
and planning have no host-mutation behavior. Observation files are data:
read-time evaluation is disabled. Plan and HTTP representations are early
interfaces and have not yet been declared stable public contracts.

## Shared foundations

Applications build on the host against Debian's headers and shared libraries.
Their build inputs include the source commit, application process settings,
target release, and the **entire installed package/version inventory**. This
deliberately rebuilds more than the ideal dependency graph. Narrower rebuilds
need tracking of build tools, headers, runtime libraries, and embedded code.

All managed applications are reconsidered after a distribution upgrade. The
controller embeds its own source bundle and rebuilds using the new Debian
runtime and Qlot-locked Lisp dependencies. APT maintains native shared libraries;
Lisp dependency changes arrive through reviewed lockfile updates and a rebuild.

Debian's base `sha256sum` supplies fingerprints. Native package names are
normalized so `libssl-dev:amd64` satisfies an unqualified requirement on an
amd64 host while foreign-architecture packages remain distinct.

## Application lifetime and data

Each application process has a separate account, release directory, and systemd unit.
That account extracts and builds the release. The runtime sees it read-only.
The application remains an ordinary native process. There are no containers or
private system-library stores.

Each application owns its entire directory in `/srv/hearth/applications`.
Releases and activation links live separately in `/srv/hearth/deployments`.
An LVM snapshot includes both trees, the bare repository and managed service
data. See [backup and recovery](backup-recovery.md).

Removing an application stops and disables it. It does not delete release artifacts
or persistent state. Application activation can restore the prior systemd unit
on a failed health check. That is not whole-OS rollback: package upgrades and
database migrations have their own consequences.

## Upgrades belong to reconciliation

A Debian release change is desired state, not a separate operator product.
Each supported release pair needs a recipe for archive changes, package
transitions, controller/application rebuilding, and any supported service/data
migrations. The first recipe covers Bookworm → Trixie with official archives.
Unknown transitions fail explicitly rather than pretending a generic APT call
can handle every future release.

Hearth stages APT downloads for a dedicated systemd offline update unit.
The controller checks for completion after boot before reconciling services.
Maintenance policy uses local wall time backed by Debian tzdata. Reboot
eligibility is checked at execution time. A window that has closed cannot grant
permission to a late reboot. Journaling and observed state support retries;
broader interruption and failure-injection coverage is still required.

## Observations belong to the live image

One Lisp collector reads native kernel and systemd counters independently of
open browser tabs. A bounded in-memory ring retains roughly an hour of history.
Global observations, raw counters, request statistics and the apply journal
remain inspectable through Swank. Read-only JSON and server-sent events expose
the same state to local browser assets saved inside the executable. No remote
telemetry service or extra metrics daemon is required.

The interface maps the evaluated machine declaration into readable fields and
keeps desired configuration distinct from observed runtime state. An accepted
commit, an active release, a current process and a successful HTTP request are
different facts. See [observability](observability.md) for measurement semantics.

## Inspirations

Guix's service composition suggests declarations that contribute packages,
users, units, routes, and checks together. NixOS generations suggest keeping a
useful history of applied configurations and build inputs. Hearth adopts those
ideas while retaining Debian's mutable, shared package foundation. It does not
claim Nix/Guix's isolated dependency closures or system rollback guarantees.

Swank makes the controller itself an interactive workshop. OpenSSH supplies the
explicit tunnel; public network access to the REPL is never configurable.

## Distribution and next steps

linux-packaging builds the native Debian package, with shared-library
dependencies and a small adapter for the existing saved image. Repogen creates
the signed static APT tree published alongside the marketing site on GitHub
Pages. Private signing material stays outside tracked/public files.

Nginx/Certbot handle public routing and certificate renewal as native Debian
packages. Git declares incoming listeners and outbound destinations.
Dnsmasq populates nftables sets for the declared domains. SSH uses keys
and Fail2ban. The controller checks persistent configuration and observed
runtime state, then repairs drift. See [security](security.md) for boundaries.

Application secrets, service/data migrations, and bounded tracing remain unfinished.
