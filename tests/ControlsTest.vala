/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * The stand-ins' side outside the sandbox, against gala, UPower and BlueZ answered by this test on a private bus.
 */

using PanelPlugins;

private TestDBus test_bus;
private DBusConnection bus;
private DBusConnection server;

/* What the fake services were told, and what they have */
private GenericArray<string> told;
private int monitors = 2;
private bool on_battery = false;
private bool has_adapter = true;
private bool powered = false;

private Variant? answer (string member, Variant? body) {
    switch (member) {
        case "GetNMonitors":
            return new Variant ("(i)", monitors);
        case "GetMonitorName":
            return new Variant ("(s)", body.get_child_value (0).get_int32 () == 0 ? "eDP-1" : "DP-1");
        case "GetGlobalBrightness":
            return new Variant ("(d)", 0.5);
        case "GetMonitorBrightness":
            return new Variant ("(d)", 0.8);
        case "SetGlobalBrightness":
        case "SetMonitorBrightness":
            told.add ("%s %s".printf (member, body.print (false)));
            return new Variant ("()");
        case "Get":
            if (body.get_child_value (1).get_string () == "OnBattery") {
                return new Variant ("(v)", new Variant.boolean (on_battery));
            }
            return new Variant.parsed ("(<[{'Profile': <'power-saver'>}, {'Profile': <'balanced'>}]>,)");
        case "Set":
            told.add ("Set %s %s".printf (body.get_child_value (1).get_string (),
                                          body.get_child_value (2).get_variant ().print (false)));
            return new Variant ("()");
        case "GetWindowThumbnail":
            told.add ("Thumbnail %s".printf (body.print (false)));
            return new Variant.parsed ("(@ay [0x50, 0x4e, 0x47],)");
        case "Lock":
            told.add ("Lock");
            return new Variant ("()");
        case "GetWindows":
            return new Variant.parsed (
                "([(@t 7, {'wm-class': <'org.gnome.Notes'>, 'title': <'Shopping'>}), (@t 9, @a{sv} {})],)");
        case "FocusWindow":
            told.add ("Focus %s".printf (body.print (false)));
            return new Variant ("()");
        case "GetManagedObjects":
            if (!has_adapter) {
                return new Variant.parsed ("(@a{oa{sa{sv}}} {},)");
            }
            return new Variant.parsed (
                "({objectpath '/org/bluez/hci0': {'org.bluez.Adapter1': {'Powered': <%b>}}, " +
                "objectpath '/org/bluez/hci0/dev': {'org.bluez.Device1': @a{sv} {}}},)", powered);
        default:
            return null;
    }
}

private string ask (string what, string[] arguments = {}) {
    var loop = new MainLoop ();
    string result = "";
    Controls.run.begin (what, arguments, (obj, async_result) => {
        try {
            result = Controls.run.end (async_result);
        } catch (Error e) {
            result = "error: " + e.message;
        }
        loop.quit ();
    });
    loop.run ();
    return result;
}

private string last () {
    return told.length == 0 ? "" : told[told.length - 1];
}

private void test_brightness () {
    assert_cmpint (Controls.next_brightness (50, "40%"), EQ, 40);
    assert_cmpint (Controls.next_brightness (50, "+5%"), EQ, 55);
    assert_cmpint (Controls.next_brightness (50, "5%-"), EQ, 45);
    assert_cmpint (Controls.next_brightness (3, "-10"), EQ, 1);
    assert_cmpint (Controls.next_brightness (3, "0"), EQ, 1);
    assert_cmpint (Controls.next_brightness (3, "off"), EQ, -1);
    assert_cmpint (Controls.next_brightness (3, "200%"), EQ, -1);

    assert_cmpstr (ask ("brightness"), EQ, "50");
    assert_cmpstr (ask ("brightness", { "--no-osd", "--monitor", "DP-1" }), EQ, "80");
    assert_cmpstr (ask ("brightness", { "--monitor", "DP-1", "30%" }), EQ, "30");
    assert_cmpstr (last (), EQ, "SetMonitorBrightness (1, 0.29999999999999999)");
    assert_cmpstr (ask ("brightness", { "--monitor", "nowhere", "+10%" }), EQ, "60");
    assert_true (last ().has_prefix ("SetGlobalBrightness"));
    assert_cmpstr (ask ("brightness", { "off" }), EQ, "error: only a percentage");

    monitors = 0;
    assert_true (ask ("brightness").has_prefix ("error: no display"));
    monitors = 2;
}

