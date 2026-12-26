# Development

Hearth uses Common Lisp on SBCL, Hunchentoot for HTTP, and Swank for live
inspection and redefinition. Python 3 helpers for LVM, S3, APT and local QEMU are embedded in the binary. Qlot manages the
Lisp dependencies; Debian supplies the native shared libraries and tools.

For application development and restored data, see [local VMs](local-development.md).

## Build

```sh
sudo apt-get install sbcl curl git make libssl-dev python3
make deps
make build
make check
make smoke
```

`make deps` installs a checksum-pinned Qlot release under `.tools/`, then uses
`qlfile.lock` to populate `.qlot/`. No global Lisp installation is modified.
Compiler artifacts stay in `.cache/`. `scripts/load.lisp` loads the project
Qlot environment and rejects runtime dependencies resolved outside it.

Update dependencies deliberately with `sbcl --script scripts/deps.lisp update`.
Review both the lockfile and the regression results before committing an
update. OS updates don't update Lisp code already saved into an image; a new
lockfile and rebuild carry those changes into Hearth.

The executable is `build/hearth`. It contains the runtime, application code,
Swank extensions, the controller's source bundle, and its Qlot manifests for
rebuilding after an OS upgrade. Native libraries remain shared. Build a binary
on the oldest Debian release it needs to run on. The published package targets
Debian 13 amd64; an older host can build a compatible binary from source.

## Inspect without changing the host

```sh
./build/hearth plan examples/hearth.lisp --observed examples/observed.sexp
./build/hearth render examples/hearth.lisp --output build/units/
./build/hearth observe
./build/hearth serve examples/hearth.lisp --observed examples/observed.sexp
```

The fixture's desired release is Trixie while its observed release is Bookworm.
Planning never writes system units, installs packages, or requests a reboot.
`observe` reads the real host's Debian release and installed package inventory.

The preview serves `/`, `/health`, `/status`, and `/plan` on
`127.0.0.1:7474`, with Swank on `127.0.0.1:4005`. It has no mutation HTTP
endpoint. Call `(hearth::refresh-plan)` through Swank to reread the fixture.
Operational data uses readable S-expressions.

## Configuration

`examples/hearth.lisp` is trusted administrator code that constructs a machine
value. Compose application and service definitions with ordinary functions. The constructors
only construct and validate data; applying machine changes is a separate
operation. Configuration evaluation itself has administrator authority.

Commands are argument arrays rather than shell strings. Explicit shell use is
possible with an array such as `("sh" "-c" "...")`, because administrators are
trusted. Persistent application data belongs outside release directories.

An optional `:name` sets the machine's display name. Its slug determines the
hostname and Git repository path. Omitting `:name` preserves the name chosen
at bootstrap. Application names, machine names, and ports are validated before
planning.

## Tests and tools

- `make check`: FiveAM core regressions plus static-site links, anchors, assets, and branding checks.
- `make smoke`: a saved binary in a temporary directory, real Git push/clone through the Lisp dispatcher, HTTP behavior, loopback listeners, and a real Swank session that redefines an HTTP handler.
- `make vm-test`: a real Debian VM and the native application/controller rebuild and reboot path.
- `make vm-managed`: named bootstrap, a real Git SSH push, log export, and zero-change recovery after a controller restart.
- `make vm-apps`: rejected main pushes, source working directories and users, static/proxy sites, and Git-managed SSH key rotation.
- `make vm-routing`: native Nginx/Certbot, real local ACME issuance, renewal, rollback, and route retirement.
- `make vm-security`: real IPv4/IPv6 packet filtering in both directions, explicit openings, automatic SSH bans, and protected reboot.
- `make vm-observability`: live metrics/counters, real CPU activity, service observations, read-only API, and a failed Git build which preserves the previous active release.

Tools live in `hearth/tools` and can be loaded and used from a REPL. Thin
`scripts/*.lisp` entry points make them available from Make. VM disks and test
credentials stay under ignored `build/vm/`; test-created local repositories and
processes are cleaned up. See [testing](testing.md) for running the VM suites.

`make preview` starts the marketing site with Hunchentoot at
`http://127.0.0.1:8787`. It has no frontend dependency installation or build step.

The operations interface is separate from the marketing site. Its local HTML,
CSS and JavaScript live under `ui/` and are saved into the executable by
`scripts/build.lisp`. Rebuild after asset edits, then run `hearth serve CONFIG`
for a read-only preview. Preview graphs measure the computer running Hearth;
the declared services are explicitly marked as not observed. The server and
collector live in `src/server.lisp`, `src/metrics.lisp`, `src/dashboard.lisp`,
and `src/statistics.lisp`. See [observability](observability.md) for the globals.
