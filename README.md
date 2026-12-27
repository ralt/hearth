<p align="center"><img src="website/assets/hearth.svg" width="64" alt="Hearth"></p>
<h1 align="center">Hearth</h1>
<p align="center"><strong>Pet, not cattle.</strong></p>
<p align="center">A self-hosted PaaS with Debian at heart.</p>
<p align="center"><a href="https://margaine.com/hearth/">Website</a> · <a href="https://margaine.com/hearth/install.html">Install</a> · <a href="docs/operations.md">Operations</a> · <a href="docs/architecture.md">Architecture</a></p>

[![Check](https://github.com/ralt/hearth/actions/workflows/check.yml/badge.svg)](https://github.com/ralt/hearth/actions/workflows/check.yml)
[![License: GPLv3](https://img.shields.io/badge/license-GPLv3-blue.svg)](LICENSE)

Hearth runs your applications on a Debian VM you administer. The VM hosts
its own Git repository. Push to `main` to change the code, the services beside
it and the packages they use.

**Why a distribution?** Debian maintainers coordinate the versions of tools,
libraries and programs that ship together. Hearth builds your code against
the same system libraries. A fix to OpenSSL can reach your website and the
other programs that load it through a single Debian package update.
[See how it works](https://margaine.com/hearth/idea.html#debian).

## Try Maple locally

Maple is a small example machine. Its website reports the glibc and OpenSSL
versions it was built with and the versions it uses at runtime. On a Debian
13 amd64 workstation, run these commands from the Hearth checkout.

```sh
sudo apt install sbcl curl git make libssl-dev python3 python3-boto3 \
  qemu-system-x86 qemu-utils cloud-image-utils genisoimage openssh-client
make deps
make build
./build/hearth local up --source examples
./build/hearth local ssh
```

Inside the VM, check the website and its permissions.

```sh
curl -fsS http://127.0.0.1:8080/
hearth verify /root/source/hearth.lisp
ls -ld /srv/hearth/applications/website
exit
```

Run `./build/hearth local down` to stop the guest and keep its disks.
See [local development](docs/local-development.md) to try your own
working tree or run a copy of a deployed machine.

## Deploy to a server

Follow the [installation guide](https://margaine.com/hearth/install.html)
on a dedicated Debian VM. Bootstrap configures SSH, the firewall, storage
and the Git repository. Everyone with push access is a trusted administrator.

```sh
sudo ./build/hearth bootstrap --name Maple
```

On your computer, use the clone URL printed by bootstrap. Keep the keys
and SSH rules it wrote in `hearth.lisp`. Add your code and an application
declaration like the one in [Maple’s configuration](examples/hearth.lisp).

```sh
git clone git@YOUR-SERVER:maple.git
cd maple
# Add your code and edit hearth.lisp.
git add .
git commit -m "Run the website on Maple"
git push origin main
ssh -N -L 127.0.0.1:7474:127.0.0.1:7474 root@YOUR-SERVER
```

The push records the desired revision. Open `http://127.0.0.1:7474` through
the tunnel to follow the build, check application health and read the logs.

[![Maple's operations interface with live resource graphs](docs/images/operations.png)](docs/operations.md)

## Run the machine

- **Applications** run as dedicated Unix users. The website can write anywhere
  under `/srv/hearth/applications/website/`. Its release stays read-only.
- **Services** such as Valkey and PostgreSQL use private sockets. Grant access
  with [`:connects-to`](docs/operations.md#connect-to-a-managed-service).
- **Network access** names the destinations applications can reach. For
  example, `("api.example.org" :tcp 443)` permits HTTPS to that domain.
  See [network and SSH protection](docs/security.md).
- **Storage** starts with an 8 GiB data volume. [Grow it and schedule backups](docs/backup-recovery.md)
  in Git. Snapshots include the repository, releases, application files and service data.
- **Maintenance** installs Debian upgrades in an offline boot. Choose the
  [maintenance window](docs/operations.md#maintenance-and-release-upgrades)
  and declare [additional repositories and pins](docs/operations.md#select-packages-from-additional-debian-repositories).

## Develop

Hearth runs on SBCL and embeds Python helpers for host and VM operations. Qlot manages the
project-local dependencies. Both `qlfile` and `qlfile.lock` are committed.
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
`hearth:*metrics-history*`, and `hearth:*statistics*`. See the
[observability guide](docs/observability.md) for counters, units, and Swank examples.

- [Development guide](docs/development.md)
- [Architecture and decisions](docs/architecture.md)
- [VM and upgrade testing](docs/testing.md)
- [Debian packages and repository publication](docs/packaging.md)

## License

[GNU GPL version 3](LICENSE), SPDX identifier `GPL-3.0-only`. Deployed
applications remain separate programs with their own licenses. Dependencies
retain their respective licenses.
