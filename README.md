<p align="center"><img src="website/assets/hearth.svg" width="64" alt="Hearth"></p>
<h1 align="center">Hearth</h1>
<p align="center"><strong>Pet, not cattle.</strong></p>
<p align="center">A self-hosted PaaS with Debian at heart.</p>
<p align="center"><a href="https://margaine.com/hearth/">Website</a> · <a href="https://margaine.com/hearth/install.html">Install</a> · <a href="docs/operations.md">Operations</a> · <a href="docs/architecture.md">Architecture</a></p>

[![Check](https://github.com/ralt/hearth/actions/workflows/check.yml/badge.svg)](https://github.com/ralt/hearth/actions/workflows/check.yml)
[![License: GPLv3](https://img.shields.io/badge/license-GPLv3-blue.svg)](LICENSE)

Hearth turns your own Debian VM into a place you can deploy to with Git. One
repository, hosted on the VM, describes the whole machine: applications,
services, packages, and maintenance hours. You keep the server and root access.

**No containers. By choice.** Applications run directly on Debian and use its
shared libraries. Hearth carries changes to that foundation through to your
applications, rebuilding and restarting what needs it.

> **Development preview.** Start on a dedicated, disposable VM. Application
> secrets and managed database migrations are still being built.
> Everyone allowed to change the machine's repository is trusted
> to administer it.

[![Hearth's website: Make yourself at home.](.github/assets/website.png)](https://margaine.com/hearth/)

## Why Hearth?

- **Your whole server, in Git.** Give your applications and the place they run one clear, shared history.
- **Push to deploy.** Ship a change with a push. Hearth takes care of getting it running.
- **An address of its own.** Give each application a domain, with HTTPS looked after for you.
- **Security is the baseline.** Hearth takes care of the everyday protection your server needs.
- **Debian at heart.** No containers. Your applications share Debian's libraries and the care of a whole community.
- **Care that continues.** Keep your applications at home as their foundations improve, from everyday updates to a new Debian release.
- **Quiet hours mean quiet.** Choose when disruptive upkeep belongs. Missed the window? Wait for the next one.
- **A place you can inspect.** See what changed, how your applications are doing, and the logs that tell the story.

## Source preview

The current source introduces a breaking configuration and storage change.
Use a fresh dedicated VM. Published 0.4.2 packages predate these features.
[Build from source](docs/development.md), then run
`sudo ./build/hearth bootstrap --name Maple` on the VM. Choose a different
[storage layout](docs/backup-recovery.md) before first bootstrap if needed.

Declare repository code in `:applications` and infrastructure in `:services`.
Every app gets a dedicated account and a writable directory at
`/srv/hearth/applications/<name>/`, exposed as `HEARTH_DATA`.
The Git repository, built releases, app files and PostgreSQL data share the
same LVM snapshot. See [local development](docs/local-development.md) and
[backup and recovery](docs/backup-recovery.md).

## Install the published preview

The first package targets **Debian 13 (Trixie), amd64**. Add the signed repository
on the dedicated VM:

```sh
sudo install -d -m 0755 /etc/apt/keyrings
curl -fsSL https://margaine.com/hearth/apt/hearth.asc | sudo tee /etc/apt/keyrings/hearth.asc > /dev/null
echo 'deb [arch=amd64 signed-by=/etc/apt/keyrings/hearth.asc] https://margaine.com/hearth/apt trixie main' | sudo tee /etc/apt/sources.list.d/hearth.list
sudo apt update
sudo apt install hearth
```

First, give your pet a name:

```sh
sudo hearth bootstrap --name Maple
```

Hearth sets the hostname, installs its management service, and hosts the
machine's bare Git repository. Its first commit declares explicit SSH and
outgoing maintenance rules. SSH requires keys; Git uses the same administrator
keys through OpenSSH, using a restricted `git` account for repository access.

See the [installation page](https://margaine.com/hearth/install.html) for
requirements, direct package downloads, source builds, and first deployment.

## Deploy

Bootstrap prints the Git URL. Hearth uses the machine name's slug for the
hostname and repository path, so `Café & Co.` becomes `cafe-co.git`.
Run this from your computer to clone Maple.

```sh
git clone git@YOUR-SERVER:maple.git
cd maple
# Add your application; edit the existing hearth.lisp configuration.
git add .
git commit -m "A first home for the application"
git push origin main
```

The push records desired state. The running controller snapshots its exact
commit and applies it asynchronously. Deployment success is recorded separately
from Git acceptance; startup and maintenance deadlines also trigger
reconciliation, so a missed notification doesn't lose the work.

The [configuration example](examples/hearth.lisp) describes a native service.
The [configuration reference](https://margaine.com/hearth/reference.html) covers
every field, with examples for applications, workers, and static websites.
Declare website ports in its firewall policy as well as the service's hostname.
The [security guide](docs/security.md) explains incoming/outgoing rules and SSH protection.
The [upgrade probe](examples/native-app/) is a small application that reports
the headers it was compiled against and the shared libraries its process uses.

Open the operations view through a tunnel:

```sh
ssh -N -L 127.0.0.1:7474:127.0.0.1:7474 root@YOUR-SERVER
```

Visit `http://127.0.0.1:7474`. The [operations guide](docs/operations.md) covers
logs, maintenance, release upgrades, and live inspection.

The dashboard shows live resource graphs, process and service observations,
deployment progress, and a read-only map of `hearth.lisp`. Its data stays on
the VM, with no hosted monitoring account or browser polling loop.
Updates shows cached package candidates, the last successful check, the next
eligible maintenance check, package-operation status, and pending reboots.

[![Maple's operations interface with live resource graphs](docs/images/operations.png)](docs/operations.md)

## Updates

The source preview stages Debian upgrades for a dedicated offline boot during
maintenance. See [operations](docs/operations.md#maintenance-and-release-upgrades).
There is no automatic conversion from a pre-volume installation.

## Develop

Hearth runs on SBCL and embeds Python helpers for host and VM operations. Qlot manages the
project-local dependencies; both `qlfile` and `qlfile.lock` are committed.
FiveAM covers the core and integration suites, including the live Swank client
and disposable Debian VM tests.

```sh
sudo apt-get install sbcl curl git make libssl-dev
make deps
make check
make smoke
make preview
```

The executable is `build/hearth`. Swank is included and binds exclusively to
loopback for access through an explicit SSH tunnel. The controller's build and
reconciliation functions remain inspectable and editable in the running image.
The dashboard reads inspectable globals such as `hearth:*metrics-snapshot*`,
`hearth:*metrics-history*`, and `hearth:*statistics*`; see the
[observability guide](docs/observability.md) for counters, units, and Swank examples.

- [Development guide](docs/development.md)
- [Architecture and decisions](docs/architecture.md)
- [VM and upgrade testing](docs/testing.md)
- [Debian packages and repository publication](docs/packaging.md)

## Next

Secret injection, supported database migrations, bounded tracing, and more failure
and recovery testing. The marketing site describes the intended experience;
its illustrated dashboard is labeled as a product concept.

## License

[GNU GPL version 3](LICENSE), SPDX identifier `GPL-3.0-only`. Deployed
applications remain separate programs with their own licenses. Dependencies
retain their respective licenses.
