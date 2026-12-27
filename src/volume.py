"""Private Debian helper embedded in the Hearth executable."""
import json
import os
from pathlib import Path
import shutil
import stat
import pwd
import subprocess
import sys

ROOT = Path("/srv/hearth")
LV = "/dev/hearth/data"
CONFIG = Path("/etc/hearth/volume.json")
IMAGE = Path("/var/lib/hearth/data.img")
GIB = 1024**3


def run(*args):
    return subprocess.check_output(args, text=True, env=dict(os.environ, LC_ALL="C")).strip()


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def device(config):
    if "device" in config:
        path = config["device"]
    else:
        require(IMAGE.is_file() and not IMAGE.is_symlink(), "Missing Hearth image")
        path = run("losetup", "--find", "--show", "--nooverlap", "--direct-io=on", IMAGE)
    require(stat.S_ISBLK(os.stat(path).st_mode), "Expected a block device")
    return path


def uuid(path):
    return run("blkid", "-p", "-s", "UUID", "-o", "value", path)


def verify(config):
    require(ROOT.is_mount() and os.stat(ROOT).st_dev == os.stat(LV).st_rdev
            and uuid(LV) == config["uuid"], "Wrong or missing Hearth mount")
    require(run("findmnt", "-n", "-o", "FSTYPE", "-M", ROOT) == "ext4", "Expected ext4")


def mount(config):
    if not ROOT.is_mount():
        require(not ROOT.is_symlink() and (not ROOT.exists() or not any(ROOT.iterdir())),
                "Refusing to cover existing data")
        ROOT.mkdir(exist_ok=True, parents=True)
        path = device(config)
        require(uuid(path) == config["pv"], "Wrong Hearth physical volume")
        run("vgchange", "-ay", "hearth")
        require(uuid(LV) == config["uuid"], "Wrong Hearth logical volume")
        run("mount", "-t", "ext4", "-o", "nodev,nosuid", LV, ROOT)
    verify(config)


def save_config(config):
    temp = CONFIG.with_suffix(".tmp")
    temp.write_text(json.dumps(config))
    temp.replace(CONFIG)


def grow(config, source):
    """Expand from the outside in. Each step is safe to repeat after interruption."""
    verify(config)
    attached = "device" in config
    if attached:
        require(config["device"] == source, "Cannot change data device")
        capacity = int(run("blockdev", "--getsize64", source))
        old = config["capacity"]
    else:
        require(source.isdecimal() and 1 <= int(source) <= 65536, "Invalid volume size")
        capacity = int(source) * GIB
        old = config.get("bytes", config["size"] * GIB)
    require(capacity >= old, "Cannot shrink data volume")
    if capacity == old:
        return
    require("backup" not in run("lvs", "--noheadings", "-o", "lv_name", "hearth").split(),
            "Retry growth after backup")
    path = device(config)
    require(uuid(path) == config["pv"], "Wrong Hearth physical volume")
    if not attached:
        with IMAGE.open("r+b") as image:
            length = capacity * 5 // 4 + 16 * 1024**2
            require(os.fstat(image.fileno()).st_size <= length, "Refusing to shrink backing file")
            image.truncate(length)
            os.fsync(image.fileno())
        run("losetup", "--set-capacity", path)
    run("pvresize", path)
    if attached:
        extents = int(run("vgs", "--noheadings", "-o", "vg_extent_count", "hearth")) * 4 // 5
        extent = int(run("vgs", "--noheadings", "--units", "b", "--nosuffix", "-o", "vg_extent_size", "hearth"))
        target = extents * extent
        config["capacity"] = capacity
    else:
        target = capacity
        config["size"] = int(source)
        config.pop("bytes", None)
    current = int(run("blockdev", "--getsize64", LV))
    require(current <= target, "Refusing to shrink logical volume")
    if current < target:
        run("lvextend", "-L", str(target) + "B", LV)
    run("resize2fs", LV)
    save_config(config)


