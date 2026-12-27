# Reproducible Hearth machines

See [operations](operations.md), [local development](local-development.md)
and [backup and recovery](backup-recovery.md) for the operator workflows.

A fresh Debian VM should be able to recover the machine from one completed
backup and the required external credentials, even if every other Git checkout
is gone. The same restore path should let a developer test local code against
a private copy of production data.

## Configuration

```lisp
(in-package :hearth-user)

(machine
 :release "trixie"
 :packages '("ca-certificates" "git")
 :firewall (firewall :incoming '((:tcp 22))
                     :outgoing '((:tcp 80 "deb.debian.org") (:tcp 443 "deb.debian.org")
                                 (:tcp 443 "security.debian.org") (:udp 123 "debian.pool.ntp.org")))
 :data-volume (data-volume :size-gib 50
                           :backup (s3 :bucket "my-backups"
                                       :prefix "maple/"
                                       :interval "1h"))
 :services
 (list (valkey "cache")
       (postgresql "db" :databases '("website") :users '("website")))
 :applications
 (list (application "website"
                    :packages '("python3" "python3-psycopg")
                    :connects-to '("cache" "db")
                    :environment '(("LOG_LEVEL" "info"))
                    :run '("./start")))
 :maintenance (maintenance :start "04:00" :end "05:00"
                           :timezone "Europe/Paris"))
```

- **Applications** build and run repository code, including workers and
  static sites. Keep existing routing, user, build and package capabilities.
- **Services** provide managed infrastructure. Choose Valkey or PostgreSQL. Each
  provider declares packages, storage, provisioning, health checks and the
  connection settings it supplies to consumers.
- **Connections** reference named services. For PostgreSQL the database
  defaults to the application name and the role to its Unix user. Support an
  explicit selection such as `:connects-to '(("db" :database "shop" :user "web"))`.
  Validate references, role access, peer identity and environment conflicts
  before apply. Inject libpq connection variables for a local Unix socket.
  Use peer authentication and keep passwords out of Git.
- **Dependencies** include Debian packages at machine, application and
  provider level. Express external systemd requirements such as
  `:requires '("wg-quick@private.service")` with both requirement and ordering
  dependencies. Record how external units are provisioned and which inputs
  must be supplied separately. A unit name alone cannot recreate a VPN.
- **Environment** values are ordinary configuration. Keep secrets and storage
  credentials in external files. General secret management is deferred.

## One volume for code and data

Use a sparse file created with `truncate` and attached with `losetup`, or
select an attached block device with `:device "/dev/disk/by-id/..."` in
place of `:size-gib`. Both paths feed a dedicated LVM physical volume and
volume group. Put ext4 on the data logical volume and reserve free extents
for snapshots. Account for snapshot space separately from requested data
capacity. Monitor free space on the sparse file's host filesystem too.

```text
/srv/hearth/                         ext4 mount point
├── repository.git/                  bare repository, refs and history
├── deployments/                     active revisions and build fingerprints
│   └── website/
│       ├── releases/                retained code and compiled artifacts
│       └── current -> releases/abc123/
├── applications/
│   └── website/                     entire tree writable by website
└── services/
    ├── cache/valkey/                 persistent key-value data
    └── db/
        └── data/                    PostgreSQL cluster including WAL
```

