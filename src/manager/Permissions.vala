/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

public class PanelPlugins.Folder : Object {
    /** Below the home folder */
    public string path { get; construct; }
    public bool write { get; construct; }

    public Folder (string path, bool write) {
        Object (path: path, write: write);
    }
}

/**
 * What a plugin may do beyond drawing itself, as the user approved it. Kept in
 * ~/.config/orbylis-desktop/panel-plugins/<id>.json, which no sandboxed plugin can write.
 */
public class PanelPlugins.Permissions : Object {
    public bool network { get; set; }
    public bool system_monitor { get; set; }
    public bool windows { get; set; }
    /** Read what was copied elsewhere; copying needs no permission */
    public bool clipboard { get; set; }
    /** See pictures of open windows */
    public bool previews { get; set; }
    public bool full_access { get; set; }
    /** Change brightness, night light, power mode and Bluetooth */
    public bool controls { get; set; }
    /** See which apps are installed, beyond those of the system image, and open them */
    public bool apps { get; set; }
    public GenericArray<Folder> folders = new GenericArray<Folder> ();
    public GenericArray<string> session_bus = new GenericArray<string> ();
    public GenericArray<string> system_bus = new GenericArray<string> ();

    // Talking to any of these is a way out of the sandbox
    private const string[] ESCAPES = {
        "org.freedesktop.DBus", "org.freedesktop.systemd1", "org.freedesktop.Flatpak", "ca.desrt.dconf",
        "org.gtk.vfs", "org.gnome.SessionManager", "org.gnome.Shell", "org.gnome.Mutter", "org.orbylis",
        "io.elementary", "org.freedesktop.impl.portal", "org.freedesktop.PolicyKit1", "org.freedesktop.secrets"
    };

    // Keys, passwords, browser and app data, and the plugins' own settings: never given to a plugin, nor any folder that
    // holds one of them. A plugin that must have these needs full access, which the user chooses by name.
    private const string[] PRIVATE = {
        ".ssh", ".gnupg", ".password-store", ".aws", ".azure", ".kube", ".docker", ".netrc", ".git-credentials",
        ".config/gh", ".config/gcloud", ".config/orbylis-desktop", ".config/google-chrome", ".config/chromium",
        ".config/BraveSoftware", ".mozilla", ".thunderbird", ".var", ".local/share/keyrings", ".local/share/kwalletd",
        ".local/state/orbylis-panel-plugins", ".local/state/omarchy"
    };

    // Folders that hold what runs, or what decides what may run: never writable by a plugin
    private const string[] PROTECTED = { ".config/omarchy" };

    public static Permissions load (string path) {
        var permissions = new Permissions ();
        try {
            var parser = new Json.Parser ();
            parser.load_from_file (path);
            var root = parser.get_root ();
            if (root != null && root.get_node_type () == OBJECT) {
                permissions.read (root.get_object ());
            }
        } catch (Error e) {
            if (!(e is FileError.NOENT)) {
                warning ("Could not read %s, allowing nothing: %s", path, e.message);
            }
        }

        return permissions;
    }

    private void read (Json.Object root) {
        network = get_bool (root, "network");
        system_monitor = get_bool (root, "system_monitor");
        windows = get_bool (root, "windows");
        clipboard = get_bool (root, "clipboard");
        previews = get_bool (root, "previews");
        full_access = get_bool (root, "full_access");
        controls = get_bool (root, "controls");
        apps = get_bool (root, "apps");

        foreach (var node in get_array (root, "folders")) {
            if (node.get_node_type () != OBJECT) {
                continue;
            }

            var object = node.get_object ();
            var path = object.has_member ("path") ? object.get_member ("path") : null;
            if (path == null || path.get_value_type () != typeof (string)) {
                continue;
            }

            var relative = relative_folder (path.get_string ());
            var write = get_bool (object, "write");
            if (relative != null && !is_private (relative) && (!write || may_write (relative))) {
                folders.add (new Folder (relative, write));
            } else {
                warning ("Not allowing the folder %s", path.get_string ());
            }
        }

        read_names (root, "session_bus", session_bus);
        read_names (root, "system_bus", system_bus);
    }

    private static void read_names (Json.Object root, string member, GenericArray<string> names) {
        foreach (var node in get_array (root, member)) {
            if (node.get_value_type () == typeof (string) && is_allowed_name (node.get_string ())) {
                names.add (node.get_string ());
            } else {
                warning ("Not allowing a D-Bus name in %s", member);
            }
        }
    }

    private static bool get_bool (Json.Object object, string member) {
        var node = object.has_member (member) ? object.get_member (member) : null;
        return node != null && node.get_value_type () == typeof (bool) && node.get_boolean ();
    }

    private static List<unowned Json.Node> get_array (Json.Object object, string member) {
        var node = object.has_member (member) ? object.get_member (member) : null;
        return node != null && node.get_node_type () == ARRAY ? node.get_array ().get_elements () :
               new List<unowned Json.Node> ();
    }

    /** "~/a/b" as "a/b"; null for anything that is not a folder strictly below the home folder */
    public static string? relative_folder (string path) {
        if (!path.has_prefix ("~/")) {
            return null;
        }

        string[] parts = {};
        foreach (unowned var part in path.substring (2).split ("/")) {
            if (part == "..") {
                return null;
            }

            if (part != "" && part != ".") {
                parts += part;
            }
        }

        return parts.length == 0 ? null : string.joinv ("/", parts);
    }

    public static bool is_private (string relative) {
        foreach (unowned var dir in PRIVATE) {
            if (relative == dir || relative.has_prefix (dir + "/") || dir.has_prefix (relative + "/")) {
                return true;
            }
        }

        return false;
    }

    public static bool may_write (string relative) {
        if (is_private (relative)) {
            return false;
        }


        // Dot folders configure the session; of them only a plugin's own corner of cache and data may be written
        if (relative.has_prefix (".") && !relative.has_prefix (".cache/") && !relative.has_prefix (".local/share/")) {
            return false;
        }

        foreach (unowned var dir in new string[] { ".local/share/applications", ".local/share/dbus-1", ".local/share/systemd",
                                                   ".local/share/flatpak" }) {
            if (relative == dir || relative.has_prefix (dir + "/")) {
                return false;
            }
        }

        foreach (unowned var dir in PROTECTED) {
            if (relative == dir || relative.has_prefix (dir + "/") || dir.has_prefix (relative + "/")) {
                return false;
            }
        }

        return true;
    }

    public static bool is_allowed_name (string name) {
        // One trailing ".*" only for media players, which have no fixed names
        if (name == "org.mpris.MediaPlayer2.*") {
            return true;
        }

        if (!DBus.is_name (name) || name.has_prefix (":")) {
            return false;
        }

        foreach (unowned var escape in ESCAPES) {
            if (name == escape || name.has_prefix (escape + ".")) {
                return false;
            }
        }

        return true;
    }
}
