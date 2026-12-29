/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * The whole service, run as a program on a private bus: the test stands for Wingpanel, gala, mutter, the portal and
 * the family service, and for each plugin's host.
 */

private const string BUS_NAME = "org.orbylis.PanelPlugins";
private const string PATH = "/org/orbylis/PanelPlugins";

[DBus (name = "org.orbylis.gala.DesktopIntegration")]
public class FakeGala : Object {
    public struct Window {
        public uint64 uid;
        public HashTable<string, Variant> properties;
    }

    public signal void windows_changed ();
    public signal void active_workspace_changed ();

    [DBus (visible = false)]
    public GenericArray<string> calls = new GenericArray<string> ();
    [DBus (visible = false)]
    public string title = "Notes";

    [DBus (name = "GetNWorkspaces")]
    public int n_workspaces () throws Error {
        return 2;
    }

    public int get_active_workspace () throws Error {
        return 0;
    }

    public Window[] get_windows () throws Error {
        var properties = new HashTable<string, Variant> (str_hash, str_equal);
        properties["title"] = title;
        properties["wm-class"] = "notes";
        properties["workspace-index"] = 0;
        properties["has-focus"] = true;
        return { Window () { uid = 7, properties = properties } };
    }

    public void activate_workspace (int index) throws Error {
        calls.add ("activate %d".printf (index));
    }

    public void focus_window (uint64 uid) throws Error {
        calls.add ("focus %llu".printf (uid));
    }

    public void move_window_to_workspace (uint64 uid, int index) throws Error {
        throw new IOError.FAILED ("not here");
    }
}

/* Stands for Wingpanel's side: keeps what is registered, and says what is asked of it */
[DBus (name = "org.orbylis.PanelIndicators")]
public class FakeIndicators : Object {
    [DBus (visible = false)]
    public GenericArray<string> calls = new GenericArray<string> ();
    [DBus (visible = false)]
    public string client = "";
    private uint last = 0;

    public void register (uint version, HashTable<string, Variant> options, BusName sender, out uint id,
                          out uint host_version) throws Error {
        client = sender;
        id = ++last;
        host_version = 1;
        calls.add ("register %u %s %u %s".printf (id, options["group"].get_string (), options["position"].get_uint32 (),
                                                 options["can-open"].get_boolean ().to_string ()));
    }

    public void unregister (uint id) throws Error {
        calls.add ("unregister %u".printf (id));
    }

    public void set_width (uint id, uint width) throws Error {
        calls.add ("width %u %u".printf (id, width));
    }

    public void set_visible (uint id, bool visible) throws Error {
        calls.add ("visible %u %s".printf (id, visible.to_string ()));
    }

    public void entered (uint id) throws Error {
        calls.add ("entered %u".printf (id));
    }

    public void request_open (uint id) throws Error {
        calls.add ("open %u".printf (id));
    }

    public void request_close (uint id) throws Error {
        calls.add ("close %u".printf (id));
    }
}

[DBus (name = "org.orbylis.Family1")]
public class FakeFamily : Object {
    [DBus (visible = false)]
    public bool supervised = false;

    public bool can_ask () throws Error {
        return supervised;
    }
}

private const string MONITORS =
    "(@u 1, [(('DP-1', 'v', 'p', 's'), [('m', 1920, 1080, 60.0, 1.0, [1.0], {'is-current': <true>})], @a{sv} {})], " +
    "[(0, 0, 1.0, @u 0, true, [('DP-1', 'v', 'p', 's')], @a{sv} {})], @a{sv} {})";

private string dir;
// Never released: stopping it waits for every reference to the bus, which the fakes still hold
private TestDBus test_bus;
private DBusConnection bus;
private FakeGala gala;
private FakeFamily family;
private FakeIndicators indicators;
private Subprocess? child = null;

private string config (string path) {
    return Path.build_filename (dir, "config", path);
}

private string runtime (string path) {
    return Path.build_filename (dir, "run", "orbylis-panel-plugins", path);
}

private void save (string path, string text) {
    try {
        DirUtils.create_with_parents (Path.get_dirname (path), 0700);
        FileUtils.set_contents (path, text);
    } catch (Error e) {
        error ("%s", e.message);
    }
}

private string slurp (string path) {
    try {
        string text;
        FileUtils.get_contents (path, out text);
        return text;
    } catch (Error e) {
        return "";
    }
}

private delegate bool Condition ();

