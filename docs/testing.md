# Testing

The core suite runs in Common Lisp. Python unittest covers the embedded host helpers. FiveAM supplies assertions,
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
Allow roughly 2 GiB of VM memory and several GiB of disk. The helper uses KVM
when `/dev/kvm` is accessible and otherwise uses software emulation. Emulated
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
application through the hosted Git repository, then changes its desired
release to Debian 13 with a second push. The controller stages the upgrade
for an offline boot. It verifies the rebuilt controller, the application's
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
new commit over the dedicated Git SSH account, checks asynchronous deployment and log export, then
restarts the controller and verifies zero-change convergence without restarting
the application.

Tools live under `tools/`; use them interactively with
`(ql:quickload "hearth/tools")` in the project's Lisp environment.

## Routing and security

On the disposable VM after `vm-managed`, run `make vm-apps`.
The historical `vm-git`, `vm-apt-upgrade` and `vm-dashboard-upgrade` fixtures
exercise the pre-volume layout. They do not support this breaking change.
Avoid running them on a machine that contains data you need to keep.

The application suite pushes invalid candidates and verifies `main` stays unchanged,
while feature branches can contain unfinished configuration. It deploys a real
static-only Nginx site, a mixed asset/proxy app in a subdirectory, and a worker.
It checks runtime users/directories, 404s, dotfile/symlink blocking, static
release refresh, and adding/removing administrators through Git for both SSH
roles. It restores the original declaration afterward. Ignored rotation keys
remain under `build/vm/` for recovery if a test is interrupted.

After the managed VM suite, run these sequentially:

```sh
make vm-routing ARGS=--background
# Wait for routing-driver.log to finish before the next suite.
make vm-security ARGS=--background
```

The routing suite runs checksum-pinned Pebble 2.10.3 as a native test-only ACME
server in the VM. Actual HTTP-01 validation stays enabled; neither Certbot nor
the HTTPS client disables certificate verification. Test trust is limited to
the fixture clients through `REQUESTS_CA_BUNDLE` and `curl --cacert`, not the
machine's system trust store. The suite checks redirects, certificate issuance
and renewal, Nginx's served certificate after renewal, rollback after failed
issuance, drift repair, and route retirement. Its test CA and SSH drop-in are
removed from active use afterward; the original machine configuration is
restored through Git.

The security suite creates a separate network namespace with live TCP listeners
on both sides of a veth link. It checks IPv4 and IPv6 inbound and non-root outbound denial,
root outbound access,
explicit Git openings, closing the same ports again, and key-only SSH. Real
failed SSH logins from the namespace trigger a Fail2ban ban. A firewall drift
repair must preserve that separate ban table. After a real VM reboot, live
listeners are probed again. The namespace and fixture services are removed.

Logs are `build/vm/routing-driver.log` and `build/vm/security-driver.log`.
Do not run VM suites concurrently; they intentionally change the same machine.

## Operations and observability

Core regressions also cover CPU/memory/network/disk counter arithmetic, counter
resets, interface changes, JSON escaping, bounded history ordering, statistics,
and relative configuration paths. The executable smoke suite reads the real
event stream, verifies local assets and JSON, rejects mutation methods and
foreign Host headers, and inspects the actual observation globals over Swank.

On the managed VM with the current package installed:

```sh
make vm-observability
```

This verifies growing live observations without restarting the application,
then starts a bounded CPU workload and observes it in the process data. It
pushes a valid configuration whose build intentionally fails and checks that
the desired commit differs from the still-running active release, with the
error counter increased. The original declaration is restored through Git and
the temporary workload is stopped. Browser checks cover all six views at
desktop/mobile sizes, real chart updates, configuration mapping, log reads,
and stream reconnection. Package-view checks cover APT simulation parsing,
kept-back packages, version/source labels, cadence/window eligibility and
preservation of successful journal timestamps after failure. The VM's package
status and index files remain unchanged by reading the interface.
Screenshots in the operations guide come from this
actual VM, not fabricated metric data.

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


## Recovery rehearsal

Follow [backup and recovery](backup-recovery.md) on a disposable VM. Write
a nested application file and a known database row. Make a backup, then push
a failing revision. Restore the backup in an empty [local VM](local-development.md).
Check both values, the recorded commit, the Git history and the effective
mounts with `hearth verify`. Repeat with a local source override. Confirm
public certificates and backups remain disabled. Test a normal shutdown and
restart. Use a separate bucket prefix for each test machine.
