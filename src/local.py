"""Private QEMU guest. Provision packages first, isolate before running applications."""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time

from backup import restore
from volume import require, run

HOME = Path(os.getenv("HEARTH_LOCAL_DIR", "~/.local/share/hearth/local")).expanduser().absolute()
PID = HOME / "qemu.pid"
MARKER = HOME / "guest.json"


def ssh(*args, **kwargs):
    port = json.loads(MARKER.read_text())["port"]
    return subprocess.run(["ssh", "-i", HOME / "key", "-p", str(port),
                           "-o", "BatchMode=yes", "-o", "IdentitiesOnly=yes", "-o", "ConnectTimeout=3",
                           "-o", "StrictHostKeyChecking=accept-new", "-o", f"UserKnownHostsFile={HOME}/known",
                           "root@127.0.0.1", *args], **kwargs)


def running():
    if not PID.exists():
        return False
    process = Path("/proc") / str(int(PID.read_text())) / "cmdline"
    try:
        args = process.read_bytes().split(b"\0")
        if not args[0]:
            return False
        require(b"hearth-local" in args and os.fsencode(HOME / "qemu.pid") in args,
                "Unrelated QEMU PID")
    except FileNotFoundError:
        return False
    return True


def down():
    if running():
        ssh("systemctl --no-block poweroff", timeout=15)
        for _ in range(90):
            if not running():
                return
            time.sleep(1)
        raise SystemExit("Guest did not shut down. See serial.log")


