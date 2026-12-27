# Storage, backup and recovery

Use a fresh dedicated VM and the [source build](development.md). Keep
the original machine and a verified independent backup until recovery works.

## Where Maple stores its files

Bootstrap creates an 8 GiB ext4 logical volume by default. A sparse file at
`/var/lib/hearth/data.img` backs it. You can grow it later and add backups
independently. The host needs room for real writes, snapshots and Debian.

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

Bootstrap writes the default 8 GiB volume to `hearth.lisp`. To double its
capacity, change `:size-gib` from 8 to 16 and push to `main`. Preserve any
backup settings.

```lisp
:data-volume (data-volume :size-gib 16)
```

Hearth enlarges the sparse file, refreshes the loop device, grows the LVM
physical and logical volumes, then runs `resize2fs` on mounted ext4. Check
`df -h /srv/hearth` after the deployment. Growth waits for any running
backup. Hearth rejects shrinking the volume or switching its backing device.

## Use a dedicated disk

To create Maple on a dedicated **empty** disk, put the device in
`storage.lisp` on the VM. Check the disk identity and contents independently.
This authorizes LVM initialization and formatting. Signature and mount checks
cannot detect every kind of data.

```lisp
(machine :data-volume (data-volume :device "/dev/disk/by-id/YOUR-DISK"))
```

```sh
sudo ./build/hearth bootstrap --name Maple --volume-config storage.lisp
```

Bootstrap reads just the volume settings. To grow this layout, expand the
same disk at the provider and check that Linux sees its new capacity. Hearth
grows the data LV to 80% of the volume group during reconciliation, leaving
the remaining extents for snapshots. Keep `:device` in your declaration.

## Schedule backups

Add `:backup` to the same volume declaration. This example keeps Maple at
16 GiB. If you use an attached disk, keep its `:device` instead of `:size-gib`.

```lisp
:data-volume (data-volume :size-gib 16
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
a known application file or service record. Replace `website` with the name
of the application you want to check.

```sh
cat /srv/hearth/deployments/active.json
git -C /root/source rev-parse HEAD
hearth verify /root/source/hearth.lisp
ls /srv/hearth/applications/website
```

This restores to an isolated local VM. Production promotion, external secrets,
VPN provisioning, major database migrations and DNS cutover remain manual.
See [local development](local-development.md) for shutdown and cleanup.
