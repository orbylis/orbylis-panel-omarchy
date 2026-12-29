/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/**
 * The theme files Omarchy's kit reads: colors.toml from the desktop's light or dark style and accent color, and a
 * shell.toml that gives panels the Orbylis look. The kit watches them, so plugins follow a change at once.
 *
 * Under the Stained Glass theme shell.toml also asks for glass: the kit's panels and menus turn see-through, take a
 * little of the accent color and ask the compositor to blur what is behind them. Never under high contrast.
 *
 * Under the Tokyo theme both files take its palette, the accent becomes that theme's hue of it, and shell.toml asks
 * for square corners and no bevels or shadows.
 */
public class PanelPlugins.Theme : Object {
    public string dir { get; construct; }

    private bool dark = false;
    private string accent = "#3689e6";
    private string theme = "watson";
    private bool high_contrast = false;

    private const string APPEARANCE = "org.freedesktop.appearance";
    private const string DESKTOP = "org.orbylis.settings-daemon.interface";

    public Theme (string dir) {
        Object (dir: dir);
    }

    public async void start () {
        DirUtils.create_with_parents (dir, 0700);
        write ();

        try {
            var bus = yield Bus.get (BusType.SESSION);
            bus.signal_subscribe ("org.freedesktop.portal.Desktop", "org.freedesktop.portal.Settings", "SettingChanged",
                                  "/org/freedesktop/portal/desktop", null, NONE,
                                  (c, sender, path, iface, name, parameters) => {
                var space = parameters.get_child_value (0).get_string ();
                var key = parameters.get_child_value (1).get_string ();
                if (apply (space, key, parameters.get_child_value (2).get_variant ())) {
                    write ();
                }
            });

            var reply = yield bus.call ("org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop",
                                        "org.freedesktop.portal.Settings", "ReadAll",
                                        new Variant ("(^as)", new string[] { APPEARANCE, DESKTOP }),
                                        new VariantType ("(a{sa{sv}})"), NONE, 5000);
            var all = reply.get_child_value (0);
            for (size_t i = 0; i < all.n_children (); i++) {
                var space = all.get_child_value (i).get_child_value (0).get_string ();
                var settings = all.get_child_value (i).get_child_value (1);
                for (size_t j = 0; j < settings.n_children (); j++) {
                    var entry = settings.get_child_value (j);
                    apply (space, entry.get_child_value (0).get_string (), entry.get_child_value (1).get_variant ());
                }
            }
            write ();
        } catch (Error e) {
            debug ("No desktop style to follow: %s", e.message);
        }
    }

    private bool apply (string space, string key, Variant value) {
        if (space == DESKTOP) {
            if (key == "theme" && value.is_of_type (VariantType.STRING)) {
                theme = value.get_string ();
                return true;
            }
            return false;
        }

        if (space != APPEARANCE) {
            return false;
        }

        if (key == "contrast" && value.is_of_type (VariantType.UINT32)) {
            high_contrast = value.get_uint32 () == 1;
            return true;
        }

        if (key == "color-scheme" && value.is_of_type (VariantType.UINT32)) {
            dark = value.get_uint32 () == 1;
            return true;
        }

        if (key == "accent-color" && value.is_of_type (new VariantType ("(ddd)"))) {
            double red, green, blue;
            value.get ("(ddd)", out red, out green, out blue);
            if (red >= 0 && red <= 1 && green >= 0 && green <= 1 && blue >= 0 && blue <= 1) {
                accent = "#%02x%02x%02x".printf ((uint) (red * 255), (uint) (green * 255), (uint) (blue * 255));
                return true;
            }
        }

        return false;
    }

    /* A quiet border like a popover's, and the accent color for what is chosen or has the keyboard */
    public const string SHELL = """[popups]
border = "foreground"
border-alpha = 0.18

[menu]
border = "foreground"
border-alpha = 0.18
selected-background = "accent"
selected-background-alpha = 0.18

[tooltip]
background = "#1a1a1a"
background-alpha = 0.9
text = "#ffffff"
border-alpha = 0

[controls]
normal-border-alpha = 0.18
selected-color = "accent"
selected-fill-alpha = 0.22
focus-color = "foreground"
focus-border = "foreground"
focus-border-width = 1
focus-border-alpha = 0.8
""";

    /* How solid a glass panel is and how much of the accent it takes: the values of the desktop's stylesheet */
    private const string GLASS = """
[glass]
alpha = 0.75
stain = 0.1
""";

    /* Tokyo Night, and the day version of it */
    private struct Palette {
        unowned string side;
        unowned string card;
        unowned string field;
        unowned string line;
        unowned string text;
        unowned string dim;
        unowned string selection;
        unowned string on_accent;
    }

    private static Palette tokyo (bool dark, bool high_contrast) {
        Palette p = dark
            ? Palette () { side = "#16161e", card = "#222436", field = "#1a1b26", line = "#3b4261", text = "#c0caf5",
                           dim = "#a9b1d6", selection = "#283457", on_accent = "#16161e" }
            : Palette () { side = "#d0d5e3", card = "#ececf1", field = "#e1e2e7", line = "#a8aecb", text = "#343b58",
                           dim = "#4c5478", selection = "#b7c1e3", on_accent = "#ffffff" };
        /* Stronger text and lines, the same shape */
        if (high_contrast) {
            p.line = p.dim;
            p.text = dark ? "#ffffff" : "#000000";
            p.dim = p.text;
        }
        return p;
    }