private void spin (uint milliseconds) {
    var loop = new MainLoop ();
    Timeout.add (milliseconds, () => {
        loop.quit ();
        return Source.REMOVE;
    });
    loop.run ();
}

private void wait_until (Condition condition, string what) {
    var deadline = get_monotonic_time () + 20 * TimeSpan.SECOND;
    while (!condition ()) {
        if (get_monotonic_time () > deadline) {
            error ("Timed out waiting for %s", what);
        }
        spin (20);
    }
}

/* The service is called while this process answers its calls, so nothing here may block */
private Variant? call (string method, Variant? parameters = null) {
    var loop = new MainLoop ();
    Variant? reply = null;
    bus.call.begin (BUS_NAME, PATH, BUS_NAME, method, parameters, null, NONE, 15000, null, (obj, result) => {
        try {
            reply = bus.call.end (result);
        } catch (Error e) {
            error ("%s: %s", method, e.message);
        }
        loop.quit ();
    });
    loop.run ();
    return reply;
}

private string listed () {
    string ids = "";
    var widgets = call ("List").get_child_value (0);
    for (size_t i = 0; i < widgets.n_children (); i++) {
        ids += "%s:%u ".printf (widgets.get_child_value (i).get_child_value (0).get_string (),
                                widgets.get_child_value (i).get_child_value (1).get_uint32 ());
    }
    return ids;
}

private bool request (string id, string method) {
    return call ("Request", new Variant ("(ssss)", id, method, "payload", "")).get_child_value (0).get_boolean ();
}

/* One plugin's host, as the service sees it */
private class FakeHost {
    public SocketConnection connection;
    public string[] received = {};

    public FakeHost (string id) {
        var path = runtime (id + "/host.sock");
        wait_until (() => FileUtils.test (path, EXISTS), path);
        try {
            connection = new SocketClient ().connect (new UnixSocketAddress (path));
        } catch (Error e) {
            error ("%s", e.message);
        }
        read.begin ();
    }

    private async void read () {
        var input = new DataInputStream (connection.input_stream);
        try {
            string? line;
            while ((line = yield input.read_line_async ()) != null) {
                received += line;
            }
        } catch (Error e) {
            debug ("%s", e.message);
        }
    }

    public void send (string line) {
        try {
            connection.output_stream.write_all ((line + "\n").data, null);
        } catch (Error e) {
            error ("%s", e.message);
        }
    }

    public string expect (string part) {
        string found = "";
        wait_until (() => {
            foreach (unowned var line in received) {
                if (part in line) {
                    found = line;
                    return true;
                }
            }
            return false;
        }, part);
        received = {};
        return found;
    }
}

private string ask (string socket, string line) {
    var loop = new MainLoop ();
    string answer = "";
    exchange.begin (socket, line, (obj, result) => {
        answer = exchange.end (result);
        loop.quit ();
    });
    loop.run ();
    return answer;
}

private async string exchange (string socket, string line) {
    try {
        var connection = yield new SocketClient ().connect_async (new UnixSocketAddress (socket));
        yield connection.output_stream.write_all_async ((line + "\n").data, Priority.DEFAULT, null, null);
        var answer = new StringBuilder ();
        var buffer = new uint8[4096];
        ssize_t count;
        while ((count = yield connection.input_stream.read_async (buffer[0:4095])) > 0) {
            buffer[count] = 0;
            answer.append ((string) buffer);
        }
        return answer.str.strip ();
    } catch (Error e) {
        return e.message;
    }
}

private void plugin (string id, string entry_points) {
    save (config ("omarchy/plugins/" + id + "/manifest.json"), "{\"entryPoints\":{%s}}".printf (entry_points));
    save (config ("omarchy/plugins/" + id + "/Widget.qml"), "Item {}");
    save (config ("omarchy/plugins/" + id + "/Panel.qml"), "Item {}");
}

private void permissions (string id, string json) {
    save (config ("orbylis-desktop/panel-plugins/" + id + ".json"), json);
}

private void start_daemon (string program) {
    var launcher = new SubprocessLauncher (NONE);
    try {
        child = launcher.spawn (program);
    } catch (Error e) {
        error ("%s", e.message);
    }
    wait_until (() => {
        try {
            var reply = bus.call_sync ("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
                                       "NameHasOwner", new Variant ("(s)", BUS_NAME), null, NONE, -1);
            return reply.get_child_value (0).get_boolean ();
        } catch (Error e) {
            return false;
        }
    }, "the service");
}

