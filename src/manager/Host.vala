/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/** The process that draws one widget, and the socket it talks over: one JSON object per line. */
public class PanelPlugins.Host : Object {
    public Widget widget { get; construct set; }
    public uint width { get; private set; default = 0; }
    public signal void popup_changed (bool open);
    /** The pointer came over the widget */
    public signal void hovered ();
    /** The plugin asked to keep these as its settings */
    public signal void settings_saved (Json.Object settings);

    /** The answer to an omarchy-shell call: the function's return value, or why it was not called */
    public delegate void IpcReply (bool ok, string value);
    [Compact]
    private class IpcCall {
        public IpcReply reply;
    }

    private const uint IPC_TIMEOUT_SECONDS = 5;
    private const uint MAX_CALLS = 16;
    private HashTable<uint, IpcCall> calls = new HashTable<uint, IpcCall> (direct_hash, direct_equal);
    private uint last_call = 0;
    private string[] targets = {};
    private Json.Object? unsaved = null;
    private uint save_id = 0;

    public bool has_target (string target) {
        return target in targets;
    }

    /** Calls a function of one of the plugin's IpcHandlers */
    public void call_target (string target, string function, string[] arguments, owned IpcReply reply) {
        if (connection == null || calls.size () >= MAX_CALLS) {
            reply (false, "not running");
            return;
        }

        var seq = ++last_call;
        var builder = new Json.Builder ();
        builder.begin_object ()
            .set_member_name ("type").add_string_value ("ipc")
            .set_member_name ("seq").add_int_value (seq)
            .set_member_name ("target").add_string_value (target)
            .set_member_name ("function").add_string_value (function)
            .set_member_name ("args").begin_array ();
        foreach (unowned var argument in arguments) {
            builder.add_string_value (argument);
        }
        builder.end_array ().end_object ();

        var call = new IpcCall ();
        call.reply = (owned) reply;
        calls[seq] = (owned) call;
        Timeout.add_seconds_once (IPC_TIMEOUT_SECONDS, () => answer (seq, false, "no answer"));
        send (Json.to_string (builder.get_root (), false));
    }

    private void answer (uint seq, bool ok, string value) {
        unowned var call = calls[seq];
        if (call != null) {
            call.reply (ok, value);
            calls.remove (seq);
        }
    }

    // A plugin may save on every step of a slider; the file is written once it settles
    private void save_later (Json.Object settings) {
        unsaved = settings;
        if (save_id == 0) {
            save_id = Timeout.add_once (300, () => {
                save_id = 0;
                settings_saved (unsaved);
            });
        }
    }

    /** Writes the copy of shell.json that the sandbox shows, by replacing it, so that a link there is not followed */
    public void write_shell_config (string config_dir) {
        if (shell_config == null) {
            return;
        }

        shell_written = Config.own_shell_json (config_dir, widget.id);
        try {
            FileUtils.set_contents (shell_config, shell_written);
        } catch (FileError e) {
            warning ("Cannot write %s: %s", shell_config, e.message);
        }
    }

    // Some plugins edit shell.json themselves: what one writes about itself is saved, and nothing else
    private void watch_shell_config () {
        try {
            shell_monitor = File.new_for_path (shell_config).monitor_file (WATCH_MOVES);
        } catch (Error e) {
            warning ("Cannot watch %s: %s", shell_config, e.message);
            return;
        }
        shell_monitor.changed.connect (() => {
            if (read_id == 0) {
                read_id = Timeout.add_once (100, read_shell_config);
            }
        });
    }

    private void read_shell_config () {
        read_id = 0;
        // Never through a link, nor waiting on a pipe: the folder is the plugin's to fill
        var file = Posix.open (shell_config, Posix.O_RDONLY | Posix.O_NOFOLLOW | Posix.O_NONBLOCK);
        if (file < 0) {
            return;
        }

        Posix.Stat info;
        var buffer = new uint8[MAX_MESSAGE];
        ssize_t count = 0;
        if (Posix.fstat (file, out info) == 0 && Posix.S_ISREG (info.st_mode)) {
            count = Posix.read (file, buffer, MAX_MESSAGE - 1);
        }
        Posix.close (file);
        if (count <= 0) {
            return;
        }

        buffer[count] = 0;
        var text = (string) buffer;
        if (text == shell_written) {
            return;
        }
        shell_written = text;
        var settings = Config.own_settings (text, widget.id);
        if (settings != null) {
            save_later (settings);
        }
    }

