/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/**
 * The few things a sandboxed plugin may ask to have done outside its sandbox: one socket per plugin, one JSON request
 * per line, one JSON answer per line. Every request comes from plugin code.
 */
public class PanelPlugins.Broker : Object {
    private const size_t MAX_LINE = 64 * 1024; // room for a list to pick from, such as every time zone
    private const int64 MIN_INTERVAL = 2 * TimeSpan.SECOND;
    private const uint MAX_CONNECTIONS = 8;
    private uint connections = 0;

    public string id { get; construct; }
    /** Allowed to change brightness, night light, power mode and Bluetooth */
    /** The program that picks an emoji */
    public string emoji_path { get; set; default = ""; }
    public bool may_control { get; set; }
    /** Allowed to open the computer's apps */
    public bool may_launch { get; set; }
    /** Allowed to see windows, and so to find one by its title */
    public bool may_see_windows { get; set; }
    /** Allowed pictures of open windows */
    public bool may_preview { get; set; }
    /** The file on the computer behind a path in the sandbox, or null if the plugin cannot see it */
    public delegate string? HostPath (string path);
    public HostPath? host_path { private get; owned set; }
    /** The command line that runs argv in a terminal, in the plugin's sandbox */
    public delegate string[] TerminalCommand (string[] argv);

    /** The plugin's own panel, or "select" for a list to pick from; it cannot name another plugin's */
    public delegate bool ShellRequest (string method, string argument, string function);

    /** A function of one of the plugin's own IpcHandlers; the answer comes later */
    public delegate void TargetRequest (string target, string function, string[] arguments, owned Host.IpcReply reply);

    private TerminalCommand terminal_command;
    private unowned ShellRequest shell_request;
    private unowned TargetRequest target_request;
    private SocketService service = new SocketService ();
    private HashTable<string, int64?> last = new HashTable<string, int64?> (str_hash, str_equal);

    public Broker (string id, owned TerminalCommand terminal_command, ShellRequest shell_request,
                   TargetRequest target_request) {
        Object (id: id);
        this.terminal_command = (owned) terminal_command;
        this.shell_request = shell_request;
        this.target_request = target_request;
    }

    public void start (string socket_path) throws Error {
        FileUtils.unlink (socket_path);
        service.add_address (new UnixSocketAddress (socket_path), STREAM, DEFAULT, null, null);
        service.incoming.connect ((connection) => {
            // Plugin code may open as many as it likes and say nothing
            if (connections >= MAX_CONNECTIONS) {
                return true;
            }
            connections++;
            serve.begin (connection, (obj, result) => {
                serve.end (result);
                connections--;
            });
            return true;
        });
        service.start ();
    }

    public void stop () {
        service.stop ();
        service.close ();
    }

    private async void serve (SocketConnection connection) {
        try {
            connection.socket.timeout = 10;
            var buffer = new uint8[MAX_LINE];
            size_t length = 0;
            while (length < MAX_LINE && !("\n" in (string) buffer)) {
                var read = yield connection.input_stream.read_async (buffer[length:MAX_LINE - 1]);
                if (read <= 0) {
                    return;
                }
                length += read;
            }

            string? error = null;
            string? result = null;
            var request = parse ((string) buffer);
            var action = request != null ? get_string (request, "action") : "";
            if (action == "ipc") {
                yield call_target (request, out error, out result);
            } else if (action == "control") {
                yield control (request, out error, out result);
            } else if (action == "thumbnail") {
                yield thumbnail (request, out error, out result);
            } else if (action == "focus") {
                yield focus (request, out error, out result);
            } else {
                error = handle ((string) buffer);
            }

            var builder = new Json.Builder ();
            builder.begin_object ().set_member_name ("ok").add_boolean_value (error == null);
            if (error != null) {
                builder.set_member_name ("error").add_string_value (error);
            }
            if (result != null) {
                builder.set_member_name ("result").add_string_value (result);
            }
            builder.end_object ();
            yield connection.output_stream.write_all_async ((Json.to_string (builder.get_root (), false) + "\n").data,
                                                            Priority.DEFAULT, null, null);
        } catch (Error e) {
            debug ("%s: %s", id, e.message);
        }
    }

    private Json.Object? parse (string line) {
        var parser = new Json.Parser ();
        try {
            parser.load_from_data (line.split ("\n")[0]);
        } catch (Error e) {
            return null;
        }

        var root = parser.get_root ();
        return root != null && root.get_node_type () == OBJECT ? root.dup_object () : null;
    }