Bootstrap storage before creating the hosted repository. On recovery, read
the backup manifest before mounting the volume. On a new machine, make the
initial storage choice available to bootstrap before the first Git push.
Reject later changes that would silently switch storage or hide existing
data. Never format an existing filesystem implicitly. For growth, expand the sparse
file and refresh the loop device or expand the underlying disk. Resize the PV,
extend the LV and grow ext4 last. See [volume growth](backup-recovery.md#grow-the-volume).

Use stable storage identities across boots. Reattach the loop device when
needed, activate LVM and verify the mount before starting Git transport,
the controller or any dependent units. A missing mount must fail closed.
Never let applications write to an empty mount directory on the root disk.

Keep a configurable number of previous releases. Protect active releases
from cleanup. Record the last successful deployment independently of Git HEAD.
A push can be accepted while a deployment is pending or failing.

## Enforce the write boundary

Keep Debian writable for administration. Run applications with systemd
`ProtectSystem=strict`, `ProtectHome=true`, `PrivateTmp=true` and
`NoNewPrivileges=true`. Allow persistent writes only to the application's
automatic directory, exposed as `HEARTH_DATA`. Mount releases read-only for the running application. Isolate
build-time writes to staging and temporary storage. Restrict access to other
applications' data, the repository and database files through ownership and
permissions. Recreate runtime files and caches. Host logs are disposable by
default.

Verify the effective unit settings and mount identities. Test write attempts
from inside the running application. A clean restore is the end-to-end check
for dependencies and persistent state outside the declared boundary.

## Snapshot and upload

1. A systemd timer starts a single backup job. Coordinate with deployments,
   Git ref updates and cleanup while capturing the snapshot and its metadata.
2. Create an LVM snapshot of the data LV. Resume normal operations promptly.
   Read the snapshot directly. Never mount it or run recovery during backup.
   The snapshot cannot coordinate transactions spanning multiple systems.
3. Stream the snapshot block device through bounded buffers, compression and
   multipart upload to S3 or a compatible endpoint. Apply
   `posix_fadvise(..., POSIX_FADV_DONTNEED)` to consumed ranges. Monitor
   snapshot usage and abort if the snapshot becomes invalid.
4. Drop the snapshot as soon as reading ends, including on failure.
   Finish the upload and publish a manifest with the size and checksum.
   Include format version, volume layout, Git HEAD, active deployment revisions,
   Debian release, package inventory and PostgreSQL major version. Keep enough
   metadata outside the image to bootstrap recovery without a checkout.
5. Abort incomplete uploads and clean up interrupted jobs. Apply retention only after a new
   backup succeeds. Never select an incomplete upload as `latest`.

This is a raw image of the data LV. Treat backups as sensitive, including
Git history and potentially recoverable deleted bytes. Restrict access and
protect storage and transport. A restore needs the backup location and
credentials independently of the copy of `hearth.lisp` inside the image.

## Local development and disaster recovery

Reuse the QEMU and cloud-init tooling. Provide these workflows through the
local Hearth binary.

| Command | Intended result |
| --- | --- |
| `hearth local up` | Fresh VM from the current source tree with empty data |
| `hearth local up --backup latest` | Restore the recorded deployment and data without a checkout |
| `hearth local up --backup latest --source .` | Deploy a copy of the local working tree against restored data |
| `hearth local ssh` | Open a shell in the guest |
| `hearth local down` | Stop the guest and retain its disks |
| `hearth local destroy` | Remove the local VM and its private disks |

Resolve the backup location from a local profile or explicit input. Download
and verify the image before using it. Restore to a new LV inside the guest,
preserve Git history and load the recorded configuration. Check build
fingerprints against the guest package inventory before reusing artifacts.
Rebuild from the recorded source if needed. Stop on an incompatible PostgreSQL
major version until an explicit migration is available.

Keep restored VMs isolated by default. Allow only the provisioning access
needed to rebuild, with local port forwarding for development. Disable
production backups, certificate issuance and production network access
before starting workloads. Keep production credentials outside the guest.
Never push local changes back to the original repository automatically.

## Offline upgrades

All upgrades, including Debian release transitions, run offline. No process
mapping heuristic is needed. A new package installation may proceed through
the ordinary installation path only if it upgrades no installed packages.

Prepare and download the transaction while online. Recheck the maintenance
window immediately before requesting the reboot. Enter systemd's
`system-update.target`, apply the prepared transaction without starting
applications, record the result and reboot normally. Prevent reboot loops
on failure. Reobserve package versions, rebuild Hearth and affected releases,
and verify service health before marking the deployment ready.

Use the [systemd offline update protocol](https://manpages.debian.org/trixie/systemd/systemd.offline-updates.7.en.html)
with a dedicated APT service. This supports checking the staged transaction
and using Hearth's release-specific source list.

## Verification scope

Local tests cover configuration validation, rendering, backup streaming,
corruption, cleanup and offline transaction checks. Disposable Debian 13
VMs have exercised loop storage and an attached virtio disk, user isolation,
private service sockets, online volume growth, an offline upgrade and S3 emulator recovery
with both the original deployment and a local source override. The Debian 12 to 13 VM
test exercised an offline distribution upgrade and verified the rebuilt
native application. Real S3 endpoints and storage exhaustion still require
deployment-specific tests.
