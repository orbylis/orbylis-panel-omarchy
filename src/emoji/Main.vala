/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

int main (string[] args) {
    var app = new Gtk.Application ("org.orbylis.PanelPluginsEmoji", DEFAULT_FLAGS);
    app.activate.connect (() => {
        // A second request raises the one that is open
        (app.active_window ?? new PanelPlugins.EmojiWindow () { application = app }).present ();
    });
    return app.run (args);
}