    private async void control (Json.Object request, out string? error, out string? result) {
        error = null;
        result = null;
        if (!may_control) {
            error = "not allowed to change the computer's settings";
            return;
        }

        var what = get_string (request, "what");
        var arguments = get_strings (request, "args");
        try {
            result = yield Controls.run (what, arguments);
        } catch (Error e) {
            error = e.message;
        }
    }

    private static string[] get_strings (Json.Object object, string member) {
        string[] found = {};
        var node = object.has_member (member) ? object.get_member (member) : null;
        if (node != null && node.get_node_type () == ARRAY) {
            foreach (var item in node.get_array ().get_elements ()) {
                if (item.get_value_type () == typeof (string)) {
                    found += item.get_string ();
                }
            }
        }
        return found;
    }

    /* "no" rather than a refusal when not allowed, so that the command goes on to start what it was given */
    private async void focus (Json.Object request, out string? error, out string? result) {
        error = null;
        result = "no";
        if (!may_launch && !may_see_windows) {
            return;
        }

        try {
            if (yield Controls.focus (get_string (request, "pattern"), may_see_windows)) {
                result = "yes";
            }
        } catch (Error e) {
            debug ("%s: %s", id, e.message);
        }
    }

    private async void thumbnail (Json.Object request, out string? error, out string? result) {
        error = null;
        result = null;
        if (!may_preview) {
            error = "not allowed to see windows' contents";
            return;
        }

        uint64 uid = 0;
        var address = get_string (request, "address");
        if (!address.has_prefix ("0x") || !uint64.try_parse (address.substring (2), out uid, null, 16)) {
            error = "no such window";
            return;
        }

        try {
            var width = request.get_int_member_with_default ("width", 480);
            var height = request.get_int_member_with_default ("height", 300);
            result = yield Controls.thumbnail (uid, (int) width, (int) height);
        } catch (Error e) {
            debug ("%s: %s", id, e.message);
            error = "no picture";
        }
    }

    private async void call_target (Json.Object request, out string? error, out string? result) {
        var arguments = get_strings (request, "args");

        string? failed = null;
        string? value = null;
        var waiting = false;
        target_request (get_string (request, "target"), get_string (request, "function"), arguments, (ok, answer) => {
            if (ok) {
                value = answer;
            } else {
                failed = answer;
            }
            if (waiting) {
                call_target.callback ();
            }
        });
        if (failed == null && value == null) {
            waiting = true;
            yield;
        }
        error = failed;
        result = value;
    }

