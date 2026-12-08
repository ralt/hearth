# Hearth

**Pet, not cattle.**

Hearth is a self-hosted PaaS for your own Debian server. The aim is
simple: push your changes with Git, keep the whole machine in view, and let
maintenance happen at hours that suit you.

Hearth deliberately rejects containers. Applications run directly on Debian
and use its shared libraries. Hearth is
being built to carry improvements to that foundation through to the software
you run, including the rebuilds and restarts that make an update take effect.

One repository describes the whole VM: applications, services, packages, and
maintenance policy. You keep the machine, root access, and the freedom to look
inside.

## Where things stand

This is an early prototype. It can describe a machine, inspect Debian package
state, plan changes, render systemd units, and apply native application builds
and service changes. Its first distribution upgrade recipe covers Debian 12
(Bookworm) to Debian 13 (Trixie), rebuilding the controller and applications as
part of the same operation.

The saved executable includes a running HTTP server and a local development
workshop. Git pushes and clones can pass through its command dispatcher to the
normal Git binaries. Both network listeners bind to loopback.

Automatic bootstrap, continuous Git-triggered reconciliation, public HTTP
routing, application secrets, and the operations dashboard are still being
built. The marketing site presents the intended experience and labels its
dashboard illustration as a product concept.

- [Development and local setup](docs/development.md)
- [Operating the prototype](docs/operations.md)
- [Architecture and decisions](docs/architecture.md)
- [Disposable VM regression](docs/testing.md)
- [Marketing website](https://margaine.com/hearth/)

## Look around

The marketing site is plain HTML, CSS, and a little JavaScript. No build step or
external assets are needed:

```sh
make preview
```

Open `http://127.0.0.1:8787`. The source is in `website/`.

The application example in `examples/native-app/` reports both the library
headers it was built against and the shared libraries its process is using.
It exists to make the Debian upgrade behavior observable.