    private string? shell_config;
    private string shell_written = "";
    private FileMonitor? shell_monitor;
    private uint read_id = 0;

    private const uint MAX_WIDTH = 2000;
    private const uint MAX_MESSAGE = 64 * 1024;
    private const int MAX_RESTARTS = 3;

    private SocketService service = new SocketService ();
    private SocketConnection? connection;
    private Subprocess? process;
    private string socket_path;
    private Sandbox.Paths paths;
    private Permissions? permissions;
    private string permissions_text = "";
    private bool unconfined;
    private Broker? broker;
    private HyprlandServer? hyprland;
    private Subprocess? session_proxy;
    private Subprocess? system_proxy;
    private Cancellable cancellable = new Cancellable ();
    // A D-Bus proxy exits when the end of its pipe that is held here closes
    private GenericArray<UnixInputStream> proxy_pipes = new GenericArray<UnixInputStream> ();
    private string? slot_message;
    public bool popup_open { get; private set; default = false; }
    private int restarts = 0;
    private bool stopped = false;

    public Host (Widget widget) {
        Object (widget: widget);
    }

    /**
     * Starts the host, sandboxed unless the user gave this plugin full access and the account may do that
     */
    public async void start (string runtime_dir, bool allow_full_access, Desktop desktop) throws Error {
        var config = Environment.get_user_config_dir ();
        permissions_text = file_text (permissions_path (widget.id));
        permissions = Permissions.load (permissions_path (widget.id));
        unconfined = permissions.full_access && allow_full_access;

        paths = new Sandbox.Paths () {
            home = Environment.get_home_dir (),
            runtime_dir = Environment.get_user_runtime_dir (),
            plugin_dir = Path.build_filename (config, "omarchy", "plugins", widget.id),
            state_dir = Path.build_filename (Environment.get_home_dir (), ".local", "state", "orbylis-panel-plugins", widget.id),
            omarchy_path = Path.get_dirname (SHELL_DIR),
            theme_dir = Path.build_filename (runtime_dir, ".theme")
        };

        var dir = Path.build_filename (runtime_dir, widget.id);
        DirUtils.create_with_parents (dir, 0700);
        DirUtils.create_with_parents (paths.state_dir, 0700);
        paths.config_dir = Path.build_filename (Environment.get_home_dir (), ".local", "state",
                                                "orbylis-panel-plugin-config", widget.id);
        DirUtils.create_with_parents (paths.config_dir, 0700);
        shell_config = Path.build_filename (paths.config_dir, "shell.json");
        write_shell_config (Path.build_filename (config, "omarchy"));
        watch_shell_config ();

        socket_path = Path.build_filename (dir, "host.sock");
        FileUtils.unlink (socket_path);
        service.add_address (new UnixSocketAddress (socket_path), STREAM, DEFAULT, null, null);
        service.incoming.connect ((incoming) => {
            read.begin (incoming);
            return true;
        });
        service.start ();

        broker = new Broker (widget.id, terminal_command, shell_request, call_target);
        broker.may_control = unconfined || permissions.controls;
        broker.may_launch = unconfined || permissions.apps;
        broker.may_see_windows = unconfined || permissions.windows;
        broker.may_preview = unconfined || permissions.previews;
        broker.host_path = host_path;
        broker.emoji_path = EMOJI_PATH;
        broker.start (Path.build_filename (dir, "broker.sock"));

        if (!unconfined && permissions.windows) {
            hyprland = new HyprlandServer (desktop, permissions.controls);
            yield hyprland.start (Path.build_filename (dir, "hypr"));
        }

        if (!unconfined) {
            grant_wayland ();
            if (permissions.session_bus.length > 0) {
                session_proxy = yield start_proxy (Environment.get_variable ("DBUS_SESSION_BUS_ADDRESS"),
                                                   Path.build_filename (dir, "bus"), permissions.session_bus);
            }
            if (permissions.system_bus.length > 0) {
                system_proxy = yield start_proxy (Environment.get_variable ("DBUS_SYSTEM_BUS_ADDRESS") ??
                                                  "unix:path=/run/dbus/system_bus_socket",
                                                  Path.build_filename (dir, "system-bus"), permissions.system_bus);
            }
        }

        if (!stopped) {
            spawn ();
        }
    }

    public bool permissions_changed () {
        return permissions != null && file_text (permissions_path (widget.id)) != permissions_text;
    }

