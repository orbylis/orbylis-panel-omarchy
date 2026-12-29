/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/**
 * Hyprland's two sockets for one plugin that may see and switch windows: what Quickshell.Hyprland and the hyprctl
 * stand-in talk to.
 */
public class PanelPlugins.HyprlandServer : Object {
    private const uint MAX_LISTENERS = 4;

    public Desktop desktop { get; construct; }
    /** Whether to tell of keyboard layout changes, for a plugin that may change the computer's settings */
    public bool layouts { get; construct; }

    private Settings? input_sources;

    private SocketService requests = new SocketService ();
    private SocketService event_service = new SocketService ();
    private GenericArray<SocketConnection> listeners = new GenericArray<SocketConnection> ();
    private ulong events_id = 0;

    public HyprlandServer (Desktop desktop, bool layouts = false) {
        Object (desktop: desktop, layouts: layouts);
    }

    public async void start (string dir) throws Error {
        DirUtils.create_with_parents (dir, 0700);
        listen (requests, Path.build_filename (dir, ".socket.sock"));
        listen (event_service, Path.build_filename (dir, ".socket2.sock"));

        requests.incoming.connect ((connection) => {
            answer.begin (connection);
            return true;
        });
        event_service.incoming.connect ((connection) => {
            if (listeners.length >= MAX_LISTENERS) {
                listeners.remove_index (0);
            }
            connection.socket.blocking = false;
            listeners.add (connection);
            return true;
        });
        events_id = desktop.events.connect (tell);
        input_sources = layouts ? Controls.input_sources () : null;
        if (input_sources != null) {
            input_sources.changed.connect (on_input_changed);
            // A setting is only watched once it has been read
            input_sources.get_uint ("current");
            input_sources.get_value ("sources");
        }

        yield desktop.start ();
    }

    public void stop () {
        requests.stop ();
        requests.close ();
        event_service.stop ();
        event_service.close ();
        if (events_id != 0) {
            desktop.disconnect (events_id);
            events_id = 0;
        }
        listeners = new GenericArray<SocketConnection> ();
        if (input_sources != null) {
            input_sources.changed.disconnect (on_input_changed);
            input_sources = null;
        }
    }

    private void on_input_changed (string key) {
        if (key == "current") {
            tell ({ "activelayout>>%s,".printf (Controls.KEYBOARD) });
        } else if (key == "sources") {
            tell ({ "configreloaded>>" });
        }
    }

    private static void listen (SocketService service, string path) throws Error {
        FileUtils.unlink (path);
        service.add_address (new UnixSocketAddress (path), STREAM, DEFAULT, null, null);
        service.start ();
    }

    private void tell (string[] lines) {
        var data = (string.joinv ("\n", lines) + "\n").data;
        for (int i = (int) listeners.length - 1; i >= 0; i--) {
            try {
                // One that does not read is dropped, never waited for
                if (listeners[i].socket.send (data) != data.length) {
                    listeners.remove_index (i);
                }
            } catch (Error e) {
                listeners.remove_index (i);
            }
        }
    }

    private async void answer (SocketConnection connection) {
        try {
            connection.socket.timeout = 5;
            var buffer = new uint8[4096];
            var count = yield connection.input_stream.read_async (buffer[0:4095]);
            if (count > 0) {
                var reply = handle (((string) buffer).make_valid ());
                yield connection.output_stream.write_all_async (reply.data, Priority.DEFAULT, null, null);
            }
            yield connection.close_async ();
        } catch (Error e) {
            debug ("Hyprland request: %s", e.message);
        }
    }

    public string handle (string request) {
        var command = request.strip ();
        if (command.has_prefix ("j/")) {
            command = command.substring (2);
        }

        if (command.has_prefix ("dispatch ")) {
            var action = Hyprland.dispatch (desktop.state, command.substring (9));
            if (action == null) {
                message ("Not supported: %s", command);
                return "not supported on Orbylis";
            }
            desktop.perform (action);
            return "ok";
        }

        var reply = Hyprland.query (desktop.state, command);
        if (reply == null) {
            debug ("Not supported: %s", command);
            return "unknown request";
        }
        return reply;
    }
}