def initialize(source, restore=None):
    config = {"device": source} if source.startswith("/dev/") else {"size": int(source)}
    if CONFIG.exists():
        saved = json.loads(CONFIG.read_text())
        require(not restore and config.items() <= saved.items(), "Volume change requires explicit recovery")
        mount(saved)
        return
    require(not ROOT.is_symlink() and (not ROOT.exists() or not any(ROOT.iterdir())), "Occupied mount path")
    require("hearth" not in run("vgs", "--noheadings", "-o", "vg_name").split(), "Existing Hearth VG")
    if restore:
        config["bytes"] = int(run("blockdev", "--getsize64", restore))
    if "size" in config:
        IMAGE.parent.mkdir(parents=True, exist_ok=True)
        with IMAGE.open("xb") as image:
            os.fchmod(image.fileno(), 0o600)
            # Extra 25% plus metadata. The configured size is usable LV capacity.
            image.truncate(config.get("bytes", config["size"] * GIB) * 5 // 4 + 16 * 1024**2)
    path = device(config)
    require(not run("wipefs", "--noheadings", "--output", "TYPE", path)
            and run("lsblk", "-nr", "-o", "NAME", path).count("\n") == 0
            and not run("lsblk", "-nr", "-o", "MOUNTPOINTS", path),
            "Refusing to initialize occupied device")
    run("pvcreate", path)
    run("vgcreate", "hearth", path)
    size = ["-L", str(config["size"]) + "G"] if "size" in config else ["-l", "80%VG"]
    if restore:
        size = ["-L", str(config["bytes"]) + "B"]
    run("lvcreate", "-n", "data", *size, "hearth")
    if restore:
        require(int(run("blockdev", "--getsize64", restore)) == int(run("blockdev", "--getsize64", LV)),
                "Restore image size mismatch")
        run("dd", "if=" + restore, "of=" + LV, "bs=4M", "iflag=nocache", "conv=fsync")
    else:
        run("mkfs.ext4", "-q", LV)
    config.update(uuid=uuid(LV), pv=uuid(path))
    CONFIG.parent.mkdir(parents=True, exist_ok=True)
    if "device" in config:
        config["capacity"] = int(run("blockdev", "--getsize64", path))
    save_config(config)
    mount(config)


def finish_release(name, fingerprint):
    base = ROOT / "deployments" / name
    release = base / "releases" / fingerprint
    def marker(path):
        return path.with_name("." + path.name + ".built")
    require(marker(release).is_file(), "Missing completed release")

    def point(link, target):
        pending = base / ".next"
        pending.unlink(missing_ok=True)
        pending.symlink_to(target)
        pending.replace(link)

    current = base / "current"
    previous = base / "previous"
    target = release.relative_to(base)
    # A failed build or a restart of the same release must not displace the fallback.
    if current.is_symlink() and current.readlink() != target:
        point(previous, current.readlink())
    point(current, target)
    fallback = base / previous.readlink() if previous.is_symlink() else None
    for old in release.parent.iterdir():
        if old in (release, fallback) or old.is_symlink() or len(old.name) != 64:
            continue
        if old.is_dir() and marker(old).is_file():
            marker(old).unlink()
            shutil.rmtree(old)


def isolation(pid, user, path):
    uid = pwd.getpwnam(user).pw_uid
    require(Path("/proc", pid).stat().st_uid == uid, "Wrong application identity")
    directory = Path(path)
    require(not directory.is_symlink() and directory.stat().st_uid == uid and
            stat.S_IMODE(directory.stat().st_mode) == 0o700, "Unexpected application directory permissions")
    for target, expected in [(path, "rw"), ("/etc", "ro"), ("/usr", "ro"),
                             ("/srv/hearth/deployments", "ro"), ("/srv/hearth/applications", "ro")]:
        options = run("nsenter", "-t", pid, "-m", "findmnt", "-n", "-o", "OPTIONS", "-T", target)
        require(expected in options.split(","), f"Expected {expected} for {target}")


if __name__ == "__main__":
    command, *args = sys.argv[1:]
    if command == "init":
        initialize(*args)
    elif command == "mount":
        mount(json.loads(CONFIG.read_text()))
    elif command == "grow":
        grow(json.loads(CONFIG.read_text()), *args)
    elif command == "verify":
        saved = json.loads(CONFIG.read_text())
        verify(saved)
        require(not args or args == [str(saved.get("device", saved.get("size")))], "Storage change requires recovery")
    elif command == "isolation":
        isolation(*args)
    elif command == "activate":
        verify(json.loads(CONFIG.read_text()))
        finish_release(*args)
    else:
        raise SystemExit("Unknown volume operation")