private void stop_daemon () {
    child.send_signal (ProcessSignal.TERM);
    var done = false;
    child.wait_async.begin (null, () => { done = true; });
    wait_until (() => done, "the service to stop");
}

private void own (string name) throws Error {
    bus.call_sync ("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName",
                   new Variant ("(su)", name, 0), null, NONE, -1);
}

private void serve_desktop () throws Error {
    gala = new FakeGala ();
    bus.register_object ("/org/orbylis/gala/DesktopIntegration", gala);
    family = new FakeFamily ();
    bus.register_object ("/org/orbylis/Family1", family);
    indicators = new FakeIndicators ();
    bus.register_object ("/org/orbylis/PanelIndicators", indicators);
    // mutter's and the portal's answers are fixed, and their types too nested to declare: answered as messages
    bus.add_filter ((connection, message, incoming) => {
        if (!incoming || message.get_message_type () != METHOD_CALL) {
            return message;
        }

        Variant body;
        switch (message.get_member ()) {
            case "GetCurrentState":
                body = new Variant.parsed (MONITORS);
                break;
            case "ReadAll":
                body = new Variant.parsed (
                    "({'org.freedesktop.appearance': {'color-scheme': <@u 1>, 'accent-color': <(1.0, 0.0, 0.0)>}},)");
                break;
            default:
                return message;
        }

        var reply = new DBusMessage.method_reply (message);
        reply.set_body (body);
        try {
            connection.send_message (reply, DBusSendMessageFlags.NONE, null);
        } catch (Error e) {
            error ("%s", e.message);
        }
        return null;
    });
    foreach (unowned var name in new string[] { "org.orbylis.gala.DesktopIntegration", "org.orbylis.Family1",
                                                "org.gnome.Mutter.DisplayConfig", "org.freedesktop.portal.Desktop",
                                                "org.orbylis.PanelIndicators" }) {
        own (name);
    }
}

private string panel_calls () {
    var all = new StringBuilder ();
    for (uint i = 0; i < indicators.calls.length; i++) {
        all.append (indicators.calls[i]).append_c ('\n');
    }
    return all.str;
}

private void panel_says (string signal_name, Variant parameters) {
    try {
        bus.emit_signal (indicators.client, "/org/orbylis/PanelIndicators", "org.orbylis.PanelIndicators",
                         signal_name, parameters);
    } catch (Error e) {
        error ("%s", e.message);
    }
}

private void release_name (string name) {
    try {
        bus.call_sync ("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "ReleaseName",
                       new Variant ("(s)", name), null, NONE, -1);
    } catch (Error e) {
        error ("%s", e.message);
    }
}

