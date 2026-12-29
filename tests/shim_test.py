"""The stand-ins' ways of opening an app, against a broker that only notes what it is asked."""
import json
import os
import shutil
import socket
import subprocess
import tempfile
import threading
import unittest

SHIM = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "shims", "omarchy-shim")


class Launching(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.dir)
        self.asked = []
        self.server = socket.socket(socket.AF_UNIX)
        self.addCleanup(self.server.close)
        self.server.bind(os.path.join(self.dir, "broker.sock"))
        self.server.listen()
        threading.Thread(target=self.serve, daemon=True).start()
        for name in ("omarchy", "omarchy-system-lock", "omarchy-font-set", "omarchy-theme-bg-set", "hyprctl", "gtk-launch", "gio", "uwsm", "uwsm-app", "omarchy-launch-or-focus"):
            os.symlink(SHIM, os.path.join(self.dir, name))

    def serve(self):
        while True:
            try:
                connection, _ = self.server.accept()
            except OSError:
                return
            with connection:
                self.asked.append(json.loads(connection.makefile().readline()))
                found = self.asked[-1].get("pattern") == "open-already"
                connection.sendall(json.dumps({"ok": True, "result": "yes" if found else ""}).encode() + b"\n")

    def run_shim(self, *command):
        environment = dict(os.environ, ORBYLIS_PLUGIN_BROKER=os.path.join(self.dir, "broker.sock"),
                           PATH=self.dir + ":" + os.environ["PATH"])
        return subprocess.run(command, env=environment, capture_output=True, text=True, timeout=20)

    def assert_opens(self, app, action, *command):
        self.asked.clear()
        result = self.run_shim(*command)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual([request for request in self.asked if request["action"] != "focus"], [{"action": "launch", "id": app, "app_action": action}])

    def test_every_way_of_opening_an_app(self):
        self.assert_opens("a.desktop", "", "gtk-launch", "a.desktop")
        self.assert_opens("a", "", "gtk-launch", "--", "a")
        self.assert_opens("a", "new", "gtk-launch", "a", "--action", "new")
        self.assert_opens("a.desktop", "", "uwsm-app", "--", "gtk-launch", "a.desktop")
        self.assert_opens("a.desktop", "", "uwsm", "app", "--", "a.desktop")
        self.assert_opens("a.desktop", "", "gio", "launch", "/usr/share/applications/a.desktop")
        self.assert_opens("a", "", "omarchy-launch-or-focus", "a")
        self.assert_opens("a", "", "omarchy-launch-or-focus", "pattern", "uwsm-app -- gtk-launch a")

    def test_a_window_that_is_there_is_focused_and_nothing_started(self):
        self.assertEqual(self.run_shim("omarchy-launch-or-focus", "open-already", "gtk-launch a").returncode, 0)
        self.assertEqual(self.asked, [{"action": "focus", "pattern": "open-already"}])

    def test_keyboard_layouts_are_asked_for_outside(self):
        for command, what, words in ((("hyprctl", "-j", "devices"), "layouts", []),
                                     (("hyprctl", "switchxkblayout", "k", "1"), "layout-set", ["k", "1"])):
            self.asked.clear()
            result = self.run_shim(*command)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(self.asked, [{"action": "control", "what": what, "args": words}])
        self.asked.clear()
        self.run_shim("hyprctl", "--batch", "switchxkblayout a 0 ; switchxkblayout b 0")
        self.assertEqual([request["args"] for request in self.asked], [["a", "0"], ["b", "0"]])
        self.assertNotEqual(self.run_shim("hyprctl", "--batch", "devices; dispatch x").returncode, 0)

    def test_lock_font_and_wallpaper(self):
        for command, asked in ((("omarchy-system-lock",), {"action": "control", "what": "lock", "args": []}),
                               (("omarchy", "font", "set", "Fira", "Code"),
                                {"action": "control", "what": "font", "args": ["Fira Code"]}),
                               (("omarchy", "theme", "bg", "set", "/a.png"), {"action": "wallpaper", "path": "/a.png"})):
            self.asked.clear()
            result = self.run_shim(*command)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(self.asked, [asked])

    def test_hyprland_settings_that_hold_already_are_accepted(self):
        for lua in ("hl.config({misc={disable_autoreload=true}})", "hl.config({ cursor = { no_warps = false } })",
                    'hl.layer_rule({ match = { namespace = "a" }, no_anim = true, animation = "none" })'):
            result = self.run_shim("hyprctl", "eval", lua)
            self.assertEqual((result.returncode, result.stdout), (0, "ok\n"), lua)
        for lua in ('hl.unbind("ALT + TAB")', "hl.config({misc={disable_autoreload=true}}) o.bind()"):
            self.assertNotEqual(self.run_shim("hyprctl", "eval", lua).returncode, 0, lua)

    def test_no_files_are_handed_to_an_app(self):
        for command in (("gtk-launch", "a", "/etc/passwd"), ("gtk-launch",), ("uwsm-app", "--")):
            self.assertNotEqual(self.run_shim(*command).returncode, 0, command)
        self.assertEqual(self.asked, [])


if __name__ == "__main__":
    unittest.main()