    private static string file_text (string path) {
        try {
            string text;
            FileUtils.get_contents (path, out text);
            return text;
        } catch (FileError e) {
            return "";
        }
    }

    public static string permissions_path (string id) {
        return Path.build_filename (Environment.get_user_config_dir (), "orbylis-desktop", "panel-plugins", id + ".json");
    }

    public void stop () {
        stopped = true;
        cancellable.cancel ();
        if (save_id != 0) {
            Source.remove (save_id);
            save_id = 0;
            settings_saved (unsaved);
        }
        service.stop ();
        service.close ();
        broker?.stop ();
        hyprland?.stop ();
        shell_monitor?.cancel ();
        if (read_id != 0) {
            Source.remove (read_id);
            read_id = 0;
        }
        process?.force_exit ();
        session_proxy?.force_exit ();
        system_proxy?.force_exit ();
        proxy_pipes = new GenericArray<UnixInputStream> ();
        FileUtils.unlink (socket_path);
    }

    private string app_id () {
        return "org.orbylis.PanelPlugin." + widget.id;
    }

    // Lets the sandboxed host, and nothing else about it, place layer surfaces and attach them to the panel
    private void grant_wayland () throws Error {
        var dir = Path.build_filename (Environment.get_user_config_dir (), "orbylis-desktop", "wayland-grants");
        DirUtils.create_with_parents (dir, 0700);
        FileUtils.set_contents (Path.build_filename (dir, app_id () + ".desktop"),
                                "[Desktop Entry]\nType=Application\nName=%s\n".printf (widget.id) +
                                "X-KDE-Wayland-Interfaces=zwlr_layer_shell_v1;orbylis_panel_attach_v1;" +
                                // Not an interface: mutter offers a plugin the clipboard only with this
                                (permissions.clipboard ? "orbylis_clipboard_read;" : "") + "\n");
    }

    // Returns once the proxy listens
    private async Subprocess start_proxy (string address, string socket, GenericArray<string> names) throws Error {
        int[] ready = new int[2];
        Unix.open_pipe (ready, Posix.FD_CLOEXEC);

        var launcher = new SubprocessLauncher (NONE);
        launcher.take_fd (ready[1], 3);

        string[] argv = { "xdg-dbus-proxy", "--fd=3", address, socket, "--filter" };
        for (uint i = 0; i < names.length; i++) {
            argv += "--talk=" + names[i];
        }

        var proxy = launcher.spawnv (argv);
        var stream = new UnixInputStream (ready[0], true);
        proxy_pipes.add (stream);
        var byte = new uint8[1];
        if ((yield stream.read_async (byte, Priority.DEFAULT, cancellable)) != 1) {
            throw new IOError.FAILED ("The D-Bus proxy did not start");
        }
        return proxy;
    }

    private string? host_path (string path) {
        return unconfined ? path : Sandbox.host_path (paths, permissions, path);
    }

    // The same sandbox as the host's, without its sockets: the terminal window is outside, the command is inside
    private string[] terminal_command (string[] command) {
        if (unconfined) {
            return command;
        }

        var args = Sandbox.arguments (paths, permissions, widget.id);
        args.add ("--setenv");
        args.add ("TERM");
        args.add ("xterm-256color");
        args.add ("--");

        string[] result = {};
        for (uint i = 0; i < args.length; i++) {
            result += args[i];
        }
        foreach (unowned var arg in command) {
            result += arg;
        }
        return result;
    }

