# Storage, backup and recovery

Use a fresh dedicated VM and the [source build](development.md). Keep
the original machine and a verified independent backup until recovery works.

## Select storage before bootstrap

Bootstrap defaults to an 8 GiB ext4 LV backed by a sparse image at
`/var/lib/hearth/data.img`. The host needs room for real writes, snapshots
and its own operating system. For another size, create a trusted configuration
file such as `storage.lisp`:

```lisp
(machine :data-volume (data-volume :size-gib 50))
```

```sh
sudo ./build/hearth bootstrap --name Maple --volume-config storage.lisp
```

Only the volume settings are imported into the generated initial configuration.
For a dedicated **empty** disk use `:device "/dev/disk/by-id/…"` instead of
`:size-gib`. This authorizes LVM initialization and formatting. Check the
disk identity and contents independently. Signature and mount checks cannot
detect every kind of data. Hearth reserves VG name `hearth`, uses 80% of
an attached device for data and keeps the remaining extents for snapshots.
Keep the same device identity when increasing capacity.

`hearth-data.service` reattaches the image or checks the device, activates the
VG and verifies identities before mounting `/srv/hearth`. The repository,
retained builds, application directories and managed service data share this
volume. Check both layers of free space:

```sh
df -h /var/lib/hearth /srv/hearth
sudo vgs
sudo lvs -o lv_name,origin,lv_size,data_percent
```

## Grow the volume

Increase `:size-gib` in the machine's `hearth.lisp`, preserve any backup
settings, and push. For example, change 8 to 16. Hearth enlarges the
sparse file first, refreshes the loop device, grows the LVM physical and
logical volumes, then runs `resize2fs` on mounted ext4. Check the free
space on the host filesystem before writing more data.

For a dedicated device, expand it at the storage provider and make sure
Linux sees the new capacity. Hearth uses the same device path and grows
the data LV to 80% of the VG on reconciliation. A backup in progress must
finish before growth. Shrinking or replacing the device is refused.

## Schedule backups

Add the following to the machine declaration, preserving your storage settings.

```lisp
:data-volume (data-volume :size-gib 50
                          :backup (s3 :bucket "my-backups" :prefix "maple/"
                                      :interval "1h" :retain 7))
```

Use one prefix per machine. Intervals use minutes, hours or days (m, h, d).
The timer runs after activation and waits the interval after each job. Supply
credentials through the instance role or a root-only `/etc/hearth/backup.env`
with AWS_DEFAULT_REGION, AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY. For
compatible stores set HEARTH_S3_ENDPOINT to the HTTPS endpoint. The backup service runs as root and needs no
extra outgoing firewall rule. Grant list, upload, read, multipart abort
and retention delete permissions scoped to the backup location.

```sh
sudo systemctl start hearth-backup.service
sudo journalctl -u hearth-backup.service -n 40
systemctl list-timers hearth-backup.timer
```

Each job reads a raw, read-only snapshot and streams it through gzip.
Hearth drops the snapshot as soon as the read completes, before completing
the multipart upload. It never mounts the snapshot or runs recovery on it.
Filesystems and services can replay journals when the restored copy boots. The application stays
online. Heavy writes can invalidate a snapshot before upload finishes. Check
the journal, free space and the age of the last completed manifest. A failed
job leaves earlier manifests intact. Configure bucket lifecycle rules for
abandoned multipart uploads. Protect objects and manifests against tampering
and accidental deletion. Use encryption at rest. Raw blocks can include
deleted data, Git history and production records.

## Restore into a new local VM

Use a read-only AWS profile on the workstation. The URI is the bucket and
configured prefix, without the automatically appended `hearth/` directory.

```sh
export AWS_PROFILE=hearth-restore
export HEARTH_S3_URI=s3://my-backups/maple/
hearth local up --backup latest
hearth local ssh
```

Use a manifest basename without `.json` instead of `latest` to select a
specific recovery point. Hearth checks the object size and decompressed
SHA-256 before booting. Allow room for the image and the guest disks.
The manifest records Debian, package versions, main and
the successfully deployed commit. Package versions are evidence for recovery.
A fresh installation can resolve newer versions, triggering new builds.

Inside the guest, compare the recorded revision with the checkout and test
a known application file or service record.

```sh
cat /srv/hearth/deployments/active.json
git -C /root/source rev-parse HEAD
hearth verify /root/source/hearth.lisp
ls /srv/hearth/applications/website
```

This restores to an isolated local VM. Production promotion, external secrets,
VPN provisioning, major database migrations and DNS cutover remain manual.
See [local development](local-development.md) for shutdown and cleanup.