    /** Null when done, otherwise why not */
    public string? handle (string line) {
        var parser = new Json.Parser ();
        try {
            parser.load_from_data (line.split ("\n")[0]);
        } catch (Error e) {
            return "not JSON";
        }

        var root = parser.get_root ();
        if (root == null || root.get_node_type () != OBJECT) {
            return "not an object";
        }

        var request = root.get_object ();
        var action = get_string (request, "action");
        if (action == "shell") {
            var method = get_string (request, "method");
            if (method != "summon" && method != "hide" && method != "toggle" && method != "call") {
                return "unknown method";
            }
            if (get_string (request, "id") == "omarchy.menu") {
                return menu_request (method, get_string (request, "payload"));
            }
            if (get_string (request, "id") == "omarchy.emojis") {
                return method == "hide" || method == "call" ? null : pick_emoji ();
            }
            if (get_string (request, "id") != id) {
                return "only its own panel";
            }
            return shell_request (method, get_string (request, "payload"), get_string (request, "function")) ? null :
                   "no panel";
        }

        if (action != "notify" && action != "open-url" && action != "terminal" && action != "edit" &&
            action != "plugin" && action != "launch" &&
            action != "wallpaper") {
            return "unknown action";
        }

        if (too_soon (action)) {
            return "too soon";
        }

        try {
            switch (action) {
                case "notify":
                    var notification = new Notification (get_string (request, "summary").make_valid ().substring (0, -1));
                    // Says which plugin it is from, whatever the plugin writes
                    notification.set_body ("%s\n%s".printf (get_string (request, "body"), "— " + id));
                    GLib.Application.get_default ().send_notification (null, notification);
                    return null;

                case "open-url":
                    var url = get_string (request, "url");
                    var scheme = Uri.parse_scheme (url);
                    if (scheme != "https" && scheme != "http" && scheme != "mailto") {
                        return "not a web or mail address";
                    }
                    AppInfo.launch_default_for_uri (url, null);
                    return null;

                case "edit":
                    // Hyprland's own configuration: the settings that do its job here
                    var screen = Menu.config_screen (get_string (request, "path"));
                    if (screen != null) {
                        Menu.open (screen);
                        return null;
                    }
                    var path = host_path == null ? null : host_path (get_string (request, "path"));
                    if (path == null) {
                        return "not a file this plugin can see";
                    }
                    var editor = AppInfo.get_default_for_type ("text/plain", false);
                    if (editor == null) {
                        return "no text editor";
                    }
                    var files = new List<File> ();
                    files.append (File.new_for_path (path));
                    editor.launch (files, null);
                    return null;

                case "launch":
                    // By name only: a plugin chooses no program, argument or file
                    if (!may_launch) {
                        return "not allowed to open apps";
                    }
                    var name = get_string (request, "id");
                    var app = new DesktopAppInfo (name.has_suffix (".desktop") ? name : name + ".desktop");
                    if (app == null) {
                        return "no such app";
                    }
                    var app_action = get_string (request, "app_action");
                    if (app_action == "") {
                        app.launch (null, null);
                    } else if (app_action in app.list_actions ()) {
                        app.launch_action (app_action, null);
                    } else {
                        return "no such action";
                    }
                    return null;

                case "wallpaper":
                    if (!may_control) {
                        return "not allowed to change the computer's settings";
                    }
                    var image = host_path == null ? null : host_path (get_string (request, "path"));
                    if (image == null) {
                        return "not a file this plugin can see";
                    }
                    Controls.set_wallpaper (image, id);
                    return null;

                case "plugin":
                    // Its own self only, through the same command Software uses, which holds back wider permissions
                    var verb = get_string (request, "verb");
                    if (get_string (request, "id") != id || (verb != "update" && verb != "remove")) {
                        return "only updating or removing itself";
                    }
                    new Subprocess (NONE, "omarchy", "plugin", verb, id);
                    return null;

                default:
                    var argv = request.has_member ("command") ? request.get_member ("command") : null;
                    if (argv == null || argv.get_node_type () != ARRAY || argv.get_array ().get_length () == 0) {
                        return "no command";
                    }

                    string[] command = {};
                    foreach (var node in argv.get_array ().get_elements ()) {
                        if (node.get_value_type () != typeof (string)) {
                            return "not a command";
                        }
                        command += node.get_string ();
                    }

                    string[] quoted = {};
                    foreach (unowned var arg in terminal_command (command)) {
                        quoted += Shell.quote (arg);
                    }
                    new Subprocess (NONE, "org.orbylis.terminal", "--execute=" + string.joinv (" ", quoted));
                    return null;
            }
        } catch (Error e) {
            return e.message;
        }
    }

    private bool too_soon (string action) {
        var now = get_monotonic_time ();
        if (last.contains (action) && now - last[action] < MIN_INTERVAL) {
            return true;
        }
        last[action] = now;
        return false;
    }

    /* What Omarchy's shell would do with its menu plugin: show a list to pick from, or open a part of the menu */
    /* A window that copies what is chosen. The plugin is told nothing of it. */
    private string? pick_emoji () {
        if (emoji_path == "") {
            return "no emoji picker";
        }

        try {
            new Subprocess (NONE, emoji_path);
        } catch (Error e) {
            return "no emoji picker";
        }
        return null;
    }

    private string? menu_request (string method, string payload) {
        if (method == "hide" || method == "call") {
            return null;
        }

        var parser = new Json.Parser ();
        Json.Object? object = null;
        try {
            parser.load_from_data (payload == "" ? "{}" : payload);
            var root = parser.get_root ();
            if (root != null && root.get_node_type () == OBJECT) {
                object = root.get_object ();
            }
        } catch (Error e) {
            return "not JSON";
        }
        if (object == null) {
            return "not an object";
        }

        var mode = get_string (object, "mode");
        if (mode == "select") {
            return shell_request ("select", payload, "") ? null : "cannot show a list here";
        }

        var screen = Menu.screen (mode == "keybindings" ? mode : get_string (object, "menu"));
        if (screen == null) {
            return "not on Orbylis";
        }
        if (too_soon ("menu")) {
            return "too soon";
        }

        try {
            Menu.open (screen);
            return null;
        } catch (Error e) {
            return e.message;
        }
    }

    private static string get_string (Json.Object object, string member) {
        var node = object.has_member (member) ? object.get_member (member) : null;
        return node != null && node.get_value_type () == typeof (string) ? node.get_string () : "";
    }
}
