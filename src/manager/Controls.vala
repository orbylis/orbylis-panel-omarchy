/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/**
 * What Omarchy's commands change on the desktop, done with Orbylis's own services for a plugin allowed to: screen
 * brightness (gala), night light (the settings daemon), power mode (UPower) and Bluetooth (BlueZ).
 */
namespace PanelPlugins.Controls {
    private const string GALA = "org.orbylis.gala.BrightnessManager";
    private const string GALA_PATH = "/org/orbylis/gala/BrightnessManager";
    private const string PROFILES = "org.freedesktop.UPower.PowerProfiles";
    private const string PROFILES_PATH = "/org/freedesktop/UPower/PowerProfiles";
    private const string WINDOWS = "org.orbylis.gala.DesktopIntegration";
    private const string WINDOWS_PATH = "/org/orbylis/gala/DesktopIntegration";
    private const int MAX_PATTERN = 200;
    private const int MAX_PICTURE = 1280;
    private const string INPUT_SCHEMA = "org.gnome.desktop.input-sources";
    /* What the Hyprland stand-in calls the one keyboard it reports */
    public const string KEYBOARD = "orbylis-keyboard";
    private const string LOGIN = "org.freedesktop.login1";
    private const string BACKGROUND_SCHEMA = "org.gnome.desktop.background";
    private const string INTERFACE_SCHEMA = "org.gnome.desktop.interface";
    private const string COLOR_SCHEMA = "org.gnome.settings-daemon.plugins.color";

    /** The answer the command prints. `what` is the command and `arguments` its words. */
    public async string run (string what, string[] arguments) throws Error {
        switch (what) {
            case "brightness":
                return yield brightness (arguments);
            case "lock":
                yield call (SYSTEM, LOGIN, "/org/freedesktop/login1/session/auto", LOGIN + ".Session", "Lock");
                return "";

            case "font":
                return font (arguments);

            case "layouts":
                return devices ();

            case "layout-set":
                return switch_layout (arguments);

            case "nightlight":
                return nightlight (arguments);
            case "profiles-list":
                return yield profiles_list ();
            case "profiles-set":
                return yield profiles_set (arguments);
            case "bluetooth":
                return yield bluetooth (arguments);
            default:
                throw new IOError.NOT_SUPPORTED ("not supported on Orbylis");
        }
    }

    /**
     * Focuses the first window whose class, as a word, matches the pattern, as Omarchy's launch-or-focus finds it.
     * Titles are matched too for a plugin that may see windows. False if there is none.
     */
    public async bool focus (string pattern, bool titles) throws Error {
        if (pattern == "" || pattern.length > MAX_PATTERN) {
            return false;
        }

        var regex = new Regex ("\\b(?:%s)\\b".printf (pattern), RegexCompileFlags.CASELESS);
        var windows = (yield call (SESSION, WINDOWS, WINDOWS_PATH, WINDOWS, "GetWindows")).get_child_value (0);
        for (size_t i = 0; i < windows.n_children (); i++) {
            var window = windows.get_child_value (i);
            var properties = new VariantDict (window.get_child_value (1));
            string? app_class = null;
            string? title = null;
            properties.lookup ("wm-class", "s", out app_class);
            properties.lookup ("title", "s", out title);
            if (app_class != null && regex.match (app_class) || titles && title != null && regex.match (title)) {
                yield call (SESSION, WINDOWS, WINDOWS_PATH, WINDOWS, "FocusWindow",
                            new Variant ("(t)", window.get_child_value (0).get_uint64 ()));
                return true;
            }
        }
        return false;
    }

    /** The settings the keyboard layouts are in, which gala applies; null where there are none */
    public Settings? input_sources () {
        var schema = SettingsSchemaSource.get_default ()?.lookup (INPUT_SCHEMA, true);
        return schema == null ? null : new Settings (INPUT_SCHEMA);
    }

    /* The XKB layouts among the sources, with where each is among all of them. Input methods are left out. */
    private void xkb_sources (Settings settings, out string[] names, out uint[] positions) {
        string[] found = {};
        uint[] at = {};
        var sources = settings.get_value ("sources");
        for (size_t i = 0; i < sources.n_children (); i++) {
            string type;
            string name;
            sources.get_child_value (i).get ("(ss)", out type, out name);
            if (type == "xkb") {
                found += name;
                at += (uint) i;
            }
        }
        names = found;
        positions = at;
    }

