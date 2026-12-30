# orbylis-panel-omarchy

Omarchy bar plugins in Wingpanel. **Not ready to ship:** nothing packages or enables this yet.

## Installing
`omarchy plugin catalog|list|add|update|remove|enable|disable|move|set|allow` (`store/omarchy`), which Software also runs. `add`
takes a marketplace id (installed at the commit the marketplace verified, else validated) or a git https address;
`update` takes the newest commit, as Omarchy does, and holds one that asks for more than before until `--approve`.
Accounts a parent supervises cannot add or update plugins.

Some places are never granted: keys and passwords, browser and app data, and any folder that holds them, such as
`~/.config` or `~/.local/share`. Only full access reaches them.

## Look
Plugins use Omarchy's kit, which the host themes: the desktop's light or dark style and accent color, Inter, popover
corners and borders. Under the Tokyo theme they take its palette, with its hue of the accent color, and square flat
surfaces. A plugin that hard-codes its own colors, corners or font keeps them.

## Sandbox
Each plugin runs in its own `bubblewrap` sandbox: `/usr` and its own folder read-only, a state folder as its home, no
network, no D-Bus, and a Wayland security context that is granted layer-shell and `orbylis_panel_attach_v1` only. More
is given by `~/.config/orbylis-desktop/panel-plugins/<id>.json`:

    {"network": false, "system_monitor": false, "windows": false, "clipboard": false, "full_access": false,
     "folders": [{"path": "~/.claude", "write": false}], "session_bus": [], "system_bus": []}

`orbylis-panel-plugins --scan <plugin folder>` proposes such a file from the code. `full_access` removes the sandbox and
is ignored for accounts a parent supervises. Outside the sandbox a plugin can only ask the broker on its
`broker.sock` to show a notification, open a web or mail address, or open a terminal that runs a command inside the
same sandbox.

Without `clipboard` a plugin can copy but not read what was copied, which includes pasting into its own fields. Mutter
enforces this (`orbylis-mutter` patch `0011`), by the plugin's security context.

Limits: with `network` the plugin also reaches services on localhost; with `system_monitor` it sees every process.

## Parts
- `src/manager`: `org.orbylis.PanelPlugins`, started over D-Bus. Reads `~/.config/omarchy/shell.json` and
  `plugins/<id>/manifest.json`, runs one host per widget and talks to it over a socket in
  `$XDG_RUNTIME_DIR/orbylis-panel-plugins/`. It registers each widget with Wingpanel's `org.orbylis.PanelIndicators`
  service (`src/manager/Wingpanel.vala`), which keeps an empty place for it in the panel, in the bar's order, and decides
  which popover or plugin panel is open. Wingpanel starts the manager.
- `src/sandbox`: `orbylis-panel-sandbox`, which sets up the security context and runs bubblewrap.
- `host`: Quickshell at Omarchy's pinned commit plus the `Orbylis.Panel` QML module, and `shell/shell.qml`.
  The host draws the widget over its slot; gala keeps that surface with the panel (`attach_to_panel`).
- `third_party`: Quickshell `2b4501a` with the patches beside it applied (LGPL-3.0), and Omarchy 4.6.3's
  `shell/Ui` and `shell/Commons` (MIT). The latter differ from upstream, so reapply on an Omarchy update:
  `KeyboardPanel.qml` leaves the bar strip to the windows beneath, the controls look like the desktop's (bevels,
  shadows, focus ring and colors come from `Orbylis.Draw` in `orbylis-qt-quick`; `Elementary.qml` tells it the style), and
  under the Stained Glass theme panels and menus are glass (`Color.glassed`, `PopupCard.qml`, `KeyboardPanel.qml`), and
  under Tokyo the controls are square and flat (`Color.square`, `Elementary.qml`, `Button`, `FocusRing`, `TextField`,
  `ToggleSwitch`, `PanelSlider`, `MultiSelect`, `Dropdown`, `SearchableDropdown`).

## What plugins find inside
`qs.Ui` and `qs.Commons` are Omarchy's own. `colors.toml` is written from the desktop's light or dark style and accent
color. Under Tokyo `shell.toml` has a `[square]` section. Under Stained Glass `shell.toml` also asks for glass, except under high contrast. `$OMARCHY_PATH/bin`, on `PATH`, has stand-ins for the commands plugins run (notifications, terminals, links);
the others are not there.

## Omarchy's menu
`omarchy-menu` opens the Orbylis screen that matches the part of the menu asked for (`src/manager/Menu.vala`): the app
launcher, quick settings or a System Settings page. `omarchy-menu-select` shows a list to pick from, in the plugin's own
host. A plugin cannot add to either.

A plugin that asks for Omarchy's emoji picker gets GTK's emoji chooser in a window of its own, which copies what
you choose. One that opens Hyprland's input,
key binding or monitor file in the editor gets the matching System Settings page.

## Panels, overlays and menus
A plugin with one of these is enabled by the `plugins` list of `shell.json` (or by being in the bar). Show it with
`omarchy-shell shell toggle <id> [payload]`, which a keyboard shortcut can run. The `bar` kind is not supported.

## The computer's settings and apps

A plugin allowed to (`controls`) changes brightness, night light, power mode, keyboard layout, wallpaper, monospace font and Bluetooth, and locks the screen, through Omarchy's command
names; one allowed `apps` sees the apps the user installed (the system image's are visible to every plugin) and opens
them, by name only: no files or arguments of its choosing. A plugin
can open a file it can see in the text editor, and update or remove itself.

## Windows

A plugin allowed to see windows lists, focuses and closes them, through `Quickshell.Hyprland` and `ToplevelManager`, which
our copy of Quickshell feeds from the stand-in (our mutter has no window-list protocol). One also allowed `previews` shows
pictures of them with `ScreencopyView`: gala draws them, and answers this service only. Screens cannot be captured.

## Settings and commands
`updateEntryInline` writes a plugin's settings to its own entry of `shell.json`; inside the sandbox that file holds only
that entry, read-only. `omarchy-shell <target> <function> ...` reaches a plugin's `IpcHandler`, from a shortcut or from
the plugin itself (which reaches only its own).

## Hyprland
A plugin allowed `windows` gets Hyprland's IPC sockets, answered from gala: `Quickshell.Hyprland` and `hyprctl` can
list windows, workspaces and monitors, switch and focus, and move a window to a workspace. Anything else (Hyprland's
configuration, special workspaces, focus grabs, `hyprsunset`) answers that it is not supported and is logged.

## Build
    meson setup build --prefix=/usr && meson test -C build && meson install -C build
    cmake -G Ninja -S host -B build-host -DCMAKE_BUILD_TYPE=RelWithDebInfo && cmake --build build-host
    install -Dm755 build-host/quickshell/src/orbylis-panel-host /usr/libexec/orbylis-panel-host

Needs a gala with the `orbylis_panel_attach_v1` global and a Wingpanel with `org.orbylis.PanelIndicators`.

## Tests

`meson test -C build` runs them. The Vala ones use GLib.Test and GTestDBus; `tests/ServiceTest.vala` runs the whole
service on a private bus, with stand-ins for Wingpanel, gala, mutter, the portal and the plugins' hosts. The host's own
classes (`host/module/`) use Qt Test (`tests/host/`), built by meson without Quickshell.

CI fails below 80% line coverage of the Vala, C and C++ (`.github/coverage`). QML is not measured: keep logic in C++.
