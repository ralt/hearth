#!/usr/bin/env python3
"""Disposable Debian Bookworm VM for Hearth's real upgrade regression.

All disks, credentials and logs live under ignored build/vm/. No host packages,
bridges or services are modified. SSH forwarding binds to loopback only.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import signal
import shlex
import subprocess
import sys
import urllib.request

ROOT = Path(__file__).resolve().parents[1]
STATE = ROOT / "build/vm"
IMAGE = STATE / "bookworm.qcow2"
DISK = STATE / "test.qcow2"
PORT = "22224"
BASE = "https://cloud.debian.org/images/cloud/bookworm/latest/"


def run(*args, **kwargs):
    return subprocess.run([str(x) for x in args], check=True, **kwargs)


def ssh_args():
    return ["ssh", "-i", str(STATE / "id_ed25519"), "-p", PORT,
            "-o", "BatchMode=yes", "-o", "IdentitiesOnly=yes", "-o", "ConnectTimeout=5",
            "-o", "StrictHostKeyChecking=accept-new", "-o", f"UserKnownHostsFile={STATE / 'known_hosts'}",
            "root@127.0.0.1"]


def prepare():
    STATE.mkdir(parents=True, exist_ok=True)
    if not IMAGE.exists():
        urllib.request.urlretrieve(BASE + "debian-12-genericcloud-amd64.qcow2", IMAGE)
    sums = STATE / "SHA512SUMS"
    if not sums.exists():
        urllib.request.urlretrieve(BASE + "SHA512SUMS", sums)
    wanted = next(line.split()[0] for line in sums.read_text().splitlines()
                  if line.split()[-1].lstrip("*") == "debian-12-genericcloud-amd64.qcow2")
    with IMAGE.open("rb") as image:
        actual = hashlib.file_digest(image, "sha512").hexdigest()
    if actual != wanted:
        raise RuntimeError("Official image checksum does not match; remove the cached image and sums, then retry.")
    print("Official Debian image SHA-512 verified.", flush=True)
    key = STATE / "id_ed25519"
    if not key.exists():
        run("ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", key)
    public = key.with_suffix(".pub").read_text().strip()
    (STATE / "user-data").write_text(
        "#cloud-config\ndisable_root: false\nssh_pwauth: false\n"
        "users:\n  - name: root\n    lock_passwd: true\n    ssh_authorized_keys:\n"
        f"      - {public}\n"
        "write_files:\n  - path: /etc/ssh/sshd_config.d/99-hearth-test.conf\n"
        "    content: |\n      PermitRootLogin prohibit-password\n"
    )
    (STATE / "meta-data").write_text("instance-id: hearth-bookworm-upgrade\nlocal-hostname: hearth-test\n")
    if not (STATE / "seed.img").exists():
        run("cloud-localds", STATE / "seed.img", STATE / "user-data", STATE / "meta-data")
    if not DISK.exists():
        run("qemu-img", "create", "-f", "qcow2", "-F", "qcow2", "-b", IMAGE, DISK, "12G")


def up():
    prepare()
    pidfile = STATE / "qemu.pid"
    if pidfile.exists():
        pid = int(pidfile.read_text())
        try:
            os.kill(pid, 0)
            raise RuntimeError(f"VM already running as PID {pid}.")
        except ProcessLookupError:
            pidfile.unlink()
    run("qemu-system-x86_64", "-name", "hearth-upgrade-test", "-accel", "tcg,thread=multi",
        "-cpu", "max", "-smp", "2", "-m", "2048", "-display", "none",
        "-serial", f"file:{STATE / 'serial.log'}", "-monitor", "none",
        "-drive", f"file={DISK},format=qcow2,if=virtio",
        "-drive", f"file={STATE / 'seed.img'},format=raw,if=virtio",
        "-nic", f"user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:{PORT}-:22",
        "-pidfile", pidfile, "-daemonize")
    print(f"VM started. Use: python3 scripts/vm.py ssh cat /etc/os-release")


def down():
    pidfile = STATE / "qemu.pid"
    if not pidfile.exists():
        print("VM is stopped.")
        return
    pid = int(pidfile.read_text())
    # Check ownership via the process's actual executable and arguments before
    # signalling; never kill an unrelated process that reused a stale PID.
    try:
        command = Path(f"/proc/{pid}/cmdline").read_bytes()
    except FileNotFoundError:
        pidfile.unlink(missing_ok=True)
        return
    if b"qemu-system-x86_64" not in command or b"hearth-upgrade-test" not in command:
        raise RuntimeError("Stale PID points to another process; refusing to signal it.")
    os.kill(pid, signal.SIGTERM)
    print(f"Stopped test VM {pid}. Disk and logs retained in {STATE}.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=["prepare", "up", "down", "ssh", "ssh-args"])
    parser.add_argument("arguments", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    if args.command == "prepare": prepare()
    elif args.command == "up": up()
    elif args.command == "down": down()
    elif args.command == "ssh-args": print(json.dumps(ssh_args()))
    else: return subprocess.call(ssh_args() + [shlex.join(args.arguments)])
    return 0


if __name__ == "__main__":
    sys.exit(main())
