# What makes a Hearth machine reproducible?

Maple has two inputs you control. The Git repository describes what to run.
The volume mounted at `/srv/hearth` holds the files that must survive a
rebuild, including the repository itself. A fresh Debian VM supplies the
operating system.

## Which revision is running?

A push updates `main`. Hearth builds the applications and checks their
health. A build can fail after Git accepts the push. In that case the
newest commit and the working deployment differ.

Check the dashboard or compare the two revisions on Maple.

```sh
sudo -u git git --git-dir=/srv/hearth/repository.git rev-parse main refs/hearth/active
```

Hearth records the successful deployment under `/srv/hearth/deployments/`.
The active Git reference keeps that source available for a rebuild.

## Where should an application write?

Each application owns `/srv/hearth/applications/<name>/` for uploads, indexes
and other persistent files. Two apps named `shop` and `blog` get separate
directories even when both serve websites. Each app’s systemd unit
makes its release and the system
read-only and gives it private temporary storage. Files in temporary
storage can disappear when the service stops.

Managed services keep their files under `/srv/hearth/services/`.
Declare access with `:connects-to` and use the connection settings Hearth
provides. See [applications and services](operations.md#declare-applications-and-workers).

## What changes on a rebuild?

Debian resolves packages from the configured repositories using the declared
pins and priorities. The available versions can change. Hearth records the
package inventory so it can detect changes and rebuild applications against
the installed libraries. To see the effect on Maple, compare the build and
runtime versions reported by the [example website](../examples/native-app/main.c).

Keep machine settings in `hearth.lisp`. Manual edits under `/etc`, packages
installed by hand and files elsewhere on the root disk fall outside the
volume backup. Keep a separate record of external dependencies such as
DNS, provider settings and credentials needed to read the backup.

## Test a recovery

Follow [storage and backups](backup-recovery.md) to create a snapshot.
It includes the code, releases, application files and service data at one
instant. The restored filesystem and services may need to replay their
journals on first use.

On a workstation with backup access, run `hearth local up --backup latest`
in a fresh VM directory. Check the active revision, read a known upload
and exercise an application request that uses a service. In another VM,
add `--source .` to test a proposed change with the same data. The
[local development guide](local-development.md) covers guest networking,
SSH and cleanup.
