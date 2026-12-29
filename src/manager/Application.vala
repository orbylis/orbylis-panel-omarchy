/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

public struct PanelPlugins.WidgetInfo {
    public string id;
    public uint width;
}

[DBus (name = "org.orbylis.PanelPlugins")]
public class PanelPlugins.Service : Object {
    /** A widget was added or removed */
    public signal void changed ();

    private GenericArray<Host> hosts = new GenericArray<Host> ();
    private string config_dir;
    private string runtime_dir;
    private GenericArray<FileMonitor> monitors = new GenericArray<FileMonitor> ();
    private uint reload_id = 0;
    private bool allow_full_access = false;
    private Theme theme;
    private Desktop desktop = new Desktop ();
    private Wingpanel wingpanel;

    internal async void start () {
        allow_full_access = yield may_have_full_access ();

        config_dir = Path.build_filename (Environment.get_user_config_dir (), "omarchy");
        runtime_dir = Path.build_filename (Environment.get_user_runtime_dir (), "orbylis-panel-plugins");
        DirUtils.create_with_parents (runtime_dir, 0700);
        DirUtils.create_with_parents (Path.build_filename (config_dir, "plugins"), 0755);
        var permissions_dir = Path.get_dirname (Host.permissions_path ("x"));
        DirUtils.create_with_parents (permissions_dir, 0700);

        foreach (unowned var path in new string[] { config_dir, Path.build_filename (config_dir, "plugins"), permissions_dir }) {
            try {
                var monitor = File.new_for_path (path).monitor_directory (WATCH_MOVES);
                monitor.changed.connect (queue_reload);
                monitors.add (monitor);
            } catch (Error e) {
                warning ("Cannot watch %s: %s", path, e.message);
            }
        }

        theme = new Theme (Path.build_filename (runtime_dir, ".theme"));
        yield theme.start ();

        try {
            wingpanel = new Wingpanel (yield Bus.get (BusType.SESSION));
        } catch (Error e) {
            warning ("The widgets cannot be shown in the panel: %s", e.message);
        }

        reload ();
    }

    internal void stop () {
        if (wingpanel != null) {
            wingpanel.stop ();
        }

        for (uint i = 0; i < hosts.length; i++) {
            hosts[i].stop ();
        }
    }

    public WidgetInfo[] list () throws Error {
        // Only the plugins with a place in the bar
        WidgetInfo[] result = {};
        for (uint i = 0; i < hosts.length; i++) {
            if (hosts[i].widget.widget_path != "") {
                result += WidgetInfo () { id = hosts[i].widget.id, width = hosts[i].width };
            }
        }
        return result;
    }

    /** Shows, hides or toggles a plugin's panel, or calls one of its functions. False if it has none. */
    public bool request (string id, string method, string argument, string function) throws Error {
        if (method != "summon" && method != "hide" && method != "toggle" && method != "call") {
            return false;
        }

        for (uint i = 0; i < hosts.length; i++) {
            if (hosts[i].widget.id == id) {
                return hosts[i].shell_request (method, argument, function);
            }
        }
        return false;
    }

    /** An omarchy-shell command for one of a plugin's IpcHandlers. Not found if no plugin has the target. */
    public async void call_target (string target, string function, string[] arguments, out bool found,
                                   out string result) throws Error {
        Host? owner = null;
        for (uint i = 0; i < hosts.length; i++) {
            // A plugin's own name is its own, whoever else claims it
            if (hosts[i].has_target (target) && (owner == null || hosts[i].widget.id == target)) {
                owner = hosts[i];
            }
        }
        if (owner == null) {
            found = false;
            result = "";
            return;
        }

        var succeeded = false;
        var answer = "";
        var waiting = false;
        var done = false;
        owner.call_target (target, function, arguments, (ok, value) => {
            succeeded = ok;
            answer = value;
            done = true;
            if (waiting) {
                call_target.callback ();
            }
        });
        if (!done) {
            waiting = true;
            yield;
        }
        found = succeeded;
        result = answer;
    }

    // Each widget is its own process, so only one open panel at a time is kept here
    private void on_popup_opened (string id) {
        for (uint i = 0; i < hosts.length; i++) {
            if (hosts[i].widget.id != id) {
                hosts[i].close_popup ();
            }
        }
    }

