/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/**
 * Puts each plugin's widget in the panel, through Wingpanel's org.orbylis.PanelIndicators service: Wingpanel
 * keeps an empty place as wide as the widget, says where it is, and decides which popover or plugin panel is open.
 * The plugin's host draws over the place.
 */
public class PanelPlugins.Wingpanel : Object {
    private const string NAME = "org.orbylis.PanelIndicators";
    private const string PATH = "/org/orbylis/PanelIndicators";
    private const uint VERSION = 1;

    private class Entry {
        public Host host;
        public uint position;
        public uint id = 0;
        public bool gone = false;
        public ulong[] handlers = {};
    }

    private DBusConnection connection;
    private GenericArray<Entry> entries = new GenericArray<Entry> ();
    private bool present = false;
    private uint watch_id = 0;
    private uint subscription = 0;

    public Wingpanel (DBusConnection connection) {
        this.connection = connection;
        subscription = connection.signal_subscribe (
            NAME, NAME, null, PATH, null, DBusSignalFlags.NONE,
            (bus, sender, path, iface, signal_name, parameters) => receive (signal_name, parameters)
        );
        watch_id = Bus.watch_name_on_connection (connection, NAME, BusNameWatcherFlags.NONE, () => {
            present = true;
            for (uint i = 0; i < entries.length; i++) {
                add.begin (entries[i]);
            }
        }, () => {
            // What was registered went with it
            present = false;
            for (uint i = 0; i < entries.length; i++) {
                entries[i].id = 0;
            }
        });
    }

    /** The hosts whose widgets are to be in the panel, in the order they are to have there */
    public void set_hosts (Host[] hosts) {
        var next = new GenericArray<Entry> ();
        for (uint position = 0; position < hosts.length; position++) {
            Entry? kept = null;
            for (uint i = 0; i < entries.length; i++) {
                // A widget that moved is registered anew: its place in the order is part of what it is registered as
                if (entries[i].host == hosts[position] && entries[i].position == position) {
                    kept = entries[i];
                    entries.remove_index (i);
                    break;
                }
            }

            if (kept == null) {
                kept = create (hosts[position], position);
            }

            next.add (kept);
        }

        for (uint i = 0; i < entries.length; i++) {
            remove (entries[i]);
        }

        entries = next;
        if (present) {
            for (uint i = 0; i < entries.length; i++) {
                if (entries[i].id == 0) {
                    add.begin (entries[i]);
                }
            }
        }
    }

    public void stop () {
        set_hosts ({});
        if (watch_id != 0) {
            Bus.unwatch_name (watch_id);
            connection.signal_unsubscribe (subscription);
            watch_id = 0;
        }
    }

    private Entry create (Host host, uint position) {
        var entry = new Entry () { host = host, position = position };
        // Unowned in the handlers: the entry owns them and disconnects them
        unowned var held = entry;
        entry.handlers += host.notify["width"].connect (() => send_width (held));
        entry.handlers += host.popup_changed.connect ((open) => {
            act (held, open ? "RequestOpen" : "RequestClose");
        });
        entry.handlers += host.hovered.connect (() => act (held, "Entered"));
        return entry;
    }

    private void remove (Entry entry) {
        entry.gone = true;
        act (entry, "Unregister");
        foreach (var handler in entry.handlers) {
            entry.host.disconnect (handler);
        }
    }

    private async void add (Entry entry) {
        var options = new VariantBuilder (new VariantType ("a{sv}"));
        options.add ("{sv}", "group", new Variant.string ("omarchy"));
        options.add ("{sv}", "position", new Variant.uint32 (entry.position));
        options.add ("{sv}", "can-open", new Variant.boolean (entry.host.widget.panel_path != ""));

        try {
            var reply = yield connection.call (
                NAME, PATH, NAME, "Register", new Variant ("(ua{sv})", VERSION, options), new VariantType ("(uu)"),
                DBusCallFlags.NONE, -1
            );
            uint id, host_version;
            reply.get ("(uu)", out id, out host_version);
            // Gone or registered twice while we waited
            if (entry.gone || entry.id != 0) {
                call ("Unregister", new Variant ("(u)", id));
                return;
            }

            entry.id = id;
            send_width (entry);
        } catch (Error e) {
            warning ("Could not put %s in the panel: %s", entry.host.widget.id, e.message);
        }
    }

    private void send_width (Entry entry) {
        if (entry.id == 0) {
            return;
        }

        call ("SetWidth", new Variant ("(uu)", entry.id, entry.host.width));
        // Also has the panel send the slot again
        call ("SetVisible", new Variant ("(ub)", entry.id, entry.host.width > 0));
    }

    private void act (Entry entry, string method) {
        if (entry.id != 0) {
            call (method, new Variant ("(u)", entry.id));
        }
    }

    // The bus keeps the calls in order
    private void call (string method, Variant parameters) {
        connection.call.begin (
            NAME, PATH, NAME, method, parameters, null, DBusCallFlags.NO_AUTO_START, -1, null,
            (bus, result) => {
                try {
                    connection.call.end (result);
                } catch (Error e) {
                    debug ("%s: %s", method, e.message);
                }
            }
        );
    }

    private void receive (string signal_name, Variant parameters) {
        uint id = parameters.get_child_value (0).get_uint32 ();
        Entry? entry = null;
        for (uint i = 0; i < entries.length; i++) {
            if (entries[i].id == id) {
                entry = entries[i];
                break;
            }
        }

        if (entry == null) {
            return;
        }

        switch (signal_name) {
            case "Slot":
                var slot = new VariantDict (parameters.get_child_value (1));
                string output = "", foreground = "";
                int x = 0, y = 0, height = 0, panel_height = 0;
                bool shown = false;
                slot.lookup ("output", "s", out output);
                slot.lookup ("x", "i", out x);
                slot.lookup ("y", "i", out y);
                slot.lookup ("height", "i", out height);
                slot.lookup ("panel-height", "i", out panel_height);
                slot.lookup ("foreground", "s", out foreground);
                slot.lookup ("shown", "b", out shown);
                entry.host.set_slot (output, x, y, height, panel_height, foreground, shown);
                break;
            case "Open":
                // Also the answer to a panel the plugin opened itself, which is then left alone
                if (!entry.host.popup_open) {
                    entry.host.shell_request ("summon", "");
                }

                break;
            case "Close":
                entry.host.close_popup ();
                break;
        }
    }
}
