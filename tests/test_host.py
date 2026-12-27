"""Nonprivileged tests of the embedded host helpers."""
import gzip
import hashlib
import io
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import backup
import offline
import volume


class HostTests(unittest.TestCase):
    def test_stream_and_evict(self):
        data = b"abc" * 100
        with tempfile.TemporaryFile() as source, patch("os.posix_fadvise") as advise, patch.object(backup, "CHUNK", 100):
            source.write(data)
            source.seek(0)
            digest = hashlib.sha256()
            encoded = b"".join(backup.compressed(source, len(data), digest, lambda: None))
            self.assertEqual(gzip.decompress(encoded), data)
            self.assertEqual(digest.digest(), hashlib.sha256(data).digest())
            self.assertEqual(advise.call_count, 3)
            advise.assert_called_with(source.fileno(), 200, 100, os.POSIX_FADV_DONTNEED)
            with self.assertRaises(RuntimeError):
                list(backup.compressed(source, 1, digest, lambda: None))

    @patch("backup.run", return_value="swi-I-s--- 100.00")
    def test_invalid_snapshot(self, run):
        with self.assertRaises(RuntimeError):
            backup.check_snapshot()

    @patch("backup.client")
    def test_failed_multipart(self, client):
        s3 = client()
        s3.upload_part.side_effect = OSError("network")
        with self.assertRaises(OSError):
            backup.upload(s3, "bucket", "test", [b"abc"], 2)
        s3.abort_multipart_upload.assert_called_once()
        s3.complete_multipart_upload.assert_not_called()

    @patch("backup.client")
    def test_snapshot_released_before_final_upload(self, client):
        s3 = client()
        events = []
        s3.upload_part.side_effect = lambda **kw: events.append("part") or {"ETag": "ok"}
        s3.complete_multipart_upload.side_effect = lambda **kw: events.append("complete")
        s3.head_object.return_value = {"ContentLength": 3}
        backup.upload(s3, "bucket", "test", [b"abc"], 10, lambda: events.append("release"))
        self.assertEqual(events, ["release", "part", "complete"])

    @patch("backup.manifests", return_value=["test.json"])
    @patch("backup.client")
    def test_restore_and_corruption(self, client, manifests):
        data = b"hello world"
        blob = gzip.compress(data)
        for valid in (True, False):
            manifest = dict(format=1, filesystem="ext4", bytes=len(data), compressed=len(blob),
                            sha256=hashlib.sha256(data).hexdigest() if valid else "wrong")
            client().get_object.side_effect = [{"Body": io.BytesIO(json.dumps(manifest).encode())},
                                               {"Body": io.BytesIO(blob), "ContentLength": len(blob)}]
            with tempfile.TemporaryDirectory() as tmp:
                target = Path(tmp) / "raw"
                if valid:
                    backup.restore("bucket", "", "latest", target)
                    self.assertEqual(target.read_bytes(), data)
                else:
                    with self.assertRaises(RuntimeError):
                        backup.restore("bucket", "", "latest", target)

    def test_release_retention_is_separate_from_user_files(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(volume, "ROOT", Path(tmp)):
            base = Path(tmp) / "deployments" / "app"
            data = Path(tmp) / "applications" / "app" / "current"
            data.mkdir(parents=True)

            def build(letter):
                release = base / "releases" / (letter * 64)
                release.mkdir(parents=True)
                (release.parent / ("." + release.name + ".built")).touch()
                return release

            first = build("a")
            volume.finish_release("app", first.name)
            self.assertEqual((base / "current").resolve(strict=True), first)
            self.assertFalse((base / "previous").is_symlink())
            second = build("b")
            volume.finish_release("app", second.name)
            failed = build("c")  # Built, but never activated.
            third = build("d")
            volume.finish_release("app", third.name)
            volume.finish_release("app", third.name)  # Restart.
            self.assertTrue(data.is_dir())
            self.assertFalse(first.exists())
            self.assertFalse(failed.exists())
            self.assertEqual((base / "current").resolve(strict=True), third)
            self.assertEqual((base / "previous").resolve(strict=True), second)

    def test_live_install_guard(self):
        inventory = "libdemo installed\nremoved config-files\n"
        for name in ("new", "removed", "libdemo"):
            with self.subTest(package=name), patch("sys.stdin", io.StringIO("/tmp/pkg.deb\n")), patch(
                    "subprocess.check_output", side_effect=[inventory, name + "\n"]):
                if name == "libdemo":
                    with self.assertRaisesRegex(SystemExit, "offline boot"):
                        offline.guard()
                else:
                    offline.guard()

    def test_successful_transaction_uses_only_cached_packages(self):
        with tempfile.TemporaryDirectory() as tmp, patch.multiple(
                offline, TRIGGER=Path(tmp)/"trigger", PLAN=Path(tmp)/"plan", RESULT=Path(tmp)/"result"):
            offline.TRIGGER.symlink_to(offline.STATE)
            offline.PLAN.write_text('[["upgrade"], ["Inst pkg"]]')
            with patch("offline.changes", return_value=["Inst pkg"]), patch("subprocess.run") as run:
                offline.apply()
                run.assert_called_once_with(offline.APT + ["--no-download", "upgrade"], check=True,
                                            env=dict(os.environ, SYSTEMD_OFFLINE="1"))
            self.assertFalse(offline.TRIGGER.is_symlink())
            self.assertFalse(offline.PLAN.exists())
            self.assertEqual(offline.RESULT.read_text(), "success")

    def test_foreign_offline_trigger_is_untouched(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(offline, "TRIGGER", Path(tmp) / "trigger"):
            offline.TRIGGER.symlink_to("/another/updater")
            offline.apply()
            self.assertTrue(offline.TRIGGER.is_symlink())

    def test_changed_transaction_does_not_run(self):
        with tempfile.TemporaryDirectory() as tmp, patch.multiple(
                offline, TRIGGER=Path(tmp)/"trigger", PLAN=Path(tmp)/"plan", RESULT=Path(tmp)/"result"):
            offline.TRIGGER.symlink_to(offline.STATE)
            offline.PLAN.write_text('[["upgrade"], ["old"]]')
            with patch("offline.changes", return_value=["new"]), patch("subprocess.run") as run:
                with self.assertRaises(RuntimeError):
                    offline.apply()
                run.assert_not_called()
            self.assertFalse(offline.TRIGGER.is_symlink())
            self.assertEqual(offline.RESULT.read_text(), "failed")
