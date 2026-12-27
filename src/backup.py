"""One gzip-compressed data LV per backup. Publish its manifest last."""
import base64
import datetime
import fcntl
import gzip
import hashlib
import json
import os
import re
from pathlib import Path
import sys
import time
import uuid
import zlib

from volume import CONFIG, LV, ROOT, require, run, verify

SNAP = "/dev/hearth/backup"
CHUNK = 4 * 1024**2


def client():
    import boto3
    return boto3.client("s3", endpoint_url=os.getenv("HEARTH_S3_ENDPOINT"))


def check_snapshot():
    attr, used = run("lvs", "--noheadings", "-o", "lv_attr,data_percent", SNAP).split()
    require(attr[4] == "a" and float(used) < 100, "Snapshot invalid or full")


def compressed(source, size, digest, check=check_snapshot):
    compressor = zlib.compressobj(1, wbits=31)
    offset = 0
    deadline = 0
    while offset < size:
        if time.monotonic() >= deadline:
            check()
            deadline = time.monotonic() + 2
        data = source.read(min(CHUNK, size - offset))
        require(data, "Short snapshot read")
        digest.update(data)
        os.posix_fadvise(source.fileno(), offset, len(data), os.POSIX_FADV_DONTNEED)
        offset += len(data)
        yield compressor.compress(data)
    yield compressor.flush()
    check()


def upload(s3, bucket, key, chunks, part_size, finish_read=None):
    obj = dict(Bucket=bucket, Key=key)
    upload_id = s3.create_multipart_upload(**obj)["UploadId"]
    parts, buffer, length = [], bytearray(), 0

    def send():
        number = len(parts) + 1
        response = s3.upload_part(**obj, UploadId=upload_id, PartNumber=number,
                                  ContentMD5=base64.b64encode(hashlib.md5(buffer).digest()).decode(),
                                  Body=bytes(buffer))
        parts.append(dict(PartNumber=number, ETag=response["ETag"]))
        buffer.clear()

    try:
        try:
            for chunk in chunks:
                length += len(chunk)
                buffer.extend(chunk)
                if len(buffer) >= part_size:
                    send()
        finally:
            if finish_read:
                finish_read()
        if buffer:
            send()
        s3.complete_multipart_upload(**obj, UploadId=upload_id, MultipartUpload={"Parts": parts})
    except BaseException:
        s3.abort_multipart_upload(**obj, UploadId=upload_id)
        raise
    require(s3.head_object(**obj)["ContentLength"] == length, "Incomplete upload")
    return length


def manifests(s3, bucket, prefix):
    pages = s3.get_paginator("list_objects_v2").paginate(Bucket=bucket, Prefix=prefix)
    return sorted(item["Key"] for page in pages for item in page.get("Contents", [])
                  if re.fullmatch(r"[0-9]{8}T[0-9]{6}Z-[0-9a-f]{32}\.json", item["Key"][len(prefix):]))


def cleanup():
    if "backup" in run("lvs", "--noheadings", "-o", "lv_name", "hearth").split():
        require(run("lvs", "--noheadings", "-o", "origin", SNAP) == "data"
                and "hearth_backup" in run("lvs", "--noheadings", "-o", "lv_tags", SNAP).split(","),
                "Unrecognized backup LV")
        run("lvremove", "-f", SNAP)


def backup(root, bucket, prefix, retain):
    s3 = client()
    stamp = datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    key = prefix + stamp + "-" + uuid.uuid4().hex
    verify(json.loads(CONFIG.read_text()))
    cleanup()
    with (root / "apply.lock").open("a") as lock, (root / "identity.sexp").open() as git:
        fcntl.lockf(lock, fcntl.LOCK_EX)
        fcntl.flock(git, fcntl.LOCK_EX)
        info = json.loads((ROOT / "deployments/active.json").read_text())
        info.update(head=run("git", "-c", "safe.directory=/srv/hearth/repository.git",
                             "--git-dir=/srv/hearth/repository.git", "rev-parse", "refs/heads/main"),
                    format=1, filesystem="ext4", bytes=int(run("blockdev", "--getsize64", LV)),
                    packages=run("dpkg-query", "-W").splitlines())
        run("lvcreate", "-s", "-pr", "--addtag", "hearth_backup", "-n", "backup", "-l", "100%FREE", LV)
    source = None
    released = False

    def release():
        nonlocal released
        if not released:
            if source is not None:
                source.close()
            cleanup()
            released = True

    try:
        check_snapshot()
        digest = hashlib.sha256()
        source = open(SNAP, "rb", buffering=0)
        info["compressed"] = upload(s3, bucket, key + ".gz", compressed(source, info["bytes"], digest),
                                    max(8 * 1024**2, info["bytes"] // 9500), finish_read=release)
        info["sha256"] = digest.hexdigest()
    finally:
        release()
    s3.put_object(Bucket=bucket, Key=key + ".json", Body=json.dumps(info).encode())
    for old in manifests(s3, bucket, prefix)[:-int(retain)]:
        s3.delete_object(Bucket=bucket, Key=old)
        s3.delete_object(Bucket=bucket, Key=old[:-5] + ".gz")


def restore(bucket, prefix, selector, target):
    s3 = client()
    keys = manifests(s3, bucket, prefix)
    require(keys, "No completed backups")
    key = keys[-1] if selector == "latest" else prefix + selector + ".json"
    require(key in keys, "Unknown backup")
    info = json.loads(s3.get_object(Bucket=bucket, Key=key)["Body"].read())
    require(info["format"] == 1 and info["filesystem"] == "ext4" and info["bytes"] > 0, "Invalid manifest")
    response = s3.get_object(Bucket=bucket, Key=key[:-5] + ".gz")
    require(response["ContentLength"] == info["compressed"], "Wrong object length")
    digest = hashlib.sha256()
    with target.open("xb") as image, gzip.GzipFile(fileobj=response["Body"]) as source:
        while chunk := source.read(CHUNK):
            require(image.tell() + len(chunk) <= info["bytes"], "Oversized image")
            digest.update(chunk)
            if chunk.count(0) == len(chunk):
                image.seek(len(chunk), 1)
            else:
                image.write(chunk)
        require(image.tell() == info["bytes"] and digest.hexdigest() == info["sha256"], "Corrupt backup")
        image.truncate()
    return info


if __name__ == "__main__":
    with open("/run/hearth-backup.lock", "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if sys.argv[1:] == ["cleanup"]:
            cleanup()
        else:
            backup(Path(sys.argv[1]), *sys.argv[2:])
