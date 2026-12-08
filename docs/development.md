# Development

Hearth uses Common Lisp on SBCL, with Hunchentoot for HTTP and Swank for live
inspection and redefinition. The command-line executable contains the runtime,
application code, Swank extensions, and the controller source needed for its
own rebuild after a Debian upgrade.

## Build on Debian

Install build dependencies on your development machine:

```sh
sudo apt-get install sbcl cl-hunchentoot cl-local-time cl-swank git make
make build
make check
make smoke
```

`make build` produces `build/hearth`. Compiler artifacts stay in `.cache/`.
The native binary still uses system shared libraries, system timezone data, and
Debian command-line tools. It is built for a particular architecture and libc
baseline; a binary built on a newer Debian release may not run on an older one.
Build on the oldest release you intend to bootstrap.

The loader uses Debian's `/usr/share/common-lisp/source/`, with optional
Quicklisp sources under `~/quicklisp/`. Set `QUICKLISP_HOME` or `SWANK_SOURCE`
when your sources live elsewhere. It isolates ASDF's registry from unrelated
project configuration. Prefer Debian-packaged sources when testing an upgrade.

Swank 2.27 on Bookworm and newer Swank systems expose their extensions
differently; the loader supports both arrangements and preloads extensions into
the saved executable.

## Try it without changing your machine

```sh
./build/hearth plan examples/hearth.lisp --observed examples/observed.sexp
./build/hearth render examples/hearth.lisp --output build/units/
./build/hearth observe
./build/hearth serve examples/hearth.lisp --observed examples/observed.sexp
```

The fixture describes a Bookworm machine whose desired configuration targets
Trixie. Planning does not install packages, write system units, or reboot.
`observe` reads the real host's Debian release and installed package inventory.

The development server exposes `GET /health`, `GET /status`, and `GET /plan` on
`127.0.0.1:7474`, with Swank on `127.0.0.1:4005`. It does not expose a mutation
HTTP endpoint. Call `(hearth::refresh-plan)` through Swank to reread the
configuration and observation. Results use readable S-expressions.

## Configuration

`examples/hearth.lisp` is administrator code that constructs a machine value.
The configuration language is ordinary Lisp, so you can compose service
definitions with functions and reuse shared policy. Evaluating a configuration
has administrator authority. Constructors themselves only construct and
validate data; applying machine changes is a separate operation.

Service commands are argument arrays, never shell strings. Shell execution
remains possible when deliberately requested as an argument array such as
`("sh" "-c" "...")`, because administrators are trusted.

## Checks

`make check` runs regression checks for convergence, dependency changes, native
package architecture names, maintenance windows and DST, service removal, Git
command dispatch, and unit rendering. It also checks the site's local links and
structure.

`make smoke` exercises the executable from a temporary working directory,
pushes and clones through the Git dispatcher, verifies both listeners bind
only to loopback, performs a real Swank handshake, and changes an HTTP handler
through the running image. Temporary repositories and processes are removed.
