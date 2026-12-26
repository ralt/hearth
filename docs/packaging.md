# Debian packages and the APT repository

The published 0.4.2 package predates the new volume layout. Do not publish a
new build under that version or install it over the old repository layout.

Hearth's first package targets Debian 13 (Trixie), amd64. Build it on Debian 13
so its dynamic libraries and declared package dependencies match the target.

```sh
make package
make repository
```

`make package` uses the Qlot-pinned `linux-packaging` library and project-local
FPM 1.17.0. A small ASDF adapter packages Hearth's existing saved executable
instead of requiring a custom statically linkable SBCL runtime. The library
still discovers the Debian packages providing loaded FFI libraries. System
shared libraries are dependencies of the package, not copied into it.

The package is `build/packages/hearth_0.4.2_amd64.deb`. It installs
`/usr/bin/hearth`, its copyright/license text, and the README. Installation
alone does not take over a machine: the administrator explicitly runs
`hearth bootstrap --name Maple` to do that.

On upgrade, the package stops an active controller before replacing its saved
image, so an old controller cannot rebuild itself over the new executable.
For the source preview, stage Debian updates through Hearth's offline
transaction. On a fresh machine, bootstrap from the new binary to install
the embedded volume, backup and offline helpers. The package rejects upgrading itself from inside
`hearth.service`, where stopping the service would interrupt APT itself.

`make repository` downloads checksum-pinned `ralt/repogen` 1.0.4 and generates
`website/apt/`, including the package pool, Packages indexes, Release,
InRelease, and signatures. The existing GitHub Pages workflow publishes this
static directory alongside the website at:

`https://margaine.com/hearth/apt/`

Only package files, signed metadata, and the public key belong in Git. Private
signing material is generated under ignored `.state/`: GnuPG's home is
`.state/gnupg/` and Repogen's private-key export is
`.state/apt-signing-key.asc`, restricted to the owner. Back these up securely.
Losing them requires a repository-key rotation. Never add `.state/` to a source
archive, Git commit, release, or Pages artifact.

The key fingerprint is available with:

```sh
gpg --homedir .state/gnupg --fingerprint
```

Clients use the published ASCII public key with a repository-specific
`signed-by=` entry. No `trusted=yes`, disabled signature checks, or global
`apt-key` import is needed. The installation page contains the exact client
commands.

## Publishing another version

Change the application and package version together, build and test the saved
executable, then run `make package` and `make repository`. Keep packages that
should remain available in `build/packages/` when regenerating, or restore them
from the tracked repository pool first. Review generated metadata and verify
its signatures before committing the public output.

Push the source and `website/apt/` to GitHub. Wait for the Pages deployment to
finish, then test `apt update` and installation from the hosted URL on a
supported disposable VM. A local signature check alone doesn't verify hosted
paths, redirects, file permissions, or actual installation.

The source matching each published binary must remain available under Hearth's
GPLv3 license, with its build scripts and lockfile. Package publication is a
maintainer action; the workflow deliberately contains no private signing key.