    private uint active_layout (Settings settings, uint[] positions) {
        var current = settings.get_uint ("current");
        for (int i = 0; i < positions.length; i++) {
            if (positions[i] == current) {
                return i;
            }
        }
        return 0;
    }

    /** What "hyprctl -j devices" says: one keyboard, with the layouts of the settings */
    private string devices () throws Error {
        var settings = input_sources ();
        if (settings == null) {
            throw new IOError.NOT_SUPPORTED ("the keyboard layouts cannot be read here");
        }

        string[] names;
        uint[] positions;
        xkb_sources (settings, out names, out positions);
        string[] layouts = {};
        string[] variants = {};
        foreach (unowned var name in names) {
            var parts = name.split ("+", 2);
            layouts += parts[0];
            variants += parts.length > 1 ? parts[1] : "";
        }

        var builder = new Json.Builder ();
        builder.begin_object ();
        foreach (unowned var empty in new string[] { "mice", "tablets", "touch", "switches" }) {
            builder.set_member_name (empty).begin_array ().end_array ();
        }
        builder.set_member_name ("keyboards").begin_array ().begin_object ()
            .set_member_name ("address").add_string_value ("0x1")
            .set_member_name ("name").add_string_value (KEYBOARD)
            .set_member_name ("model").add_string_value (settings.get_string ("xkb-model"))
            .set_member_name ("layout").add_string_value (string.joinv (",", layouts))
            .set_member_name ("variant").add_string_value (string.joinv (",", variants))
            .set_member_name ("options").add_string_value (string.joinv (",", settings.get_strv ("xkb-options")))
            .set_member_name ("active_layout_index").add_int_value (active_layout (settings, positions))
            .set_member_name ("active_keymap").add_string_value (
                names.length == 0 ? "" : names[active_layout (settings, positions)])
            .set_member_name ("capsLock").add_boolean_value (false)
            .set_member_name ("main").add_boolean_value (true)
            .end_object ().end_array ().end_object ();
        return Json.to_string (builder.get_root (), false);
    }

    /** As "hyprctl switchxkblayout DEVICE next|prev|N"; there is one keyboard, so the device does not matter */
    private string switch_layout (string[] arguments) throws Error {
        var settings = input_sources ();
        if (settings == null) {
            throw new IOError.NOT_SUPPORTED ("the keyboard layouts cannot be changed here");
        }

        string[] names;
        uint[] positions;
        xkb_sources (settings, out names, out positions);
        var wanted = arguments.length > 0 ? arguments[arguments.length - 1] : "";
        var active = (int) active_layout (settings, positions);
        int index = -1;
        if (wanted == "next" || wanted == "prev") {
            index = positions.length == 0 ? -1 : (active + (wanted == "next" ? 1 : positions.length - 1)) % positions.length;
        } else if (wanted == "" || !int.try_parse (wanted, out index)) {
            index = -1;
        }
        if (index < 0 || index >= positions.length) {
            throw new IOError.INVALID_ARGUMENT ("no such layout");
        }

        settings.set_uint ("current", positions[index]);
        return "ok";
    }

    private Settings settings_for (string schema_id) throws Error {
        if (SettingsSchemaSource.get_default ()?.lookup (schema_id, true) == null) {
            throw new IOError.NOT_SUPPORTED ("that cannot be changed here");
        }
        return new Settings (schema_id);
    }

    /** The monospace font's family, or sets it, keeping its size */
    private string font (string[] arguments) throws Error {
        var settings = settings_for (INTERFACE_SCHEMA);
        var current = settings.get_string ("monospace-font-name");
        var space = current.last_index_of_char (' ');
        var sized = space > 0 && int.parse (current.substring (space + 1)) > 0;
        if (arguments.length == 0) {
            return sized ? current.substring (0, space) : current;
        }

        var family = arguments[0].strip ();
        if (!Regex.match_simple ("^[\\p{L}\\p{N} ._-]{1,100}$", family)) {
            throw new IOError.INVALID_ARGUMENT ("not a font's name");
        }
        settings.set_string ("monospace-font-name", sized ? family + current.substring (space) : family);
        return "";
    }

