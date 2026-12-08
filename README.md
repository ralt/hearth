<p align="center"><img src="website/assets/hearth.svg" width="64" alt="Hearth"></p>
<h1 align="center">Hearth</h1>
<p align="center"><strong>Pet, not cattle.</strong></p>
<p align="center">A self-hosted PaaS with Debian at heart.</p>
<p align="center"><a href="https://margaine.com/hearth/">Website</a> · <a href="https://margaine.com/hearth/install.html">Install</a> · <a href="docs/operations.md">Operations</a> · <a href="docs/architecture.md">Architecture</a></p>

[![Check](https://github.com/ralt/hearth/actions/workflows/check.yml/badge.svg)](https://github.com/ralt/hearth/actions/workflows/check.yml)
[![License: GPLv3](https://img.shields.io/badge/license-GPLv3-blue.svg)](LICENSE)

Hearth turns your own Debian VM into a place you can deploy to with Git. One
repository describes the whole machine: applications, services, packages, and
maintenance hours. You keep the server and root access.

**No containers. By choice.** Applications run directly on Debian and use its
shared libraries. Hearth carries changes to that foundation through to your
applications, rebuilding and restarting what needs it.

> **Development preview.** Start on a dedicated, disposable VM. Application
> secrets and managed database migrations are still being built.
> Everyone allowed to change the machine's repository is trusted
> to administer it.

[![Hearth's website: Make yourself at home.](.github/assets/website.png)](https://margaine.com/hearth/)

## Why Hearth?

- **Your whole VM, in Git.** Keep application code and the machine it needs in the same picture.
- **Push to deploy.** Build native applications, activate systemd services, and check their health.
- **An address of its own.** Route domains to native services, obtain HTTPS certificates, and renew them with Debian's tools.
- **Closed until you open it.** Default-deny incoming and outgoing traffic, explicit Git-managed port rules, key-only SSH, and Fail2ban login protection.
- **Shared foundations.** Use Debian's libraries and package updates, with the rebuilds and restarts that make fixes take effect.
- **Care that continues.** A supported Debian release change follows the same reconciliation path as the rest of the machine's configuration.
- **Quiet hours.** Disruptive maintenance and reboots default to 04:00–05:00 in the configured timezone. A missed window waits for the next one.
- **A place you can inspect.** View the current plan, machine state, and downloadable application logs through an SSH-tunneled operations page.

## Install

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
keys through OpenSSH.

See the [installation page](https://margaine.com/hearth/install.html) for
requirements, direct package downloads, source builds, and first deployment.

## Deploy

From your computer:

```sh
git clone root@YOUR-SERVER:/var/lib/hearth/repository.git maple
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

## Develop

Hearth and its development tools use Common Lisp on SBCL. Qlot manages the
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

- [Development guide](docs/development.md)
- [Architecture and decisions](docs/architecture.md)
- [VM and upgrade testing](docs/testing.md)
- [Debian packages and repository publication](docs/packaging.md)

## Next

Secret injection, supported database migrations, richer resource/process views,
bounded tracing, and more failure
and recovery testing. The marketing site describes the intended experience;
its illustrated dashboard is labeled as a product concept.

## License

[GNU GPL version 3](LICENSE), SPDX identifier `GPL-3.0-only`. Deployed
applications remain separate programs with their own licenses. Dependencies
retain their respective licenses.
