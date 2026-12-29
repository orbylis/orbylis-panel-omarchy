/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

using PanelPlugins;

private Permissions load (string json) throws Error {
    var path = Path.build_filename (DirUtils.make_tmp ("permissions-XXXXXX"), "p.json");
    FileUtils.set_contents (path, json);
    return Permissions.load (path);
}

private bool has_bind (GenericArray<string> args, string kind, string source) {
    for (uint i = 0; i + 1 < args.length; i++) {
        if (args[i] == kind && args[i + 1] == source) {
            return true;
        }
    }
    return false;
}

private GenericArray<string> arguments (Permissions permissions) {
    var paths = new Sandbox.Paths () {
        home = "/home/u", runtime_dir = "/run/user/1", plugin_dir = "/home/u/.config/omarchy/plugins/a",
        state_dir = "/home/u/.local/state/orbylis-panel-plugins/a", omarchy_path = "/usr/share/o",
        theme_dir = "/run/user/1/theme"
    };
    return Sandbox.arguments (paths, permissions, "a");
}

private bool has (GenericArray<string> args, string arg) {
    for (uint i = 0; i < args.length; i++) {
        if (args[i] == arg) {
            return true;
        }
    }
    return false;
}

void main (string[] args) {
    Test.init (ref args);

    Test.add_func ("/scan/clipboard", () => {
        try {
            var dir = DirUtils.make_tmp ("scan-XXXXXX");
            var file = Path.build_filename (dir, "Widget.qml");
            FileUtils.set_contents (file, "Quickshell.clipboardText = token; exec([\"wl-copy\", token])");
            assert ("\"clipboard\" : false" in Scan.propose (dir));
            FileUtils.set_contents (file, "var text = Quickshell.clipboardText");
            assert ("\"clipboard\" : true" in Scan.propose (dir));
        } catch (Error e) {
            assert_not_reached ();
        }
    });

    Test.add_func ("/sandbox/nothing-allowed-by-default", () => {
        var sandbox = arguments (Permissions.load ("/nonexistent"));
        assert (has (sandbox, "--unshare-all") && !has (sandbox, "--share-net"));
        assert (!has_bind (sandbox, "--ro-bind", "/proc"));
        assert (has_bind (sandbox, "--bind", "/home/u/.local/state/orbylis-panel-plugins/a"));
        assert (!has_bind (sandbox, "--bind", "/home/u") && !has_bind (sandbox, "--ro-bind", "/home/u"));
        assert (!has (sandbox, "--new-session")); // added for the host only
    });

    Test.add_func ("/sandbox/private-folders", () => {
        foreach (unowned var folder in new string[] { ".ssh", ".ssh/id_rsa", ".local/share", ".local/state", ".config", ".local",
                                                      ".local/share/keyrings", ".local/state/omarchy/current", ".var/app" }) {
            assert (Permissions.is_private (folder));
        }
        assert (!Permissions.is_private (".local/share/mise"));
        assert (!Permissions.is_private (".config/hypr"));
        assert (!Permissions.is_private ("Downloads"));
    });

    Test.add_func ("/sandbox/scan-folders", () => {
        try {
            var dir = DirUtils.make_tmp ("scan-XXXXXX");
            FileUtils.set_contents (Path.build_filename (dir, "Widget.qml"),
                "// reads ~/.ssh/id_rsa\n# ~/Secret\nrun(\"cat ~/.local/share/mise/x ~/.local/share ~/.ssh/key ~/Downloads\")\n");
            var found = Scan.propose (dir);
            assert ("~/.local/share/mise\"" in found);
            assert ("~/Downloads\"" in found);
            assert (!("ssh" in found) && !("Secret" in found));
        } catch (Error e) {
            Test.fail_printf ("%s", e.message);
        }
    });

    Test.add_func ("/sandbox/folders", () => {
        assert (Permissions.relative_folder ("~/a/./b/") == "a/b");
        assert (Permissions.relative_folder ("~/") == null);
        assert (Permissions.relative_folder ("/etc") == null);
        assert (Permissions.relative_folder ("~/a/../..") == null);
        assert (Permissions.may_write ("Documents/notes"));
        assert (Permissions.may_write (".cache/thing"));
        foreach (unowned var path in new string[] { ".bashrc", ".config/autostart", ".config/omarchy/plugins",
                                                    ".local/share/applications", ".ssh" }) {
            assert (!Permissions.may_write (path));
        }
    });

    Test.add_func ("/sandbox/dbus-names", () => {
        assert (Permissions.is_allowed_name ("org.bluez"));
        assert (Permissions.is_allowed_name ("org.mpris.MediaPlayer2.*"));
        foreach (unowned var name in new string[] { "org.freedesktop.systemd1", "org.orbylis.PanelPlugins",
                                                    "org.*", "*", ":1.2", "org.freedesktop.Flatpak" }) {
            assert (!Permissions.is_allowed_name (name));
        }
    });

    Test.add_func ("/sandbox/permissions-file", () => {
        try {
            Test.expect_message (null, LogLevelFlags.LEVEL_WARNING, "*Not allowing the folder*");
            var permissions = load ("""{"network":true,"full_access":"yes","folders":[
                {"path":"~/.claude"}, {"path":"~/.ssh","write":true}, 3]}""");
            Test.assert_expected_messages ();
            assert (permissions.network && !permissions.full_access);
            assert (permissions.folders.length == 1);
            var sandbox = arguments (permissions);
            assert (has (sandbox, "--share-net"));
            assert (has_bind (sandbox, "--ro-bind-try", "/home/u/.claude"));
        } catch (Error e) {
            Test.fail_printf ("%s", e.message);
        }
    });

    Test.add_func ("/sandbox/scan", () => {
        try {
            var dir = DirUtils.make_tmp ("scan-XXXXXX");
            FileUtils.set_contents (Path.build_filename (dir, "Widget.qml"),
                                    "import Quickshell.Bluetooth\nrun(\"curl ~/.claude/x\")\n");
            var found = Scan.propose (dir);
            assert ("org.bluez" in found && "~/.claude/x" in found);
            var parser = new Json.Parser ();
            parser.load_from_data (found);
            assert (parser.get_root ().get_object ().get_boolean_member ("network"));
            assert (!parser.get_root ().get_object ().get_boolean_member ("windows"));
        } catch (Error e) {
            Test.fail_printf ("%s", e.message);
        }
    });

    Test.add_func ("/sandbox/apps", () => {
        var none = arguments (Permissions.load ("/nonexistent"));
        assert (!has (none, "XDG_DATA_DIRS") && !has_bind (none, "--ro-bind-try", "/var/lib/flatpak"));
        try {
            var sandbox = arguments (load ("{\"apps\":true,\"controls\":true}"));
            assert (has (sandbox, "XDG_DATA_DIRS"));
            assert (has_bind (sandbox, "--ro-bind-try", "/var/lib/flatpak"));
            assert (has_bind (sandbox, "--ro-bind-try", "/home/u/.local/share/applications"));
        } catch (Error e) {
            Test.fail_printf ("%s", e.message);
        }
    });

    // The file behind a path in the sandbox, for the editor
    Test.add_func ("/sandbox/host-path", () => {
        try {
            var root = DirUtils.make_tmp ("paths-XXXXXX");
            var paths = new Sandbox.Paths () {
                home = root + "/home", plugin_dir = root + "/home/plugin", state_dir = root + "/state"
            };
            foreach (unowned var dir in new string[] { paths.home + "/Documents", paths.plugin_dir, paths.state_dir }) {
                DirUtils.create_with_parents (dir, 0700);
            }
            FileUtils.set_contents (paths.state_dir + "/own", "");
            FileUtils.set_contents (paths.plugin_dir + "/code", "");
            FileUtils.set_contents (paths.home + "/Documents/note", "");
            FileUtils.set_contents (paths.home + "/secret", "");
            FileUtils.symlink (paths.home + "/secret", paths.state_dir + "/link");
            var granted = load ("{\"folders\":[{\"path\":\"~/Documents\"}]}");

            assert_cmpstr (Sandbox.host_path (paths, granted, paths.home + "/own"), EQ, paths.state_dir + "/own");
            assert_cmpstr (Sandbox.host_path (paths, granted, paths.plugin_dir + "/code"), EQ, paths.plugin_dir + "/code");
            assert_cmpstr (Sandbox.host_path (paths, granted, paths.home + "/Documents/note"), EQ,
                           paths.home + "/Documents/note");
            foreach (unowned var path in new string[] { paths.home + "/secret", paths.home + "/link",
                                                        paths.home + "/../home/secret", "/etc/passwd", "own" }) {
                assert_null (Sandbox.host_path (paths, granted, path));
            }
        } catch (Error e) {
            Test.fail_printf ("%s", e.message);
        }
    });

    Test.add_func ("/scan/controls-and-apps", () => {
        try {
            var dir = DirUtils.make_tmp ("scan-XXXXXX");
            var file = Path.build_filename (dir, "Widget.qml");
            FileUtils.set_contents (file, "run(\"omarchy-toggle-nightlight\"); DesktopEntries.byId(x)");
            var found = Scan.propose (dir);
            assert ("\"controls\" : true" in found && "\"apps\" : true" in found);
            FileUtils.set_contents (file, "exec([\"uwsm-app\", \"--\", \"gtk-launch\", id])");
            assert ("\"apps\" : true" in Scan.propose (dir));
            FileUtils.set_contents (file, "Item {}");
            found = Scan.propose (dir);
            assert ("\"controls\" : false" in found && "\"apps\" : false" in found);
        } catch (Error e) {
            Test.fail_printf ("%s", e.message);
        }
    });

    Test.add_func ("/theme/colors", () => {
        assert ("mode = \"dark\"\n" in Theme.colors (true, "#123456"));
        assert ("accent = \"#123456\"\n" in Theme.colors (false, "#123456"));

        // Glass is asked for only under Stained Glass without high contrast, and the rest of the look is the same
        assert_false ("[glass]" in Theme.shell ("watson"));
        assert_true ("[glass]\nalpha = 0.75\n" in Theme.shell ("stained-glass"));
        assert_true (Theme.shell ("stained-glass").has_prefix (Theme.shell ("watson")));
        assert_cmpstr (Theme.shell ("stained-glass", false, true), EQ, Theme.shell ("watson"));
    });

    // Tokyo's palette, corners and accents; a theme this does not know looks like Watson
    Test.add_func ("/theme/tokyo", () => {
        var night = Theme.colors (true, "#3689e6", "tokyo");
        assert_true ("accent = \"#7aa2f7\"\n" in night);
        assert_true ("background = \"#222436\"\nforeground = \"#c0caf5\"\n" in night);
        var day = Theme.colors (false, "#a56de2", "tokyo");
        assert_true ("accent = \"#7847bd\"\n" in day);
        assert_true ("background = \"#ececf1\"\nforeground = \"#343b58\"\n" in day);

        var shell = Theme.shell ("tokyo", true);
        assert_true ("[square]\ncorners = true\n" in shell);
        assert_true ("background = \"#16161e\"" in shell);
        assert_true ("line = \"#3b4261\"" in shell);
        assert_true ("on-accent = \"#16161e\"" in shell);
        assert_false ("[glass]" in shell);
        /* The controls' states are Omarchy's: the text color as a wash and a line, and no accent */
        assert_true ("normal-color = \"#a9b1d6\"\n" in shell);
        assert_true ("normal-border-alpha = 0.4\n" in shell);
        assert_true ("focus-border-alpha = 0.25\n" in shell);
        assert_true ("selected-fill-alpha = 0.18\nselected-border-width = 0\n" in shell);
        assert_true ("normal-border-alpha = 1\n" in Theme.shell ("tokyo", true, true));
        assert_true ("line = \"#a8aecb\"" in Theme.shell ("tokyo", false));

        // High contrast: the same shape with stronger text and lines
        assert_true ("line = \"#a9b1d6\"" in Theme.shell ("tokyo", true, true));
        assert_true ("line = \"#4c5478\"" in Theme.shell ("tokyo", false, true));
        assert_true ("foreground = \"#ffffff\"" in Theme.colors (true, "#3689e6", "tokyo", true));
        assert_true ("foreground = \"#000000\"" in Theme.colors (false, "#3689e6", "tokyo", true));

        // The portal's colors are rounded, so the nearest accent counts
        string[] sent = { "#ec5252", "#ffa154", "#f9c440", "#68b723", "#28bca3", "#3689e6", "#a56de2", "#de3e80",
                          "#8a715e", "#667885", "#e7c591" };
        string[] by_night = { "#f7768e", "#ff9e64", "#e0af68", "#9ece6a", "#73daca", "#7aa2f7", "#bb9af7", "#ff75a0",
                              "#c0a18a", "#8a91b8", "#cfb99a" };
        for (var i = 0; i < sent.length; i++) {
            assert_cmpstr (Theme.tokyo_accent (true, sent[i]), EQ, by_night[i]);
        }

        assert_cmpstr (Theme.colors (true, "#123456", "other"), EQ, Theme.colors (true, "#123456"));
        assert_cmpstr (Theme.shell ("other"), EQ, Theme.shell ("watson"));
    });

    Test.run ();
}