    /** Makes a copy of an image the wallpaper, one copy for each plugin, so that it stays what was chosen */
    public void set_wallpaper (string path, string id) throws Error {
        var source = File.new_for_path (path);
        var type = source.query_info (FileAttribute.STANDARD_CONTENT_TYPE, NONE).get_content_type ();
        if (type == null || !ContentType.is_mime_type (type, "image/*")) {
            throw new IOError.INVALID_ARGUMENT ("not an image");
        }

        var settings = settings_for (BACKGROUND_SCHEMA);
        var folder = Path.build_filename (Environment.get_user_data_dir (), "backgrounds");
        DirUtils.create_with_parents (folder, 0700);
        var dot = path.last_index_of_char ('.');
        var suffix = dot > path.last_index_of_char ('/') ? path.substring (dot) : "";
        var copy = File.new_for_path (Path.build_filename (folder, "panel-plugin-" + id + suffix));
        source.copy (copy, OVERWRITE);
        settings.set_string ("picture-uri", copy.get_uri ());
        if (settings.settings_schema.has_key ("picture-uri-dark")) {
            settings.set_string ("picture-uri-dark", copy.get_uri ());
        }
        settings.set_string ("picture-options", "zoom");
    }

    /** A window's picture as PNG, in base64, no larger than asked for. Gala answers this service only. */
    public async string thumbnail (uint64 uid, int width, int height) throws Error {
        var reply = yield call (SESSION, WINDOWS, WINDOWS_PATH, WINDOWS, "GetWindowThumbnail",
                                new Variant ("(tii)", uid, width.clamp (16, MAX_PICTURE), height.clamp (16, MAX_PICTURE)));
        return Base64.encode (reply.get_child_value (0).get_data_as_bytes ().get_data ());
    }

    private async Variant call (BusType type, string name, string path, string iface, string method,
                                Variant? parameters = null) throws Error {
        var bus = yield Bus.get (type);
        return yield bus.call (name, path, iface, method, parameters, null, NONE, 5000);
    }

    /** The new brightness of a display after "40%", "+5%" or "5%-"; -1 if it is none of these */
    public int next_brightness (int current, string value) {
        var text = value.replace ("%", "");
        var sign = 0;
        if (text.has_prefix ("+") || text.has_suffix ("+")) {
            sign = 1;
        } else if (text.has_prefix ("-") || text.has_suffix ("-")) {
            sign = -1;
        }

        uint number;
        if (!uint.try_parse (text.replace ("+", "").replace ("-", ""), out number) || number > 100) {
            return -1;
        }

        // Never all the way dark
        return (sign == 0 ? (int) number : current + sign * (int) number).clamp (1, 100);
    }

    /* Omarchy's words: [--no-osd] [--monitor NAME] [value] */
    private async string brightness (string[] arguments) throws Error {
        string? monitor = null;
        string? value = null;
        for (int i = 0; i < arguments.length; i++) {
            if (arguments[i] == "--monitor" && i + 1 < arguments.length) {
                monitor = arguments[++i];
            } else if (!arguments[i].has_prefix ("--")) {
                value = arguments[i];
            }
        }

        // A display gala does not know by this name is taken to mean all of them
        var index = -1;
        var count = (yield call (SESSION, GALA, GALA_PATH, GALA, "GetNMonitors")).get_child_value (0).get_int32 ();
        if (count == 0) {
            throw new IOError.NOT_SUPPORTED ("no display here has a brightness to set");
        }
        for (int i = 0; monitor != null && i < count; i++) {
            var name = yield call (SESSION, GALA, GALA_PATH, GALA, "GetMonitorName", new Variant ("(i)", i));
            if (name.get_child_value (0).get_string () == monitor) {
                index = i;
            }
        }

        var reply = index < 0 ? yield call (SESSION, GALA, GALA_PATH, GALA, "GetGlobalBrightness") :
                    yield call (SESSION, GALA, GALA_PATH, GALA, "GetMonitorBrightness", new Variant ("(i)", index));
        var current = (int) Math.round (reply.get_child_value (0).get_double () * 100);
        if (value == null) {
            return current.to_string ();
        }

        var next = next_brightness (current, value);
        if (next < 0) {
            throw new IOError.NOT_SUPPORTED ("only a percentage");
        }
        if (index < 0) {
            yield call (SESSION, GALA, GALA_PATH, GALA, "SetGlobalBrightness", new Variant ("(d)", next / 100.0));
        } else {
            yield call (SESSION, GALA, GALA_PATH, GALA, "SetMonitorBrightness", new Variant ("(id)", index, next / 100.0));
        }
        return next.to_string ();
    }

