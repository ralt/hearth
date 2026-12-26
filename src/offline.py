"""Stage APT transactions for systemd's offline update boot."""
import json
import os
from pathlib import Path
import subprocess
import sys

STATE = Path("/var/lib/hearth-offline")
TRIGGER = Path("/system-update")
PLAN = STATE / "transaction.json"
RESULT = STATE / "result"
APT = ["apt-get", "-y", "-o", "DPkg::Lock::Timeout=120",
       "-o", "Dpkg::Options::=--force-confdef", "-o", "Dpkg::Options::=--force-confold"]


def changes(args):
    output = subprocess.check_output(APT + ["-s"] + args, text=True)
    return [line for line in output.splitlines() if line.startswith(("Inst ", "Remv ", "Conf "))]


def guard():
    # APT invokes this hook under its own lock before handing packages to dpkg.
    installed = set(subprocess.check_output(
        ["dpkg-query", "-W", "-f=${Package} ${db:Status-Status}\\n"], text=True).splitlines())
    for path in sys.stdin:
        name = subprocess.check_output(["dpkg-deb", "-f", path.strip(), "Package"], text=True).strip()
        if name + " installed" in installed:
            raise SystemExit("Package upgrade requires an offline boot: " + name)


def prepare(args):
    STATE.mkdir(mode=0o700, exist_ok=True)
    if RESULT.exists() and RESULT.read_text() != "success":
        raise SystemExit("Inspect the failed offline update before retrying")
    if os.path.lexists(TRIGGER) or os.path.lexists("/etc/system-update"):
        raise SystemExit("An offline update is already armed")
    plan = changes(args)
    if not plan:
        PLAN.unlink(missing_ok=True)
        return
    subprocess.run(APT + ["--download-only"] + args, check=True)
    PLAN.write_text(json.dumps([args, plan]))


def apply():
    if not TRIGGER.is_symlink() or TRIGGER.readlink() != STATE:
        return
    TRIGGER.unlink()
    RESULT.write_text("failed")
    args, plan = json.loads(PLAN.read_text())
    if changes(args) != plan:
        raise RuntimeError("APT transaction changed since download")
    # Package scripts must not start systemd services in the update boot.
    subprocess.run(APT + ["--no-download"] + args, check=True,
                   env=dict(os.environ, SYSTEMD_OFFLINE="1"))
    if args[0] == "dist-upgrade":
        sources = Path("/etc/apt/sources.list.d")
        target = sources / "hearth.sources"
        target.write_bytes((STATE / "release.sources").read_bytes())
        for old in [Path("/etc/apt/sources.list"), *sources.glob("*.list"), *sources.glob("*.sources")]:
            if old != target and old.exists():
                old.rename(old.with_suffix(old.suffix + ".hearth-disabled"))
    PLAN.unlink()
    RESULT.write_text("success")


if __name__ == "__main__":
    os.environ.update(LC_ALL="C", DEBIAN_FRONTEND="noninteractive", NEEDRESTART_MODE="l")
    action, *arguments = sys.argv[1:]
    if action == "guard":
        guard()
    elif action == "prepare":
        prepare(arguments)
    elif action == "apply":
        apply()
    else:
        raise SystemExit("Invalid offline action")