def boot(provision=False):
    port = json.loads(MARKER.read_text())["port"]
    network = "user,model=virtio-net-pci," + ("" if provision else "restrict=on,")
    cmd = ["qemu-system-x86_64", "-name", "hearth-local", "-accel",
           "kvm" if os.access("/dev/kvm", os.W_OK) else "tcg", "-m", "2048", "-smp", "2",
           "-display", "none", "-serial", "file:serial.log", "-monitor", "none",
           "-drive", "file=guest.qcow2,if=virtio,format=qcow2",
           "-drive", "file=seed.img,if=virtio,format=raw",
           "-nic", network + f"hostfwd=tcp:127.0.0.1:{port}-:22", "-daemonize", "-pidfile", HOME / "qemu.pid"]
    if provision and (HOME / "data.raw").exists():
        cmd.extend(["-drive", "file=data.raw,if=virtio,format=raw,readonly=on"])
    subprocess.run(cmd, cwd=HOME, check=True)
    for _ in range(180):
        if ssh("true", stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0:
            return
        time.sleep(1)
    raise SystemExit(f"Guest SSH unavailable. See {HOME}/serial.log")


def prepare_image(image, release, disk):
    if not image:
        name = f"debian-{13 if release == 'trixie' else 12}-genericcloud-amd64.qcow2"
        url = f"https://cloud.debian.org/images/cloud/{release}/latest/"
        sums = run("curl", "-fsSL", url + "SHA512SUMS")
        image = HOME / "base.qcow2"
        run("curl", "-fsSL", url + name, "-o", image)
        require([run("sha512sum", image).split()[0], name] in [line.split() for line in sums.splitlines()],
                "Debian image verification failed")
    run("qemu-img", "create", "-f", "qcow2", "-F", "qcow2", "-b", Path(image).resolve(),
        HOME / "guest.qcow2", f"{disk}G")
    run("ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", HOME / "key")
    key = (HOME / "key.pub").read_text().strip()
    (HOME / "user-data").write_text("#cloud-config\ndisable_root: false\nusers:\n  - name: root\n"
                                    f"    ssh_authorized_keys:\n      - {key}\n")
    (HOME / "meta-data").write_text("instance-id: hearth-local\n")
    run("cloud-localds", HOME / "seed.img", HOME / "user-data", HOME / "meta-data")


def copy_source(source):
    # Exclude ignored files, deleted files, the developer's Git config and credentials.
    names = subprocess.check_output(["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
                                    cwd=source).split(b"\0")
    selected = [n for n in names if n and os.path.lexists(os.path.join(os.fsencode(source), n))]
    require(b"hearth.lisp" in selected, "Source must contain hearth.lisp")
    with tempfile.TemporaryFile() as archive:
        subprocess.run(["tar", "-cf", "-", "--no-recursion", "--null", "-T", "-"], cwd=source,
                       input=b"\0".join(selected) + b"\0", stdout=archive, check=True)
        archive.seek(0)
        ssh("set -e; mkdir /root/source; cd /root/source; tar -xf -; git init -b main; git add -f .; "
            "git -c user.email=local@localhost -c user.name=Hearth commit -qm local; "
            "git -c safe.directory=/srv/hearth/repository.git -c core.hooksPath=/dev/null "
            "--git-dir=/srv/hearth/repository.git fetch /root/source HEAD:refs/heads/hearth-local",
            stdin=archive, check=True)


def provision_guest(args, binary):
    info = {}
    if args.backup:
        location = os.environ.get("HEARTH_S3_URI", "")
        require(location.startswith("s3://") and location.endswith("/"), "Set HEARTH_S3_URI=s3://bucket/prefix/")
        bucket, prefix = location[5:].split("/", 1)
        info = restore(bucket, prefix + "hearth/", args.backup, HOME / "data.raw")
    release = info.get("release", args.release)
    require(release in ("bookworm", "trixie"), "Unknown Debian release")
    prepare_image(args.image, release, 16 + (info.get("bytes", 8 * 1024**3) * 2 // 1024**3))
    boot(True)
    with open(binary, "rb") as stream:
        ssh("cat >/usr/local/bin/hearth && chmod 755 /usr/local/bin/hearth", stdin=stream, check=True)
    ssh("set -e; cloud-init status --wait || test $? = 2; "
        "export DEBIAN_FRONTEND=noninteractive; apt-get update --error-on=any; "
        "apt-get install -y --no-upgrade git curl lvm2 e2fsprogs nftables dnsmasq-base fail2ban python3-systemd; "
        "install -d /etc/hearth; touch /etc/hearth/local; hearth local-storage "
        + ("restore" if args.backup else "fresh"), check=True)
    if args.source or not args.backup:
        copy_source(args.source or ".")
    else:
        ssh("set -e; git -c safe.directory=/srv/hearth/repository.git -c core.hooksPath=/dev/null "
            "--git-dir=/srv/hearth/repository.git worktree add --detach /root/source "
            "$(python3 -c 'import json; print(json.load(open(\"/srv/hearth/deployments/active.json\"))[\"revision\"])')",
            check=True)
    ssh("hearth local-packages /root/source/hearth.lisp", check=True)
    start_applications()


def start_applications():
    down()
    (HOME / "data.raw").unlink(missing_ok=True)
    boot()
    # The first nftables load can interrupt an already established SSH session.
    ssh("systemd-run --no-block --remain-after-exit --unit=hearth-local-apply --property=Type=oneshot "
        "/usr/local/bin/hearth apply /root/source/hearth.lisp --source /root/source", check=True, timeout=30)
    for _ in range(900):
        state = ssh("systemctl is-active hearth-local-apply", stdout=subprocess.PIPE,
                    text=True, timeout=15).stdout.strip()
        if state == "active":
            break
        if state == "failed":
            ssh("journalctl -u hearth-local-apply --no-pager -n 40")
            raise SystemExit("Local deployment failed")
        time.sleep(2)
    else:
        raise SystemExit("Timed out waiting for local deployment")
    ssh("hearth verify /root/source/hearth.lisp", check=True)
    (HOME / "ready").touch()


def main(binary, arguments):
    parser = argparse.ArgumentParser(prog="hearth local")
    commands = parser.add_subparsers(dest="action", required=True)
    up = commands.add_parser("up")
    up.add_argument("--source")
    up.add_argument("--backup")
    up.add_argument("--image")
    up.add_argument("--release", choices=["trixie", "bookworm"], default="trixie")
    up.add_argument("--port", type=int, default=22225)
    for action in ("down", "destroy", "ssh"):
        commands.add_parser(action)
    args = parser.parse_args(arguments)
    if args.action == "up" and not HOME.exists():
        require(0 < args.port < 65536, "Invalid SSH port")
        HOME.mkdir(parents=True, mode=0o700)
        MARKER.write_text(json.dumps({"port": args.port, "kind": "hearth-local"}))
        provision_guest(args, binary)
        return
    require(not HOME.is_symlink() and not MARKER.is_symlink() and MARKER.is_file()
            and json.loads(MARKER.read_text())["kind"] == "hearth-local", "No Hearth VM")
    if args.action == "up":
        require(not (args.source or args.backup or args.image), "Destroy the existing VM before replacing its disks")
        require((HOME / "ready").exists(), "Incomplete provisioning. Inspect the guest or destroy and retry")
        if not running():
            boot()
    elif args.action == "ssh":
        ssh(check=True)
    else:
        down()
        if args.action == "destroy":
            shutil.rmtree(HOME)


if __name__ == "__main__":
    os.umask(0o077)
    main(sys.argv[1], sys.argv[2:])