    /* The elementary accent colors as the desktop sends them, and what each is under Tokyo by day and by night */
    private const string[] ACCENTS = {
        "#ed5353", "#b63737", "#f7768e", // strawberry
        "#ffa154", "#9a5000", "#ff9e64", // orange
        "#f9c440", "#7c6037", "#e0af68", // banana
        "#68b723", "#526c35", "#9ece6a", // lime
        "#28bca3", "#0e715d", "#73daca", // mint
        "#3689e6", "#2563ba", "#7aa2f7", // blueberry
        "#a56de2", "#7847bd", "#bb9af7", // grape
        "#de3e80", "#c5005f", "#ff75a0", // bubblegum
        "#8a715e", "#7a5c48", "#c0a18a", // cocoa
        "#667885", "#5c638a", "#8a91b8", // slate
        "#e7c591", "#756244", "#cfb99a"  // latte
    };

    /* The Tokyo hue of the elementary accent nearest to this color, as Granite picks it */
    public static unowned string tokyo_accent (bool dark, string accent) {
        var nearest = 0;
        var best = int.MAX;
        for (var i = 0; i < ACCENTS.length; i += 3) {
            var distance = 0;
            for (var c = 1; c < 7; c += 2) {
                var difference = hex (ACCENTS[i], c) - hex (accent, c);
                distance += difference * difference;
            }
            if (distance < best) {
                best = distance;
                nearest = i;
            }
        }
        return ACCENTS[nearest + (dark ? 2 : 1)];
    }

    private static int hex (string color, int at) {
        return color[at].xdigit_value () * 16 + color[at + 1].xdigit_value ();
    }

    /* Solid, with a line round each surface; [controls] are Omarchy's own values for Tokyo Night, and [square] is what
     * the host and the kit add */
    private static string tokyo_shell (bool dark, bool high_contrast) {
        var p = tokyo (dark, high_contrast);
        return """[popups]
border = "%1$s"
border-alpha = 1

[menu]
border = "%1$s"
border-alpha = 1
selected-background = "%2$s"
selected-background-alpha = 1
selected-text = "foreground"

[tooltip]
background = "%3$s"
background-alpha = 1
text = "%4$s"
border = "%1$s"
border-alpha = 1

[controls]
normal-color = "%7$s"
normal-border = "%7$s"
normal-fill-alpha = 0.04
normal-border-alpha = %8$s
hover-cursor-color = "%7$s"
hover-cursor-border = "%7$s"
hover-cursor-fill-alpha = 0.08
hover-cursor-border-alpha = %9$s
focus-color = "%7$s"
focus-border = "%7$s"
focus-fill-alpha = 0.08
focus-border-width = 1
focus-border-alpha = %9$s
selected-color = "%7$s"
selected-fill-alpha = 0.18
selected-border-width = 0

[square]
corners = true
field = "%5$s"
line = "%1$s"
selection = "%2$s"
on-accent = "%6$s"
""".printf (p.line, p.selection, p.side, p.text, p.field, p.on_accent, p.dim,
            high_contrast ? "1" : "0.4", high_contrast ? "1" : "0.25");
    }

    public static string shell (string theme, bool dark = false, bool high_contrast = false) {
        if (theme == "tokyo") {
            return tokyo_shell (dark, high_contrast);
        }
        return theme == "stained-glass" && !high_contrast ? SHELL + GLASS : SHELL;
    }

    public static string colors (bool dark, string accent, string theme = "watson", bool high_contrast = false) {
        if (theme == "tokyo") {
            var p = tokyo (dark, high_contrast);
            return format ({
                { "mode", dark ? "dark" : "light" },
                { "accent", tokyo_accent (dark, accent) },
                { "selection", p.selection },
                { "muted", p.dim },
                { "background", p.card },
                { "foreground", p.text },
                { "urgent", dark ? "#f7768e" : "#b63737" },
                { "red", dark ? "#f7768e" : "#b63737" },
                { "orange", dark ? "#ff9e64" : "#9a5000" },
                { "yellow", dark ? "#e0af68" : "#7c6037" },
                { "green", dark ? "#9ece6a" : "#526c35" },
                { "cyan", dark ? "#73daca" : "#0e715d" },
                { "blue", dark ? "#7aa2f7" : "#2563ba" },
                { "magenta", dark ? "#bb9af7" : "#7847bd" }
            });
        }

        return format ({
            { "mode", dark ? "dark" : "light" },
            { "accent", accent },
            { "selection", dark ? "#4d4d4d" : "#d4d4d4" },
            { "muted", dark ? "#95a3ab" : "#667885" },
            { "background", dark ? "#333333" : "#fafafa" },
            { "foreground", dark ? "#fafafa" : "#333333" },
            { "urgent", dark ? "#ed5353" : "#c6262e" },
            { "red", dark ? "#ed5353" : "#c6262e" },
            { "orange", dark ? "#ffa154" : "#cc3b02" },
            { "yellow", dark ? "#ffe16b" : "#ad5f00" },
            { "green", dark ? "#9bdb4d" : "#3a9104" },
            { "cyan", dark ? "#43d6b5" : "#007367" },
            { "blue", dark ? "#64baff" : "#0d52bf" },
            { "magenta", dark ? "#cd9ef7" : "#7a36b1" }
        });
    }

    private static string format (string[,] values) {
        var text = new StringBuilder ();
        for (int i = 0; i < values.length[0]; i++) {
            text.append_printf ("%s = \"%s\"\n", values[i, 0], values[i, 1]);
        }
        return text.str;
    }

    private void write () {
        try {
            FileUtils.set_contents (Path.build_filename (dir, "colors.toml"), colors (dark, accent, theme, high_contrast));
            FileUtils.set_contents (Path.build_filename (dir, "shell.toml"), shell (theme, dark, high_contrast));
        } catch (FileError e) {
            warning ("Could not write the theme: %s", e.message);
        }
    }
}