    private void on_settings_saved (Host host, Json.Object settings) {
        try {
            if (!Config.save_settings (config_dir, host.widget.id, settings)) {
                return;
            }
        } catch (Error e) {
            warning ("Could not save the settings of %s: %s", host.widget.id, e.message);
            return;
        }

        // The plugin already has them: take them as the host's own, so that reading the file does not restart it
        var widgets = Config.load (config_dir);
        for (uint i = 0; i < widgets.length; i++) {
            if (widgets[i].id == host.widget.id) {
                host.widget = widgets[i];
            }
        }
        host.write_shell_config (config_dir);
    }

    private void queue_reload () {
        if (reload_id != 0) {
            Source.remove (reload_id);
        }

        reload_id = Timeout.add (500, () => {
            reload_id = 0;
            reload ();
            return Source.REMOVE;
        });
    }

    private async void start_host (Host host) {
        try {
            yield host.start (runtime_dir, allow_full_access, desktop);
        } catch (Error e) {
            warning ("Could not start %s: %s", host.widget.id, e.message);
        }
    }

    // An account a parent supervises keeps every plugin in its sandbox
    private async bool may_have_full_access () {
        try {
            var bus = yield Bus.get (BusType.SYSTEM);
            var reply = yield bus.call ("org.orbylis.Family1", "/org/orbylis/Family1",
                                        "org.orbylis.Family1", "CanAsk", null, new VariantType ("(b)"),
                                        DBusCallFlags.NONE, 5000);
            bool supervised;
            reply.get ("(b)", out supervised);
            return !supervised;
        } catch (Error e) {
            // No family service on this computer, so no supervised accounts; anything else is taken as supervised
            return e is DBusError.SERVICE_UNKNOWN || e is IOError.NOT_FOUND;
        }
    }

    // Keeps the hosts of widgets that did not change
    private void reload () {
        var widgets = Config.load (config_dir);
        var next = new GenericArray<Host> ();
        var different = widgets.length != hosts.length;

        for (uint i = 0; i < widgets.length; i++) {
            Host? host = null;
            for (uint j = 0; j < hosts.length; j++) {
                if (hosts[j].widget.equals (widgets[i]) && !hosts[j].permissions_changed ()) {
                    host = hosts[j];
                    different = different || i != j;
                    hosts.remove_index (j);
                    break;
                }
            }

            if (host == null) {
                different = true;
                // An old host of this id holds the socket
                for (uint j = 0; j < hosts.length; j++) {
                    if (hosts[j].widget.id == widgets[i].id) {
                        hosts[j].stop ();
                        hosts.remove_index (j);
                        break;
                    }
                }

                host = new Host (widgets[i]);
                var id = widgets[i].id;
                host.settings_saved.connect (on_settings_saved);
                host.popup_changed.connect ((open) => {
                    if (open) {
                        on_popup_opened (id);
                    }
                });
                start_host.begin (host);
            }

            next.add (host);
        }

        for (uint i = 0; i < hosts.length; i++) {
            hosts[i].stop ();
        }

        hosts = next;
        if (wingpanel != null) {
            // Only the plugins with a place in the bar
            Host[] widget_hosts = {};
            for (uint i = 0; i < hosts.length; i++) {
                if (hosts[i].widget.widget_path != "") {
                    widget_hosts += hosts[i];
                }
            }
            wingpanel.set_hosts (widget_hosts);
        }

        if (different) {
            changed ();
        }
    }
}

public class PanelPlugins.Application : GLib.Application {
    private PanelPlugins.Service service = new PanelPlugins.Service ();

    public Application () {
        Object (application_id: "org.orbylis.PanelPlugins", flags: ApplicationFlags.IS_SERVICE);
    }

    public override bool dbus_register (DBusConnection connection, string object_path) throws Error {
        base.dbus_register (connection, object_path);
        connection.register_object (object_path, service);
        return true;
    }

    public override void startup () {
        base.startup ();
        service.start.begin ();
        hold ();
        Unix.signal_add (ProcessSignal.TERM, () => {
            release ();
            return Source.REMOVE;
        });
    }

    public override void shutdown () {
        service.stop ();
        base.shutdown ();
    }
}
