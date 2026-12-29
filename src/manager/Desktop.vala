/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/** gala's windows and workspaces, and mutter's monitors, kept current for the plugins that may see them. */
public class PanelPlugins.Desktop : Object {
    public Hyprland.Snapshot state { get; private set; default = new Hyprland.Snapshot (); }
    public signal void events (string[] lines);

    private const string GALA = "org.orbylis.gala.DesktopIntegration";
    private const string GALA_PATH = "/org/orbylis/gala/DesktopIntegration";

    private DBusConnection? bus;
    private uint refresh_id = 0;
    private bool started = false;

    /** Only called once a plugin that may see windows is there */
    public async void start () {
        if (started) {
            return;
        }
        started = true;

        try {
            bus = yield Bus.get (BusType.SESSION);
        } catch (Error e) {
            warning ("No session bus: %s", e.message);
            return;
        }

        foreach (unowned var signal_name in new string[] { "WindowsChanged", "ActiveWorkspaceChanged" }) {
            bus.signal_subscribe (null, GALA, signal_name, GALA_PATH, null, NONE, () => queue_refresh ());
        }
        // Titles and focus have no signal of their own
        Timeout.add_seconds (2, () => {
            queue_refresh ();
            return Source.CONTINUE;
        });
        yield refresh ();
    }

    public void perform (Hyprland.Action action) {
        if (bus == null) {
            return;
        }

        string method;
        Variant parameters;
        switch (action.kind) {
            case ACTIVATE_WORKSPACE:
                method = "ActivateWorkspace";
                parameters = new Variant ("(i)", action.workspace);
                break;
            case FOCUS_WINDOW:
                method = "FocusWindow";
                parameters = new Variant ("(t)", action.uid);
                break;
            case CLOSE_WINDOW:
                method = "CloseWindow";
                parameters = new Variant ("(t)", action.uid);
                break;
            case MOVE_WINDOW:
                method = "MoveWindowToWorkspace";
                parameters = new Variant ("(ti)", action.uid, action.workspace);
                break;
            default:
                return;
        }

        bus.call.begin (GALA, GALA_PATH, GALA, method, parameters, null, NONE, -1, null, (obj, result) => {
            try {
                bus.call.end (result);
            } catch (Error e) {
                warning ("%s: %s", method, e.message);
            }
        });
    }

    private void queue_refresh () {
        if (refresh_id == 0) {
            refresh_id = Timeout.add (100, () => {
                refresh_id = 0;
                refresh.begin ();
                return Source.REMOVE;
            });
        }
    }

    private async Variant call (string name, string path, string iface, string method) throws Error {
        return yield bus.call (name, path, iface, method, null, null, NONE, 5000);
    }

    private async void refresh () {
        var next = new Hyprland.Snapshot ();
        try {
            next.n_workspaces = (yield call (GALA, GALA_PATH, GALA, "GetNWorkspaces")).get_child_value (0).get_int32 ();
            next.active_workspace = (yield call (GALA, GALA_PATH, GALA, "GetActiveWorkspace")).get_child_value (0).get_int32 ();

            var windows = (yield call (GALA, GALA_PATH, GALA, "GetWindows")).get_child_value (0);
            for (size_t i = 0; i < windows.n_children (); i++) {
                var entry = windows.get_child_value (i);
                var properties = new VariantDict (entry.get_child_value (1));
                var window = new Hyprland.Window () { uid = entry.get_child_value (0).get_uint64 () };
                properties.lookup ("title", "s", out window.title);
                properties.lookup ("wm-class", "s", out window.app_class);
                properties.lookup ("workspace-index", "i", out window.workspace);
                properties.lookup ("has-focus", "b", out window.focused);
                properties.lookup ("is-hidden", "b", out window.hidden);
                properties.lookup ("width", "u", out window.width);
                properties.lookup ("height", "u", out window.height);
                window.title = window.title ?? "";
                window.app_class = window.app_class ?? "";
                next.windows.add (window);
            }

            yield read_monitors (next);
        } catch (Error e) {
            debug ("Could not read the desktop: %s", e.message);
            return;
        }

        var lines = Hyprland.events (state, next);
        state = next;
        if (lines.length > 0) {
            events (lines);
        }
    }

    private async void read_monitors (Hyprland.Snapshot next) throws Error {
        var reply = yield call ("org.gnome.Mutter.DisplayConfig", "/org/gnome/Mutter/DisplayConfig",
                                "org.gnome.Mutter.DisplayConfig", "GetCurrentState");
        var physical = reply.get_child_value (1);
        var logical = reply.get_child_value (2);

        for (size_t i = 0; i < logical.n_children (); i++) {
            var item = logical.get_child_value (i);
            var monitor = new Hyprland.Monitor () {
                x = item.get_child_value (0).get_int32 (),
                y = item.get_child_value (1).get_int32 (),
                scale = item.get_child_value (2).get_double (),
                primary = item.get_child_value (4).get_boolean ()
            };
            var connector = item.get_child_value (5).get_child_value (0).get_child_value (0).get_string ();
            monitor.name = connector;

            for (size_t j = 0; j < physical.n_children (); j++) {
                var candidate = physical.get_child_value (j);
                if (candidate.get_child_value (0).get_child_value (0).get_string () != connector) {
                    continue;
                }

                var modes = candidate.get_child_value (1);
                for (size_t k = 0; k < modes.n_children (); k++) {
                    var mode = modes.get_child_value (k);
                    bool current = false;
                    new VariantDict (mode.get_child_value (6)).lookup ("is-current", "b", out current);
                    if (current) {
                        monitor.width = mode.get_child_value (1).get_int32 ();
                        monitor.height = mode.get_child_value (2).get_int32 ();
                    }
                }
            }
            next.monitors.add (monitor);
        }
    }
}