private void test_nightlight () {
    // The computer may have the settings daemon's own schema, with other defaults
    new Settings ("org.gnome.settings-daemon.plugins.color").set_uint ("night-light-temperature", 4000);
    assert_cmpstr (ask ("nightlight", { "--status" }), EQ, "{\"enabled\":false,\"temperature\":4000}");
    assert_cmpstr (ask ("nightlight"), EQ, "");
    assert_cmpstr (ask ("nightlight", { "--status" }), EQ, "{\"enabled\":true,\"temperature\":4000}");
}

private void test_profiles () {
    assert_cmpstr (ask ("profiles-list"), EQ, "power-saver\nbalanced");
    assert_cmpstr (ask ("profiles-set"), EQ, "error: no such power mode");
    assert_cmpstr (ask ("profiles-set", { "autodetect", "turbo" }), EQ, "error: no such power mode");
    assert_cmpstr (ask ("profiles-set", { "autodetect", "balanced" }), EQ, "");
    assert_cmpstr (last (), EQ, "Set ActiveProfile 'balanced'");
    assert_cmpstr (ask ("profiles-set", { "ac", "power-saver" }), EQ, "");
    assert_true (ask ("profiles-set", { "battery", "balanced" }).has_prefix ("error: only the power source"));
    on_battery = true;
    assert_cmpstr (ask ("profiles-set", { "battery", "balanced" }), EQ, "");
}

private void test_bluetooth () {
    assert_cmpstr (ask ("bluetooth", { "is-on" }), EQ, "no");
    assert_cmpstr (ask ("bluetooth", { "on" }), EQ, "");
    assert_cmpstr (last (), EQ, "Set Powered true");
    powered = true;
    assert_cmpstr (ask ("bluetooth", { "is-on" }), EQ, "yes");
    assert_cmpstr (ask ("bluetooth", { "maybe" }), EQ, "error: on, off or is-on");
    has_adapter = false;
    assert_cmpstr (ask ("bluetooth", { "off" }), EQ, "error: there is no Bluetooth here");
    assert_cmpstr (ask ("fans"), EQ, "error: not supported on Orbylis");
}

private bool focus (string pattern, bool titles) {
    var loop = new MainLoop ();
    var found = false;
    Controls.focus.begin (pattern, titles, (obj, result) => {
        try {
            found = Controls.focus.end (result);
        } catch (Error e) {
            debug ("%s", e.message);
        }
        loop.quit ();
    });
    loop.run ();
    return found;
}

private void test_focus () {
    assert_true (focus ("notes", false));
    assert_cmpstr (last (), EQ, "Focus (7,)");
    // Whole words only, and titles only for a plugin that may see windows
    assert_false (focus ("note", false));
    assert_false (focus ("shopping", false));
    assert_true (focus ("shopping", true));
    assert_false (focus ("", true));
    assert_false (focus ("(", true));
    assert_false (focus (string.nfill (300, 'a'), true));
}

private void test_layouts () {
    var settings = new Settings ("org.gnome.desktop.input-sources");
    settings.set_value ("sources", new Variant.parsed ("[('xkb', 'us'), ('ibus', 'anthy'), ('xkb', 'de+nodeadkeys')]"));
    settings.set_strv ("xkb-options", { "compose:ralt" });
    settings.set_uint ("current", 0);

    var devices = ask ("layouts");
    foreach (unowned var part in new string[] { "\"layout\":\"us,de\"", "\"variant\":\",nodeadkeys\"",
                                                "\"active_layout_index\":0", "\"options\":\"compose:ralt\"" }) {
        assert_true (part in devices);
    }

    assert_cmpstr (ask ("layout-set", { "any", "1" }), EQ, "ok");
    assert_cmpuint (settings.get_uint ("current"), EQ, 2);
    assert_true ("\"active_layout_index\":1" in ask ("layouts"));
    assert_cmpstr (ask ("layout-set", { "any", "next" }), EQ, "ok");
    assert_cmpuint (settings.get_uint ("current"), EQ, 0);
    assert_cmpstr (ask ("layout-set", { "any", "prev" }), EQ, "ok");
    assert_cmpuint (settings.get_uint ("current"), EQ, 2);
    foreach (unowned var wrong in new string[] { "2", "-1", "us" }) {
        assert_cmpstr (ask ("layout-set", { "any", wrong }), EQ, "error: no such layout");
    }
    assert_cmpstr (ask ("layout-set"), EQ, "error: no such layout");

    // An input method has no place in the list
    settings.set_uint ("current", 1);
    assert_true ("\"active_layout_index\":0" in ask ("layouts"));
    settings.set_value ("sources", new Variant.parsed ("@a(ss) []"));
    assert_true ("\"layout\":\"\"" in ask ("layouts"));
    assert_cmpstr (ask ("layout-set", { "any", "next" }), EQ, "error: no such layout");
}

