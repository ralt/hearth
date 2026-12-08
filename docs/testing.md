# Testing

All maintained test and VM tooling is Common Lisp. FiveAM supplies assertions,
suites, and integration results. External programs do their existing jobs:
QEMU boots the VM, OpenSSH connects to it, and Debian manages native packages.

## Local suites

```sh
make check
make smoke
```

Core checks cover convergence, source/package changes, native package
architecture names, real dpkg observations, service retirement, unit rendering,
atomic writes to extensionless filenames, Git command rejection, and maintenance
windows through both DST transitions. The site checker validates page links,
anchors, assets, and the agreed branding.

The executable suite uses temporary repositories and a separate process. It
pushes and clones through the Git dispatcher, verifies HTTP and loopback
bindings, then connects through the actual Swank protocol and redefines a
running HTTP handler. Test repositories and processes are removed afterward.

## Disposable Debian VM

Host requirements: `qemu-system-x86_64`, `qemu-img`, `cloud-localds`, OpenSSH,
and SBCL. The project already manages its Lisp dependencies through Qlot.
Allow roughly 2 GiB of VM memory and several GiB of disk. Software-emulated
builds and a distribution upgrade can take substantial time.

```sh
make vm-up
make vm-ssh ARGS='cat /etc/os-release'
make vm-test ARGS=--background
```

The image is downloaded from Debian over HTTPS and checked against its official
SHA-512 list, also fetched over HTTPS. This does not independently verify the
list's GPG signature. QEMU uses a private copy-on-write disk and loopback-only
SSH forwarding on port 22224. Host services, packages, and networking aren't
changed by the VM tests.

The upgrade test builds Hearth on Debian 12, deploys a dynamically linked
application, changes its desired release to Debian 13 through Git, and invokes
the same apply operation. It verifies the rebuilt controller, the application's
compile-time headers and runtime library versions, a different boot ID, and
native shared-library linkage. A successful SSH disconnect never proves an
upgrade succeeded. `make vm-test ARGS='--resume --background'` resumes final
verification from the recorded pre-upgrade boot ID.

Once the upgrade test has completed:

```sh
make vm-managed ARGS=--background
```

This builds the current Qlot-locked controller on the upgraded VM, bootstraps
Maple twice, verifies the hostname and an uninterrupted application, pushes a
new commit over root SSH, checks asynchronous deployment and log export, then
restarts the controller and verifies zero-change convergence without restarting
the application.

Tools live under `tools/`; use them interactively with
`(ql:quickload "hearth/tools")` in the project's Lisp environment.

## Evidence and cleanup

Disks, dedicated test keys, known_hosts, serial output, before/after state, and
logs stay in ignored `build/vm/`. Upgrade progress is `driver.log`; managed
bootstrap/deployment results are `managed-driver.log`. Guest build logs are
under `/opt/hearth/build/`.

```sh
make vm-ssh ARGS='systemctl poweroff'
make vm-down
```

`vm-down` verifies the owned QEMU command before terminating it, retaining its
disk and evidence. To start another independent upgrade run, stop the VM and
move `build/vm/test.qcow2` aside before `vm-up`. Preserve evidence you want to
inspect. No VM disk, private test key, Qlot installation, or signing key belongs
in a source archive or published repository.

Passing these suites covers particular release/workload combinations. Power
loss during dpkg operations, third-party archives, database migrations, and
further failure injection still need coverage.