    private string[] host_command () {
        var shell = Path.build_filename (SHELL_DIR, "shell.qml");
        var dir = Path.get_dirname (socket_path);
        var runtime = paths.runtime_dir;

        if (unconfined) {
            return { HOST_PATH, "-p", shell };
        }

        string[,] environment = {
            { "ORBYLIS_PLUGIN_ID", widget.id },
            { "ORBYLIS_PLUGIN_WIDGET", widget.widget_path },
            { "ORBYLIS_PLUGIN_SERVICE", widget.service_path },
            { "ORBYLIS_PLUGIN_PANEL", widget.panel_path },
            { "ORBYLIS_PLUGIN_SETTINGS", widget.settings },
            { "ORBYLIS_PLUGIN_SOCKET", Path.build_filename (runtime, "host.sock") },
            { "ORBYLIS_PLUGIN_BROKER", Path.build_filename (runtime, "broker.sock") },
            { "QT_QPA_PLATFORM", "wayland" },
            { "QT_QUICK_BACKEND", Environment.get_variable ("QT_QUICK_BACKEND") ?? "" }
        };

        var args = Sandbox.arguments (paths, permissions, widget.id);
        // --new-session keeps plugin code from typing into a terminal the manager was started from
        args.add ("--new-session");
        string[,] sockets = {
            { "wayland", "wayland-0" }, { "host.sock", "host.sock" }, { "broker.sock", "broker.sock" }
        };
        for (int i = 0; i < sockets.length[0]; i++) {
            args.add ("--ro-bind");
            args.add (Path.build_filename (dir, sockets[i, 0]));
            args.add (Path.build_filename (runtime, sockets[i, 1]));
        }
        if (session_proxy != null) {
            args.add ("--ro-bind");
            args.add (Path.build_filename (dir, "bus"));
            args.add (Path.build_filename (runtime, "bus"));
            args.add ("--setenv");
            args.add ("DBUS_SESSION_BUS_ADDRESS");
            args.add ("unix:path=" + Path.build_filename (runtime, "bus"));
        }
        if (system_proxy != null) {
            args.add ("--ro-bind");
            args.add (Path.build_filename (dir, "system-bus"));
            args.add ("/run/dbus/system_bus_socket");
        }
        if (hyprland != null) {
            args.add ("--ro-bind");
            args.add (Path.build_filename (dir, "hypr"));
            args.add (Path.build_filename (runtime, "hypr", "orbylis"));
            args.add ("--setenv");
            args.add ("HYPRLAND_INSTANCE_SIGNATURE");
            args.add ("orbylis");
        }
        args.add ("--setenv");
        args.add ("WAYLAND_DISPLAY");
        args.add ("wayland-0");
        for (int i = 0; i < environment.length[0]; i++) {
            args.add ("--setenv");
            args.add (environment[i, 0]);
            args.add (environment[i, 1]);
        }

        string[] result = { LAUNCHER_PATH, app_id (), Path.build_filename (dir, "wayland"), "--" };
        for (uint i = 0; i < args.length; i++) {
            result += args[i];
        }
        result += "--";
        result += HOST_PATH;
        result += "-p";
        result += shell;
        return result;
    }

    public void set_slot (string output, int x, int y, int height, int panel_height, string foreground, bool visible) {
        var builder = new Json.Builder ();
        builder.begin_object ()
            .set_member_name ("type").add_string_value ("slot")
            .set_member_name ("output").add_string_value (output)
            .set_member_name ("x").add_int_value (x)
            .set_member_name ("y").add_int_value (y)
            .set_member_name ("height").add_int_value (height)
            .set_member_name ("panel_height").add_int_value (panel_height)
            .set_member_name ("foreground").add_string_value (foreground)
            .set_member_name ("visible").add_boolean_value (visible)
            .end_object ();
        slot_message = Json.to_string (builder.get_root (), false);
        send (slot_message);
    }

    /** "summon", "hide", "toggle" or "call", for the plugin's panel. Null if there is nothing to ask. */
    public bool shell_request (string method, string argument, string function = "") {
        if (connection == null || widget.panel_path == "" && method != "call" && method != "select") {
            return false;
        }

        var builder = new Json.Builder ();
        builder.begin_object ()
            .set_member_name ("type").add_string_value (method)
            .set_member_name ("payload").add_string_value (argument)
            .set_member_name ("function").add_string_value (function)
            .end_object ();
        send (Json.to_string (builder.get_root (), false));
        return true;
    }

    public void close_popup () {
        if (popup_open) {
            send ("{\"type\":\"close\"}");
        }
    }

    private void send (string line) {
        if (connection == null) {
            return;
        }

        try {
            connection.output_stream.write_all ((line + "\n").data, null);
        } catch (Error e) {
            warning ("%s: %s", widget.id, e.message);
        }
    }

