# Local development

Use the [source build](development.md) of Hearth on Linux x86-64.
On Debian install the local tools alongside
[the build dependencies](development.md).

```sh
sudo apt install python3 python3-boto3 qemu-system-x86 qemu-utils cloud-image-utils genisoimage openssh-client git curl
```

Run as your regular user. KVM is optional. The first boot downloads a Debian
generic cloud image and verifies it against Debian's SHA512SUMS. For an
existing trusted base image, pass `--image /absolute/path/to/base.qcow2` and
keep the backing file in place. The default release is Trixie. Pass
`--release bookworm` for a fresh Debian 12 guest with a matching binary.

## Try a working tree

From the Hearth checkout, try Maple’s [example website](../examples/hearth.lisp).
The app reports the versions of glibc and OpenSSL it builds and runs with.

```sh
export PATH="$PWD/build:$PATH"
hearth local up --source examples
hearth local ssh
```

For your own application, start from its checkout containing `hearth.lisp`.
Use a separate VM path or destroy the example first.

```sh
hearth local up
hearth local ssh
```

Hearth copies tracked and non-ignored untracked files from the selected directory,
including uncommitted changes. Review those files first. The guest makes a
local commit and runs Hearth against it. It has no push remote to production.
This is a point-in-time copy. To try a new source snapshot, create a new
guest or destroy the old one first.

Inside the guest, check the installed configuration and run the app's local
health check. Replace the example name and port with your own.

```sh
hearth verify /root/source/hearth.lisp
systemctl status hearth-website
journalctl -u hearth-website -n 50
curl http://127.0.0.1:8080/
exit
```

## Work with restored data

Set up the [S3 profile and backup location](backup-recovery.md). Use one
of the following commands with a new local VM path.

```sh
hearth local up --backup latest
hearth local up --backup latest --source .
```

The first command runs the recorded deployment, even when a later push failed.
The second deploys your local working tree against a copy of that data. Use
only trusted backups and source. Machine configuration is executable Lisp.
During provisioning the guest has network access for package installation
and evaluates the configuration. Before building or starting applications,
Hearth reboots the guest with QEMU user networking restricted. There is no
outbound Internet access for builds or applications. Vendor build dependencies
or declare Debian packages. Local mode ignores production administrator keys,
disables public TLS and backups, and uses a separate guest SSH key.

## Manage the VM

```sh
hearth local down
hearth local up
hearth local destroy
```

Down preserves the disks. Up resumes a completed guest. Destroy powers off
and deletes the local VM directory including its copy of the data. Use an
unused directory path that does not yet exist for `HEARTH_LOCAL_DIR` (default
`~/.local/share/hearth/local`). For a second VM set a different directory
and pass a different `--port` on first boot. SSH listens on host loopback
port 22225 by default. To forward an application port:

```sh
vm=${HEARTH_LOCAL_DIR:-$HOME/.local/share/hearth/local}
ssh -i "$vm/key" -o UserKnownHostsFile="$vm/known" -p 22225 \
    -L 127.0.0.1:8080:127.0.0.1:8080 root@127.0.0.1
```

On failure inspect `serial.log` in the VM directory. If SSH is available,
check `journalctl -u hearth-local-apply`. A failed setup may still be in the
networked provisioning phase. Shut down the guest before investigating
untrusted data. Destroy an incomplete guest before retrying.
