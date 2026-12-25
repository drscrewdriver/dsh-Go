"""Release cleanup must never widen the deletion scope on missing data."""
import json
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "services/share-worker/scripts"))
import retain_android as r

sys.path.pop(0)


class RetentionTest(unittest.TestCase):
    def setUp(self):
        self.files = {}
        self.archives = {}
        self.deleted = []
        self.live = {"version": "2.11.0+42", "assets": {"arm64": {
            "name": "dsh-go-2.11.0-arm64.apk", "size": 5}}}
        for v in ["2.9.0", "2.10.0", "2.11.0", "2.12.0"]:
            name = f"dsh-go-{v}-arm64.apk"
            self.files[f"download/{v}/{name}"] = b"bytes"
            self.files[f"download/{v}/SHA256SUMS"] = ("a"*64 + "  " + name).encode()
            self.archives[("v" + v, name)] = (5, "sha256:" + "a"*64)

    def request(self, path, method="GET"):
        if method == "DELETE":
            self.deleted.append(path[1:])
            return b""
        if path == "/update.json":
            return json.dumps(self.live)
        if path.startswith("?"):
            return json.dumps({"success": True, "result": [
                {"key": k, "size": len(v), "etag": k} for k, v in self.files.items()]})
        return self.files[path[1:]]

    def test_rollback_future_and_live_delta_are_kept(self):
        patch = "dsh-go-2.11.0-from-2.9.0-arm64.dshdelta"
        self.files["download/2.11.0/" + patch] = b"delta"
        self.live["patches"] = {"arm64": [{"name": patch, "size": 5}]}
        old = "download/2.9.0/dsh-go-2.9.0-arm64.apk"
        self.assertEqual(r.retain(self.request, "download", "2.11.0+42", self.archives), [old])
        self.assertEqual(self.deleted, [])
        r.retain(self.request, "download", "2.11.0+42", self.archives, True)
        self.assertEqual(self.deleted, [old])
        del self.files[old]
        self.assertEqual(r.retain(self.request, "download", "2.11.0+42", self.archives), [])

    def test_unverified_archives_are_kept(self):
        for entry in [None, (4, "sha256:" + "a"*64), (5, "sha256:" + "b"*64)]:
            self.archives[("v2.9.0", "dsh-go-2.9.0-arm64.apk")] = entry
            r.retain(self.request, "download", "2.11.0+42", self.archives, True)
        self.assertEqual(self.deleted, [])

    def test_changed_release_stops_before_delete(self):
        def racing(path, method="GET"):
            data = self.request(path, method)
            if path == "/update.json":
                self.live["version"] = "2.9.0+1"
            return data
        with self.assertRaises(ValueError):
            r.retain(racing, "download", "2.11.0+42", self.archives, True)
        self.assertEqual(self.deleted, [])

    def test_only_matching_channel_and_release_names(self):
        for channel in ["beta", "run"]:
            suffix = "-run.1" if channel == "run" else ""
            product = "dsh-run" if suffix else "dsh-go"
            old, previous, current = [v + suffix for v in ["1.0.0", "1.1.0", "1.2.0"]]
            apk = f"{product}-{current}-arm64.apk"
            live = {"version": current, "assets": {"arm64": {"name": apk, "size": 5}}}
            prefix = f"{channel}/{old}/"
            targets = [prefix + f"{product}-{old}-arm64.apk",
                       prefix + f"{product}-{old}-from-0.9.0{suffix}-arm64.dshdelta"]
            keys = targets + [
                f"{channel}/{current}/{apk}", f"{channel}/{previous}/{product}-{previous}-arm64.apk",
                prefix + apk, prefix + "update.json", prefix + "desktop.exe", prefix + "other.apk",
                "keep/" + targets[0], "workshop/" + targets[0], "market/index.json"]
            items = {key: {"size": 5} for key in keys}
            self.assertEqual(r.candidates(channel, live, items), {old: targets})
            del items[f"{channel}/{current}/{apk}"]
            with self.assertRaises(KeyError):
                r.candidates(channel, live, items)
