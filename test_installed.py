"""Offline smoke tests use only a disposable home and artificial packages."""
import importlib.util
import tempfile
import unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location("installed", Path(__file__).with_name("sync-installed.py"))
sync = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sync)


class PackageTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.addCleanup(setattr, sync, "HOME", sync.HOME)
        sync.HOME = Path(temp.name).resolve()
        self.item = dict(name="demo", platform="A", repo="demo", sub=".", alias=False,
                         protected=False, commit="a"*40)
        self.dst = sync.target(self.item)
        self.src = sync.HOME / "upstream"
        for p, v in [(self.dst,"1.0"), (self.src,"2.0")]:
            p.mkdir(parents=True)
            (p / "SKILL.md").write_text("name: demo\nversion: "+v)
        self.item.update(sync.audit.variant_record(self.dst, self.dst, "demo"))

    def apply(self, dry=False):
        return sync.install(self.item, self.src, self.dst, "b"*40, dry)

    def test_update_and_backup(self):
        self.assertEqual(self.apply(True), "pending")
        self.assertEqual(self.apply(), "updated")
        self.assertEqual(sync.identity(self.dst)[1], (2,0))
        saved = next((self.dst.parent.parent / "skill_backups").iterdir())
        self.assertEqual(sync.identity(saved)[1], (1,0))
        self.assertEqual(self.apply(), "current")

    def test_local_and_protected(self):
        self.item["protected"] = True
        self.assertEqual(self.apply(), "kept")
        self.item["protected"] = False
        (self.dst / "local.txt").write_text("local")
        self.assertEqual(self.apply(), "kept")

    def test_version_and_name(self):
        for text in ("name: demo\nversion: 0.1", "name: other\nversion: 3.0"):
            (self.src / "SKILL.md").write_text(text)
            self.assertEqual(self.apply(), "kept")
        self.item["alias"] = True
        self.assertEqual(self.apply(), "kept")
        self.item["source_name"] = "other"
        self.assertEqual(self.apply(), "updated")
        self.assertEqual(sync.identity(self.dst), ("demo", (3,0)))

    def test_compare_only(self):
        items = [dict(name="demo", platform=k, compare_only=True) for k in "AC"]
        other = sync.target(items[1])
        sync.shutil.copytree(self.dst, other)
        self.assertEqual(sync.compare_local(items)["demo"], "compared")
        (other / "extra").write_text("changed")
        self.assertEqual(sync.compare_local(items)["demo"], "kept")
        self.assertFalse((self.dst / "extra").exists())

    def test_unsafe(self):
        (self.src / ".env").write_text("example")
        with self.assertRaises(Exception):
            self.apply()
        self.item["name"] = "../demo"
        with self.assertRaises(Exception):
            sync.target(self.item)


if __name__ == "__main__":
    unittest.main()