private void test_plugins (string program) {
    plugin ("alpha", "\"barWidget\":\"Widget.qml\",\"panel\":\"Panel.qml\"");
    plugin ("beta", "\"barWidget\":\"Widget.qml\"");
    save (config ("omarchy/shell.json"),
           "{\"bar\":{\"layout\":{\"left\":[\"alpha\",{\"id\":\"beta\",\"n\":1}]}}}");
    permissions ("alpha", "{\"windows\":true,\"clipboard\":true,\"session_bus\":[\"org.example.A\"]," +
                          "\"system_bus\":[\"org.example.B\"]}");
    permissions ("beta", "{\"full_access\":true}");

    start_daemon (program);
    wait_until (() => listed () == "alpha:0 beta:0 ", "both plugins");

    // Sandboxed: granted the panel and the clipboard, and no more
    wait_until (() => slurp (runtime ("alpha/launched")).has_suffix ("shell.qml\n"), "alpha to be launched");
    var launched = slurp (runtime ("alpha/launched"));
    assert_true ("--new-session" in launched);
    assert_true ("system_bus_socket" in launched);
    assert_true ("HYPRLAND_INSTANCE_SIGNATURE" in launched);
    var grant = slurp (config ("orbylis-desktop/wayland-grants/org.orbylis.PanelPlugin.alpha.desktop"));
    assert_true ("orbylis_panel_attach_v1;orbylis_clipboard_read;" in grant);
    // With full access the host is run as it is
    wait_until (() => "host beta" in slurp (Path.build_filename (dir, "log")), "beta's host");
    // but can still run Omarchy's commands, after the system's
    wait_until (() => "host beta path=" in slurp (Path.build_filename (dir, "log.env")), "beta's environment");
    var environment = slurp (Path.build_filename (dir, "log.env"));
    var omarchy = environment.split ("host beta path=")[1].split ("\n")[0].split (" omarchy=")[1];
    assert_cmpstr (omarchy, NE, "");
    assert_true (":%s/bin omarchy=".printf (omarchy) in environment);

    var theme = slurp (runtime (".theme/colors.toml"));
    assert_true ("mode = \"dark\"" in theme);
    assert_true ("accent = \"#ff0000\"" in theme);
    try {
        bus.emit_signal (null, "/org/freedesktop/portal/desktop", "org.freedesktop.portal.Settings", "SettingChanged",
                         new Variant ("(ssv)", "org.freedesktop.appearance", "color-scheme", new Variant.uint32 (2)));
    } catch (Error e) {
        error ("%s", e.message);
    }
    wait_until (() => "mode = \"light\"" in slurp (runtime (".theme/colors.toml")), "the light style");

    assert_false (request ("alpha", "summon")); // no host has connected
    var alpha = new FakeHost ("alpha");
    var beta = new FakeHost ("beta");

    // Both widgets are in the panel, in the bar's order; only the one with a panel can be opened from there
    wait_until (() => "register 1 omarchy 0 true" in panel_calls () && "register 2 omarchy 1 false" in panel_calls (),
                "both widgets in the panel");

    var placed = new VariantDict ();
    placed.insert_value ("output", new Variant.string ("DP-1"));
    placed.insert_value ("x", new Variant.int32 (10));
    placed.insert_value ("y", new Variant.int32 (4));
    placed.insert_value ("height", new Variant.int32 (24));
    placed.insert_value ("panel-height", new Variant.int32 (32));
    placed.insert_value ("foreground", new Variant.string ("#fafafa"));
    placed.insert_value ("shown", new Variant.boolean (true));
    panel_says ("Slot", new Variant ("(u@a{sv})", 1, placed.end ()));
    var slot = alpha.expect ("\"type\":\"slot\"");
    assert_true ("\"x\":10" in slot);
    assert_true ("\"panel_height\":32" in slot);

    alpha.send ("junk");
    alpha.send ("3");
    alpha.send ("{}");
    alpha.send ("{\"type\":\"width\",\"width\":40}");
    alpha.send ("{\"type\":\"width\",\"width\":[]}");
    wait_until (() => listed () == "alpha:40 beta:0 ", "the width");
    wait_until (() => "width 1 40" in panel_calls () && "visible 1 true" in panel_calls (), "the panel to hear it");

    alpha.send ("{\"type\":\"hover\"}");
    wait_until (() => "entered 1" in panel_calls (), "the pointer to be reported");

    // The panel asks for the plugin's panel, and for it to go
    panel_says ("Open", new Variant ("(uu)", 1, 1));
    alpha.expect ("\"type\":\"summon\"");

    assert_true (request ("alpha", "summon"));
    alpha.expect ("\"type\":\"summon\"");
    assert_false (request ("alpha", "run"));
    assert_false (request ("nobody", "summon"));
    assert_false (request ("beta", "summon")); // it has no panel
    assert_true (request ("beta", "call"));

    // One open panel at a time
    beta.send ("{\"type\":\"popup\",\"open\":true}");
    spin (100);
    alpha.send ("{\"type\":\"popup\",\"open\":true}");
    beta.expect ("\"type\":\"close\"");
    wait_until (() => "open 1" in panel_calls (), "the panel to hear of it");
    panel_says ("Close", new Variant ("(uu)", 1, 2));
    alpha.expect ("\"type\":\"close\"");
    alpha.send ("{\"type\":\"popup\",\"open\":false}");
    wait_until (() => "close 1" in panel_calls (), "the panel to hear it went");

    // A panel that restarted has forgotten everything, and is told again
    indicators.calls = new GenericArray<string> ();
    release_name ("org.orbylis.PanelIndicators");
    spin (100);
    try {
        own ("org.orbylis.PanelIndicators");
    } catch (Error e) {
        error ("%s", e.message);
    }
    wait_until (() => "register 3 omarchy 0 true" in panel_calls (), "the widgets to be registered again");

    test_calls (alpha);
    test_broker (alpha);
    test_hyprland ();
    test_settings (alpha);
    stop_daemon ();
}