private void test_lock_and_font () {
    assert_cmpstr (ask ("lock"), EQ, "");
    assert_cmpstr (last (), EQ, "Lock");

    var settings = new Settings ("org.gnome.desktop.interface");
    settings.set_string ("monospace-font-name", "Cascadia Mono 10");
    assert_cmpstr (ask ("font"), EQ, "Cascadia Mono");
    assert_cmpstr (ask ("font", { "Fira Code" }), EQ, "");
    assert_cmpstr (settings.get_string ("monospace-font-name"), EQ, "Fira Code 10");
    assert_cmpstr (ask ("font", { "x\n'; y" }), EQ, "error: not a font's name");
    settings.set_string ("monospace-font-name", "Monospace");
    assert_cmpstr (ask ("font"), EQ, "Monospace");
}

private void test_wallpaper () {
    try {
        var dir = DirUtils.make_tmp ("wall-XXXXXX");
        FileUtils.set_contents (dir + "/a.png", "\x89PNG\r\n\x1a\n");
        FileUtils.set_contents (dir + "/a.txt", "text");
        Controls.set_wallpaper (dir + "/a.png", "one");
        var settings = new Settings ("org.gnome.desktop.background");
        assert_true (settings.get_string ("picture-uri").has_suffix ("/backgrounds/panel-plugin-one.png"));
        assert_cmpstr (settings.get_string ("picture-options"), EQ, "zoom");
    } catch (Error e) {
        Test.fail_printf ("%s", e.message);
    }
    try {
        var text = DirUtils.make_tmp ("wall-XXXXXX") + "/a.txt";
        FileUtils.set_contents (text, "plain text");
        Controls.set_wallpaper (text, "one");
        assert_not_reached ();
    } catch (Error e) {
        assert_cmpstr (e.message, EQ, "not an image");
    }
}

private void test_thumbnail () {
    var loop = new MainLoop ();
    var picture = "";
    Controls.thumbnail.begin (7, 5000, 1, (obj, result) => {
        try {
            picture = Controls.thumbnail.end (result);
        } catch (Error e) {
            error ("%s", e.message);
        }
        loop.quit ();
    });
    loop.run ();
    assert_cmpstr (picture, EQ, "UE5H");
    assert_cmpstr (last (), EQ, "Thumbnail (7, 1280, 16)");
}

int main (string[] args) {
    try {
        Environment.set_variable ("XDG_DATA_HOME", DirUtils.make_tmp ("data-XXXXXX"), true);
    } catch (Error e) {
        error ("%s", e.message);
    }
    Test.init (ref args);
    test_bus = new TestDBus (NONE);
    test_bus.up ();
    Environment.set_variable ("DBUS_SYSTEM_BUS_ADDRESS", test_bus.get_bus_address (), true);
    told = new GenericArray<string> ();

    try {
        bus = Bus.get_sync (SESSION);
        bus.exit_on_close = false;
        server = new DBusConnection.for_address_sync (
            test_bus.get_bus_address (),
            DBusConnectionFlags.AUTHENTICATION_CLIENT | DBusConnectionFlags.MESSAGE_BUS_CONNECTION);
        server.add_filter ((connection, message, incoming) => {
            if (!incoming || message.get_message_type () != METHOD_CALL) {
                return message;
            }

            var body = answer (message.get_member (), message.get_body ());
            if (body == null) {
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
        foreach (unowned var name in new string[] { "org.orbylis.gala.BrightnessManager",
                                                    "org.freedesktop.UPower.PowerProfiles", "org.freedesktop.UPower",
                                                    "org.bluez", "org.orbylis.gala.DesktopIntegration",
                                                    "org.freedesktop.login1" }) {
            server.call_sync ("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName",
                              new Variant ("(su)", name, 0), null, NONE, -1);
        }
    } catch (Error e) {
        error ("%s", e.message);
    }

    Test.add_func ("/controls/brightness", test_brightness);
    Test.add_func ("/controls/nightlight", test_nightlight);
    Test.add_func ("/controls/profiles", test_profiles);
    Test.add_func ("/controls/bluetooth", test_bluetooth);
    Test.add_func ("/controls/focus", test_focus);
    Test.add_func ("/controls/layouts", test_layouts);
    Test.add_func ("/controls/lock-and-font", test_lock_and_font);
    Test.add_func ("/controls/wallpaper", test_wallpaper);
    Test.add_func ("/controls/thumbnail", test_thumbnail);
    return Test.run ();
}
