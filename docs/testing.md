# Disposable VM regression

The regression uses a real Debian 12 cloud image, a copy-on-write QEMU disk,
Debian-packaged build dependencies, and a native example application. It runs
with software emulation when `/dev/kvm` is unavailable. It does not install
packages, change networking, or run the apply command on the developer's host.

Host requirements: `qemu-system-x86_64`, `qemu-img`, `cloud-localds`, OpenSSH,
and Python 3.11 or newer. Allow roughly 2 GiB of VM memory and several GiB of
disk space. Software-emulated compilation and a full release upgrade can take
substantial time.

```sh
python3 scripts/vm.py up
python3 scripts/vm.py ssh cat /etc/os-release
python3 scripts/test-vm.py --background
```

The image comes from Debian's official cloud image service over HTTPS. Its
SHA-512 is checked against the official checksum list fetched over HTTPS.
This does not independently verify the checksum list's GPG signature.

The test:

1. Builds Hearth using Bookworm's runtime and packaged Lisp libraries.
2. Deploys a dynamically linked HTTP application through `hearth apply`.
3. Checks the application was compiled against Bookworm's libc headers.
4. Changes the machine's desired release to Trixie in Git.
5. Invokes the same apply operation to upgrade Debian, rebuild the controller,
   rebuild the application, activate it, and request a reboot.
6. Checks the running application reports Trixie's libc headers and runtime,
   verifies dynamic OpenSSL linkage, and invokes the rebuilt controller again
   to verify the post-reboot machine.

The guest's example configuration intentionally opens an all-day test
maintenance window. The application defaults remain 04:00–05:00. The core suite
separately checks daytime deferral, missing a window, midnight-spanning windows,
and both daylight-saving transitions.

Everything lives under ignored `build/vm/`: disks, a dedicated SSH key,
loopback-specific known_hosts, serial output, before/after observations, and
test logs. No credential or VM image belongs in the source repository.

Progress is in `build/vm/driver.log`; detailed guest output is in
`build/vm/upgrade-test.log`. SSH uses loopback port 22224. The regression is
currently intended for a fresh test disk. For another independent run, stop the
VM and move its `test.qcow2` aside before starting again; preserve evidence you
want to inspect.

```sh
python3 scripts/vm.py ssh systemctl poweroff
python3 scripts/vm.py down
```

The second command is a fallback that terminates the owned emulator and retains
its disk. Never treat a successful SSH disconnect as proof of a successful
upgrade; the test verifies the resulting release, application, and journal.

Passing this test demonstrates a particular release transition and example
workload. Power loss during dpkg operations, database migrations, third-party
archives, and automated recovery from health failures need further regression
coverage.
