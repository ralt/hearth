#!/usr/bin/env python3
"""Build Hearth on Debian 12, deploy a native app, upgrade to 13, verify rebuild.

Run scripts/vm.py up first. This modifies ONLY that disposable VM. Its config
deliberately opens a test maintenance window; production defaults stay at 4am.
"""
import argparse
import importlib.util
from pathlib import Path
import subprocess
import sys
import tarfile
import time

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("hearth_vm", ROOT / "scripts/vm.py")
vm = importlib.util.module_from_spec(spec)
spec.loader.exec_module(vm)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--skip-install", action="store_true")
    parser.add_argument("--background", action="store_true", help="Keep the regression running across interactive chat turns")
    args = parser.parse_args()
    if args.background:
        vm.STATE.mkdir(parents=True, exist_ok=True)
        with (vm.STATE / "driver.log").open("w") as output:
            process = subprocess.Popen([sys.executable, __file__] +
                                       (["--skip-install"] if args.skip_install else []),
                                       stdout=output, stderr=subprocess.STDOUT, start_new_session=True)
        (vm.STATE / "driver.pid").write_text(str(process.pid))
        print(f"Regression running as PID {process.pid}; progress: {vm.STATE / 'driver.log'}")
        return
    archive = vm.STATE / "source.tar.gz"
    with tarfile.open(archive, "w:gz") as tar:
        for path in ROOT.iterdir():
            if path.name not in {".git", "build", ".cache", ".state", ".playwright-mcp"}:
                tar.add(path, arcname=path.name)
    log_path = vm.STATE / "upgrade-test.log"
    with log_path.open("w") as log:
        def ssh(script, capture=False, check=True):
            result = subprocess.run(vm.ssh_args() + ["bash -se"], input=script, text=True,
                                    stdout=subprocess.PIPE if capture else log, stderr=log)
            log.flush()
            if check and result.returncode:
                raise RuntimeError(f"Guest command failed ({result.returncode}); see {log_path}")
            return result.stdout if capture else result.returncode

        print("Staging source in the disposable Bookworm VM.", flush=True)
        ssh("mkdir -p /opt/hearth\n")
        with archive.open("rb") as source:
            subprocess.run(vm.ssh_args() + ["tar -xz --no-same-owner -C /opt/hearth"], stdin=source,
                           stdout=log, stderr=log, check=True)
        ssh("chown -R root:root /opt/hearth\n")
        if not args.skip_install:
            print("Installing Debian-packaged build dependencies in the guest.", flush=True)
            ssh("export DEBIAN_FRONTEND=noninteractive\napt-get update\napt-get install -y --no-install-recommends sbcl cl-hunchentoot cl-local-time cl-swank build-essential libssl-dev git curl ca-certificates\n")
        print("Building Hearth on Debian 12.", flush=True)
        ssh("cd /opt/hearth\nmake build\n")
        print("Deploying the dynamically linked example on Debian 12.", flush=True)
        ssh("cd /opt/hearth/examples/native-app\ngit init -b main\ngit -c user.name=Hearth -c user.email=hearth@example.invalid add .\ngit -c user.name=Hearth -c user.email=hearth@example.invalid commit -m 'Describe the Bookworm machine'\n/opt/hearth/build/hearth apply hearth.lisp --source /opt/hearth/examples/native-app\n")
        before = ssh("curl -fsS http://127.0.0.1:8080/\n", capture=True)
        (vm.STATE / "before.txt").write_text(before)
        before_boot = ssh("cat /proc/sys/kernel/random/boot_id\n", capture=True).strip()
        assert "GLIBC_HEADER=2.36" in before, before
        before_state = ssh("cat /var/lib/hearth/state.sexp\n", capture=True)
        (vm.STATE / "before-state.sexp").write_text(before_state)
        print("Bookworm application healthy. Asking Hearth to upgrade the machine to Trixie.", flush=True)
        # Target release is a normal configuration change, applied through the
        # exact same command as the first deployment, rather than a test-only upgrader.
        ssh("cd /opt/hearth/examples/native-app\nsed -i 's/:release \"bookworm\"/:release \"trixie\"/' hearth.lisp\ngit -c user.name=Hearth -c user.email=hearth@example.invalid commit -am 'Move the whole machine to Trixie'\n/opt/hearth/build/hearth apply hearth.lisp --source /opt/hearth/examples/native-app\n", check=False)
        # The guest can disconnect as the successful workflow requests a reboot.
        # Check state on return; an SSH disconnect alone never proves success.
        print("Waiting for the guest to finish its upgrade and reboot.", flush=True)
        time.sleep(3)
        for _ in range(240):
            try:
                after = ssh("cat /etc/os-release\ncat /proc/sys/kernel/random/boot_id\ncurl -fsS http://127.0.0.1:8080/\n", capture=True)
                if 'VERSION_CODENAME=trixie' in after and "GLIBC_HEADER=2.41" in after and before_boot not in after:
                    break
            except RuntimeError:
                pass
            time.sleep(3)
        else:
            raise RuntimeError(f"Upgrade did not produce a healthy rebuilt Trixie service; see {log_path}")
        print("Verifying the rebuilt controller and idempotent application on Debian 13.", flush=True)
        ssh("cd /opt/hearth/examples/native-app\n/usr/local/bin/hearth apply hearth.lisp --source /opt/hearth/examples/native-app\n")
        after_state = ssh("cat /var/lib/hearth/state.sexp\n", capture=True)
        (vm.STATE / "after-state.sexp").write_text(after_state)
        assert ":VERIFIED-AFTER-REBOOT" in after_state, after_state
        assert ":CONTROLLER-REBUILT T" in after_state, after_state
        assert before_state != after_state
        (vm.STATE / "after.txt").write_text(after)
        linkage = ssh("ldd /var/lib/hearth/releases/example/*/bin/website\n", capture=True)
        (vm.STATE / "linkage.txt").write_text(linkage)
        assert "libcrypto.so.3" in linkage, linkage
        print(f"PASS: Debian 12 → 13, application/controller rebuilt, native service healthy after reboot. Evidence: {vm.STATE}", flush=True)


if __name__ == "__main__":
    main()
