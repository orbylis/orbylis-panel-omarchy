# SPDX-License-Identifier: GPL-3.0-or-later
"""The store against local git repositories and a local catalog."""

import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from importlib.machinery import SourceFileLoader
from importlib.util import module_from_spec, spec_from_loader
from pathlib import Path

loader = SourceFileLoader("store", str(Path(__file__).parent.parent / "store" / "omarchy"))
store = module_from_spec(spec_from_loader("store", loader))
loader.exec_module(store)
store.supervised = lambda: False


def git(repo, *args):
    return subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@t", "-C", str(repo), *args],
                          check=True, capture_output=True, text=True).stdout.strip()


class StoreTest(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.root)
        scanner = self.root / "scan"
        # Proposes network for a plugin that has a file named "curl"
        scanner.write_text('#!/bin/sh\nif [ -e "$2/curl" ]; then echo \'{"network": true}\'; else echo "{}"; fi\n')
        scanner.chmod(0o755)
        self.repo = self.root / "repo"
        self.repo.mkdir()
        git(self.repo, "init", "-q")
        git(self.repo, "config", "uploadpack.allowAnySHA1InWant", "true")
        self.first = self.commit({"manifest.json": json.dumps(
            {"id": "a.b", "name": "AB", "entryPoints": {"barWidget": "W.qml"}}), "W.qml": "one"})
        catalog = self.root / "catalog.json"
        catalog.write_text(json.dumps({"plugins": [
            {"id": "a.b", "repo": f"file://{self.repo}", "installAvailable": True,
             "verificationCommit": self.first},
            {"id": "no.install", "repo": "x", "installAvailable": False},
            {"id": "a.bar", "repo": "x", "installAvailable": True, "kind": "Bar"},
        ]}))
        os.environ.update(XDG_CONFIG_HOME=str(self.root / "config"), XDG_CACHE_HOME=str(self.root / "cache"),
                          ORBYLIS_PLUGIN_CATALOG=catalog.as_uri(), ORBYLIS_PLUGIN_STATS=(self.root / "no").as_uri(),
                          ORBYLIS_PLUGIN_SCANNER=str(scanner), ORBYLIS_PLUGIN_ALLOW_FILE="1")

    def commit(self, files):
        for name, text in files.items():
            (self.repo / name).write_text(text)
        git(self.repo, "add", "-A")
        git(self.repo, "commit", "-qm", "c")
        return git(self.repo, "rev-parse", "HEAD")

    def widget(self):
        return (store.plugins_dir() / "a.b" / "W.qml").read_text()

    def test_catalog_leaves_out_what_cannot_be_installed(self):
        self.assertEqual([entry["id"] for entry in store.catalog()], ["a.b"])

    def test_add_takes_the_listed_commit_and_remove_undoes_it(self):
        self.commit({"W.qml": "newer"})
        self.assertEqual(store.add("a.b"), "a.b")
        self.assertEqual(self.widget(), "one")
        self.assertFalse((store.plugins_dir() / "a.b" / ".git").exists())
        item = store.installed()[0]
        self.assertTrue(item["enabled"] and item["verified"])
        store.remove("a.b")
        self.assertEqual(store.installed(), [])
        self.assertFalse(store.is_enabled(store.load_shell(), "a.b"))

    def test_update_takes_the_newest_commit(self):
        store.add("a.b")
        self.assertEqual(store.update("a.b"), "current")
        self.commit({"W.qml": "two"})
        self.assertEqual(store.update("a.b"), "updated")
        self.assertEqual(self.widget(), "two")
        self.assertFalse(store.installed()[0]["verified"])

    def test_settings_and_order(self):
        store.add("a.b")
        (store.plugins_dir() / "c.d").mkdir()
        shell = store.load_shell()
        shell["bar"]["layout"]["right"] += [{"id": "omarchy.clock"}, {"id": "c.d"}]
        store.write_json(store.shell_path(), shell)
        store.configure("a.b", {"refresh": 5})
        store.move("a.b", 1)
        order = [entry["id"] for entry in store.load_shell()["bar"]["layout"]["right"]]
        self.assertEqual(order, ["c.d", "omarchy.clock", "a.b"])
        item = next(i for i in store.installed() if i["id"] == "a.b")
        self.assertEqual(item["settings"], {"refresh": 5})
        self.assertTrue(item["in_bar"])
        with self.assertRaises(store.Failure):
            store.configure("a.b", {"id": "x"})

    def test_check_installs_nothing(self):
        self.assertEqual(store.check("a.b")["name"], "AB")
        self.assertEqual(store.installed(), [])
        store.add("a.b")
        self.commit({"W.qml": "two"})
        self.assertEqual(store.update("a.b", check_only=True), "available")
        self.assertEqual(self.widget(), "one")

    def test_update_that_wants_more_waits_for_approval(self):
        store.add("a.b")
        self.commit({"W.qml": "two", "curl": ""})
        self.assertEqual(store.update("a.b"), "held")
        self.assertEqual(self.widget(), "one")
        self.assertEqual(store.installed()[0]["held"]["more"], {"network": True})
        self.assertEqual(store.update("a.b", approve=True), "updated")
        self.assertTrue(store.installed()[0]["allowed"]["network"])

    def test_broken_update_changes_nothing(self):
        store.add("a.b")
        self.commit({"manifest.json": "{"})
        with self.assertRaises(store.Failure):
            store.update("a.b")
        self.assertEqual(self.widget(), "one")

    def test_refuses_links_out_of_the_folder_and_wrong_ids(self):
        (self.repo / "out").symlink_to("/etc/passwd")
        self.commit({})
        with self.assertRaises(store.Failure):
            store.add(f"file://{self.repo}")
        for bad in ("../x", "omarchy.clock", "a b"):
            with self.assertRaises(store.Failure):
                store.check_id(bad)


if __name__ == "__main__":
    unittest.main()