private void test_calls (FakeHost alpha) {
    alpha.send ("{\"type\":\"targets\",\"targets\":[\"clock\",5]}");
    spin (100);

    var nobody = call ("CallTarget", new Variant ("(ss^as)", "other", "f", new string[0]));
    assert_false (nobody.get_child_value (0).get_boolean ());

    var loop = new MainLoop ();
    Variant? reply = null;
    bus.call.begin (BUS_NAME, PATH, BUS_NAME, "CallTarget",
                    new Variant ("(ss^as)", "clock", "set", new string[] { "a" }), null, NONE, 15000, null,
                    (obj, result) => {
        try {
            reply = bus.call.end (result);
        } catch (Error e) {
            error ("%s", e.message);
        }
        loop.quit ();
    });
    var line = alpha.expect ("\"type\":\"ipc\"");
    assert_true ("\"seq\":1" in line);
    alpha.send ("{\"type\":\"ipc-result\",\"seq\":1,\"ok\":true,\"value\":\"rang\"}");
    loop.run ();
    assert_cmpstr (reply.get_child_value (1).get_string (), EQ, "rang");

    // A host that does not answer is not waited for
    var silent = call ("CallTarget", new Variant ("(ss^as)", "clock", "set", new string[0]));
    assert_false (silent.get_child_value (0).get_boolean ());
}

private void test_broker (FakeHost alpha) {
    var socket = runtime ("alpha/broker.sock");
    assert_true ("true" in ask (socket, "{\"action\":\"notify\",\"summary\":\"s\",\"body\":\"b\"}"));
    assert_true ("true" in ask (socket, "{\"action\":\"terminal\",\"command\":[\"echo\",\"hi\"]}"));
    wait_until (() => "terminal --execute=" in slurp (Path.build_filename (dir, "log")), "a terminal");
    assert_true ("true" in ask (socket, "{\"action\":\"open-url\",\"url\":\"https://example.com\"}"));
    wait_until (() => "open https://example.com" in slurp (Path.build_filename (dir, "log")), "a browser");
    var menu = "{\"action\":\"shell\",\"method\":\"summon\",\"id\":\"omarchy.menu\",\"payload\":\"{\\\"menu\\\":\\\"%s\\\"}\"}";
    assert_true ("true" in ask (socket, menu.printf ("power-menu")));
    wait_until (() => "--toggle-indicator=quick-settings" in slurp (Path.build_filename (dir, "log")), "an indicator");
    assert_true ("too soon" in ask (socket, menu.printf ("root")));
    var own_panel = "{\"action\":\"shell\",\"method\":\"toggle\",\"id\":\"alpha\"}";
    assert_true ("true" in ask (socket, own_panel));
    alpha.expect ("\"type\":\"toggle\"");
}

private void test_hyprland () {
    var requests = runtime ("alpha/hypr/.socket.sock");
    wait_until (() => "Notes" in ask (requests, "j/clients"), "the windows");
    assert_true ("DP-1" in ask (requests, "j/monitors"));
    assert_cmpstr (ask (requests, "nonsense"), EQ, "unknown request");
    assert_cmpstr (ask (requests, "dispatch exec ls"), EQ, "not supported on Orbylis");
    assert_cmpstr (ask (requests, "dispatch workspace 2"), EQ, "ok");
    assert_cmpstr (ask (requests, "dispatch focuswindow address:0x7"), EQ, "ok");
    assert_cmpstr (ask (requests, "dispatch movetoworkspace 2,address:0x7"), EQ, "ok");
    wait_until (() => gala.calls.length == 2, "gala to be asked");

    SocketConnection events;
    try {
        events = new SocketClient ().connect (new UnixSocketAddress (runtime ("alpha/hypr/.socket2.sock")));
    } catch (Error e) {
        error ("%s", e.message);
    }
    spin (100);
    gala.title = "Other";
    gala.windows_changed ();
    var heard = "";
    var buffer = new uint8[4096];
    events.input_stream.read_async.begin (buffer[0:4095], Priority.DEFAULT, null, (obj, result) => {
        try {
            buffer[events.input_stream.read_async.end (result)] = 0;
            heard = (string) buffer;
        } catch (Error e) {
            error ("%s", e.message);
        }
    });
    wait_until (() => "Other" in heard, "the event");
}