    private string nightlight (string[] arguments) throws Error {
        var source = SettingsSchemaSource.get_default ();
        if (source == null || source.lookup (COLOR_SCHEMA, true) == null) {
            throw new IOError.NOT_SUPPORTED ("there is no night light here");
        }

        var settings = new Settings (COLOR_SCHEMA);
        if ("--status" in arguments) {
            return "{\"enabled\":%s,\"temperature\":%u}".printf (
                settings.get_boolean ("night-light-enabled").to_string (), settings.get_uint ("night-light-temperature"));
        }
        settings.set_boolean ("night-light-enabled", !settings.get_boolean ("night-light-enabled"));
        Settings.sync ();
        return "";
    }

    private async Variant property (string name, string path, string iface, string member) throws Error {
        var reply = yield call (SYSTEM, name, path, "org.freedesktop.DBus.Properties", "Get",
                                new Variant ("(ss)", iface, member));
        return reply.get_child_value (0).get_variant ();
    }

    private async string[] profiles () throws Error {
        var all = yield property (PROFILES, PROFILES_PATH, PROFILES, "Profiles");
        string[] names = {};
        for (size_t i = 0; i < all.n_children (); i++) {
            var name = all.get_child_value (i).lookup_value ("Profile", VariantType.STRING);
            if (name != null) {
                names += name.get_string ();
            }
        }
        return names;
    }

    private async string profiles_list () throws Error {
        return string.joinv ("\n", yield profiles ());
    }

    /* "[ac|battery|autodetect] PROFILE": Omarchy remembers one for each source; here only the current one is set */
    private async string profiles_set (string[] arguments) throws Error {
        if (arguments.length == 0 || !(arguments[arguments.length - 1] in yield profiles ())) {
            throw new IOError.INVALID_ARGUMENT ("no such power mode");
        }

        if (arguments[0] == "ac" || arguments[0] == "battery") {
            var on_battery = yield property ("org.freedesktop.UPower", "/org/freedesktop/UPower",
                                             "org.freedesktop.UPower", "OnBattery");
            if (on_battery.get_boolean () != (arguments[0] == "battery")) {
                throw new IOError.NOT_SUPPORTED ("only the power source in use can be set");
            }
        }

        yield call (SYSTEM, PROFILES, PROFILES_PATH, "org.freedesktop.DBus.Properties", "Set",
                    new Variant ("(ssv)", PROFILES, "ActiveProfile", new Variant.string (arguments[arguments.length - 1])));
        return "";
    }

    /* "on", "off" or "is-on", for every adapter */
    private async string bluetooth (string[] arguments) throws Error {
        var verb = arguments.length == 1 ? arguments[0] : "";
        if (verb != "on" && verb != "off" && verb != "is-on") {
            throw new IOError.INVALID_ARGUMENT ("on, off or is-on");
        }

        var objects = (yield call (SYSTEM, "org.bluez", "/", "org.freedesktop.DBus.ObjectManager",
                                   "GetManagedObjects")).get_child_value (0);
        var on = false;
        var found = false;
        for (size_t i = 0; i < objects.n_children (); i++) {
            var object = objects.get_child_value (i);
            var adapter = object.get_child_value (1).lookup_value ("org.bluez.Adapter1", null);
            if (adapter == null) {
                continue;
            }

            found = true;
            if (verb == "is-on") {
                var powered = adapter.lookup_value ("Powered", VariantType.BOOLEAN);
                on = on || (powered != null && powered.get_boolean ());
            } else {
                yield call (SYSTEM, "org.bluez", object.get_child_value (0).get_string (),
                            "org.freedesktop.DBus.Properties", "Set",
                            new Variant ("(ssv)", "org.bluez.Adapter1", "Powered", new Variant.boolean (verb == "on")));
            }
        }

        if (!found) {
            throw new IOError.NOT_SUPPORTED ("there is no Bluetooth here");
        }
        return verb == "is-on" ? (on ? "yes" : "no") : "";
    }
}