    private void spawn () {
        var launcher = new SubprocessLauncher (NONE);
        if (unconfined) {
            // Omarchy's commands, after the system's own so that real tools still come first
            launcher.setenv ("PATH", "%s:%s".printf (Environment.get_variable ("PATH") ?? "/usr/bin",
                                                     Path.build_filename (paths.omarchy_path, "bin")), true);
            launcher.setenv ("OMARCHY_PATH", paths.omarchy_path, true);
            launcher.setenv ("ORBYLIS_PLUGIN_ID", widget.id, true);
            launcher.setenv ("ORBYLIS_PLUGIN_WIDGET", widget.widget_path, true);
            launcher.setenv ("ORBYLIS_PLUGIN_SERVICE", widget.service_path, true);
            launcher.setenv ("ORBYLIS_PLUGIN_PANEL", widget.panel_path, true);
            // With full access the plugin has the real home folder, which holds no Omarchy theme
            launcher.setenv ("ORBYLIS_THEME_DIR", paths.theme_dir, true);
            launcher.setenv ("ORBYLIS_PLUGIN_SETTINGS", widget.settings, true);
            launcher.setenv ("ORBYLIS_PLUGIN_SOCKET", socket_path, true);
            launcher.setenv ("ORBYLIS_PLUGIN_BROKER", Path.build_filename (Path.get_dirname (socket_path), "broker.sock"), true);
        }

        try {
            process = launcher.spawnv (host_command ());
        } catch (Error e) {
            warning ("Could not start the host of %s: %s", widget.id, e.message);
            return;
        }

        process.wait_async.begin (null, (obj, result) => {
            try {
                process.wait_async.end (result);
            } catch (Error e) {
                warning ("%s: %s", widget.id, e.message);
            }

            if (stopped) {
                return;
            }

            connection = null;
            targets = {};
            width = 0;
            set_popup (false);

            if (restarts++ < MAX_RESTARTS) {
                Timeout.add_seconds_once (1, () => {
                    if (!stopped) {
                        spawn ();
                    }
                });
            } else {
                warning ("The host of %s keeps stopping; giving up", widget.id);
            }
        });
    }

    private async void read (SocketConnection incoming) {
        connection = incoming;
        if (slot_message != null) {
            send (slot_message);
        }

        var pending = new StringBuilder ();
        var buffer = new uint8[1024];
        try {
            ssize_t count;
            while ((count = yield incoming.input_stream.read_async (buffer)) > 0) {
                pending.append_len ((string) buffer, count);
                int end;
                while ((end = pending.str.index_of_char ('\n')) >= 0) {
                    receive (pending.str.substring (0, end));
                    pending.erase (0, end + 1);
                }

                // A host that never ends its line is not to be trusted with more memory
                if (pending.len > MAX_MESSAGE) {
                    incoming.close ();
                    break;
                }
            }
        } catch (Error e) {
            debug ("%s: %s", widget.id, e.message);
        }
    }

    // What the host says comes from plugin code: take nothing on trust
    private void receive (string line) {
        var parser = new Json.Parser ();
        try {
            parser.load_from_data (line);
        } catch (Error e) {
            return;
        }

        var root = parser.get_root ();
        if (root == null || root.get_node_type () != OBJECT) {
            return;
        }

        var message = root.get_object ();
        var type = message.get_member ("type");
        if (type == null || type.get_value_type () != typeof (string)) {
            return;
        }

        switch (type.get_string ()) {
            case "settings":
                var settings = message.get_member ("settings");
                if (settings != null && settings.get_node_type () == OBJECT) {
                    save_later (settings.get_object ());
                }
                return;
            case "targets":
                var names = message.get_member ("targets");
                if (names != null && names.get_node_type () == ARRAY) {
                    string[] found = {};
                    foreach (var name in names.get_array ().get_elements ()) {
                        if (name.get_value_type () == typeof (string)) {
                            found += name.get_string ();
                        }
                    }
                    targets = found;
                }
                return;
            case "hover":
                hovered ();
                return;
            case "ipc-result":
                var seq = message.get_member ("seq");
                var ok = message.get_member ("ok");
                var result = message.get_member ("value");
                if (seq != null && seq.get_value_type () == typeof (int64) && ok != null &&
                    ok.get_value_type () == typeof (bool) && result != null && result.get_value_type () == typeof (string)) {
                    answer ((uint) seq.get_int (), ok.get_boolean (), result.get_string ());
                }
                return;
        }

        var value = message.get_member (type.get_string () == "width" ? "width" : "open");
        if (value == null || value.get_node_type () != VALUE) {
            return;
        }

        if (type.get_string () == "width" && value.get_value_type () == typeof (int64)) {
            width = (uint) value.get_int ().clamp (0, MAX_WIDTH);
        } else if (type.get_string () == "popup" && value.get_value_type () == typeof (bool)) {
            set_popup (value.get_boolean ());
        }
    }

    private void set_popup (bool open) {
        if (open != popup_open) {
            popup_open = open;
            popup_changed (open);
        }
    }
}