private void test_settings (FakeHost alpha) {
    alpha.send ("{\"type\":\"settings\",\"settings\":{\"n\":1}}");
    alpha.send ("{\"type\":\"settings\",\"settings\":{\"n\":2}}");
    wait_until (() => "\"n\" : 2" in slurp (config ("omarchy/shell.json")), "the settings");
    var copy = Path.build_filename (Environment.get_home_dir (), ".local/state/orbylis-panel-plugin-config/alpha/shell.json");
    wait_until (() => "\"n\" : 2" in slurp (copy), "the plugin's copy");

    // A plugin that swaps in its own file: its entry is saved, and a link is not read
    save (copy + ".new", "{\"bar\":{\"layout\":{\"right\":[{\"id\":\"alpha\",\"n\":3},{\"id\":\"beta\",\"n\":9}]}}}");
    FileUtils.rename (copy + ".new", copy);
    wait_until (() => "\"n\" : 3" in slurp (config ("omarchy/shell.json")), "what the plugin wrote");
    assert_false ("\"n\" : 9" in slurp (config ("omarchy/shell.json")));

    // A changed permission restarts that plugin; a removed one goes
    permissions ("alpha", "{\"network\":true}");
    wait_until (() => !("orbylis_clipboard_read" in slurp (
        config ("orbylis-desktop/wayland-grants/org.orbylis.PanelPlugin.alpha.desktop"))), "the new grant");
    save (config ("omarchy/shell.json"), "{\"bar\":{\"layout\":{\"left\":[\"beta\"]}}}");
    wait_until (() => listed () == "beta:0 ", "alpha to go");
}

private void test_supervised (string program) {
    family.supervised = true;
    save (Path.build_filename (dir, "log"), "");
    start_daemon (program);
    // Full access is not for a supervised account: beta is sandboxed like any other
    wait_until (() => FileUtils.test (runtime ("beta/launched"), EXISTS), "beta in its sandbox");
    stop_daemon ();
    family.supervised = false;
}

private void test_restarts (string program) {
    save (Path.build_filename (dir, "log"), "");
    save (Path.build_filename (dir, "log.crash"), "");
    start_daemon (program);
    wait_until (() => slurp (Path.build_filename (dir, "log")).split ("host beta").length == 5, "three restarts");
    spin (1500);
    assert_cmpint (slurp (Path.build_filename (dir, "log")).split ("host beta").length, EQ, 5);
    stop_daemon ();
}

int main (string[] args) {
    // usage: test-service SERVICE FAKES
    var program = args[1];
    var fake = args[2];
    Test.init (ref args);

    try {
        dir = DirUtils.make_tmp ("service-XXXXXX");
    } catch (Error e) {
        error ("%s", e.message);
    }
    var log = Path.build_filename (dir, "log");
    foreach (unowned var name in new string[] { "home", "config", "data", "run" }) {
        DirUtils.create_with_parents (Path.build_filename (dir, name), 0700);
    }
    Environment.set_variable ("HOME", Path.build_filename (dir, "home"), true);
    Environment.set_variable ("XDG_CONFIG_HOME", Path.build_filename (dir, "config"), true);
    Environment.set_variable ("XDG_DATA_HOME", Path.build_filename (dir, "data"), true);
    Environment.set_variable ("PATH", fake + ":" + Environment.get_variable ("PATH"), true);
    Environment.set_variable ("FAKE_LOG", log, true);
    save (Path.build_filename (dir, "data", "applications", "fake-open.desktop"),
           "[Desktop Entry]\nType=Application\nName=Open\nExec=%s/open %%u\n".printf (fake) +
           "MimeType=x-scheme-handler/https;x-scheme-handler/settings;\n");
    save (config ("mimeapps.list"), "[Default Applications]\nx-scheme-handler/https=fake-open.desktop\n");

    test_bus = new TestDBus (NONE);
    test_bus.up ();
    // which unsets this
    Environment.set_variable ("XDG_RUNTIME_DIR", Path.build_filename (dir, "run"), true);
    Environment.set_variable ("DBUS_SYSTEM_BUS_ADDRESS", test_bus.get_bus_address (), true);
    try {
        bus = Bus.get_sync (SESSION);
        serve_desktop ();
    } catch (Error e) {
        error ("%s", e.message);
    }

    Test.add_data_func ("/service/plugins", () => test_plugins (program));
    Test.add_data_func ("/service/supervised", () => test_supervised (program));
    Test.add_data_func ("/service/restarts", () => test_restarts (program));
    bus.exit_on_close = false;
    return Test.run ();
}
