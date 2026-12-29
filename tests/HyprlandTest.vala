/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

using PanelPlugins;

private Hyprland.Snapshot snapshot (int workspaces, int active) {
    var state = new Hyprland.Snapshot () { n_workspaces = workspaces, active_workspace = active };
    state.monitors.add (new Hyprland.Monitor () { name = "DP-1", width = 1280, height = 800, primary = true });
    state.windows.add (new Hyprland.Window () { uid = 0x2a, title = "A", app_class = "a", focused = true });
    return state;
}

private Json.Node parse (string json) {
    try {
        return Json.from_string (json);
    } catch (Error e) {
        error ("%s", e.message);
    }
}

/* Kept until the program ends: the session connection outlives the test that opened it */
private TestDBus bus;

void main (string[] args) {
    // For the desktop the server asks; the build has no bus of its own
    bus = new TestDBus (NONE);
    bus.up ();
    Test.init (ref args);

    // A layout changed by the indicator or a shortcut reaches a plugin that may change settings
    Test.add_func ("/hyprland/layout-events", () => {
        var dir = "";
        try {
            dir = DirUtils.make_tmp ("hypr-XXXXXX");
        } catch (Error e) {
            error ("%s", e.message);
        }

        var server = new HyprlandServer (new Desktop (), true);
        var loop = new MainLoop ();
        var lines = new GenericArray<string> ();
        server.start.begin (dir, (obj, result) => {
            try {
                server.start.end (result);
                var link = new SocketClient ().connect (new UnixSocketAddress (dir + "/.socket2.sock"));
                var input = new DataInputStream (link.input_stream);
                // Once the connection has been taken
                Timeout.add (200, () => {
                    var settings = new Settings ("org.gnome.desktop.input-sources");
                    settings.set_uint ("current", settings.get_uint ("current") + 1);
                    settings.set_value ("sources", new Variant.parsed ("[('xkb', 'fr')]"));
                    return Source.REMOVE;
                });
                input.read_line_async.begin (Priority.DEFAULT, null, (o, first) => {
                    try {
                        lines.add (input.read_line_async.end (first));
                        lines.add (input.read_line ());
                    } catch (Error e) {
                        error ("%s", e.message);
                    }
                    loop.quit ();
                });
            } catch (Error e) {
                error ("%s", e.message);
            }
        });
        var limit = Timeout.add_seconds (10, () => { error ("no event"); });
        loop.run ();
        Source.remove (limit);
        server.stop ();
        assert (lines[0] == "activelayout>>orbylis-keyboard,");
        assert (lines[1] == "configreloaded>>");
    });

    Test.add_func ("/hyprland/close", () => {
        var state = snapshot (1, 0);
        var action = Hyprland.dispatch (state, "closewindow address:0x2a");
        assert (action.kind == Hyprland.ActionKind.CLOSE_WINDOW && action.uid == 0x2a);
        assert (Hyprland.dispatch (state, "closewindow address:0x99") == null);
        new Desktop ().perform (action);
    });

    Test.add_func ("/hyprland/queries", () => {
        var state = snapshot (2, 1);
        var client = parse (Hyprland.query (state, "clients")).get_array ().get_object_element (0);
        assert (client.get_string_member ("address") == "0x2a");
        assert (client.get_object_member ("workspace").get_int_member ("id") == 1);
        assert (parse (Hyprland.query (state, "workspaces")).get_array ().get_length () == 2);
        assert (parse (Hyprland.query (state, "activeworkspace")).get_object ().get_int_member ("id") == 2);
        var monitor = parse (Hyprland.query (state, "monitors")).get_array ().get_object_element (0);
        assert (monitor.get_string_member ("name") == "DP-1" && monitor.get_boolean_member ("focused"));
        assert (Hyprland.query (state, "getoption general:gaps_out") == null);
    });

    Test.add_func ("/hyprland/dispatch", () => {
        var state = snapshot (3, 1);
        assert (Hyprland.dispatch (state, "workspace 3").workspace == 2);
        assert (Hyprland.dispatch (state, "workspace e-1").workspace == 0);
        assert (Hyprland.dispatch (state, "workspace 9") == null);
        assert (Hyprland.dispatch (state, "focuswindow address:0x2a").uid == 0x2a);
        assert (Hyprland.dispatch (state, "focuswindow address:0x2b") == null);
        assert (Hyprland.dispatch (state, "movetoworkspace 2").uid == 0x2a);
        assert (Hyprland.dispatch (state, "exec rm -rf ~") == null);
    });

    Test.add_func ("/hyprland/events", () => {
        var before = snapshot (1, 0);
        var after = snapshot (2, 1);
        after.windows[0].title = "B\nworkspacev2>>9,9";
        after.windows[0].workspace = 1;
        var events = Hyprland.events (before, after);
        assert (events.length == 4);
        assert (events[0] == "createworkspacev2>>2,2");
        assert (events[1] == "movewindowv2>>2a,2,2");
        assert (events[2] == "windowtitlev2>>2a,B workspacev2>>9,9");
        assert (events[3] == "workspacev2>>2,2");
        assert (Hyprland.events (after, after).length == 0);
    });

    Test.run ();
}
