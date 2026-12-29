/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/** The bubblewrap command line of one plugin. */
namespace PanelPlugins.Sandbox {
    public class Paths : Object {
        public string home;
        public string runtime_dir;
        public string plugin_dir;
        /** What the plugin sees as ~/.config/omarchy: its own shell.json, which it may replace */
        public string? config_dir;
        /** What the plugin sees as its home folder, apart from the folders it was given */
        public string state_dir;
        /** Where the stand-ins for Omarchy's commands are, as OMARCHY_PATH */
        public string omarchy_path;
        /** Holds colors.toml */
        public string theme_dir;
    }

    private void add (GenericArray<string> args, string[] more) {
        foreach (unowned var arg in more) {
            args.add (arg);
        }
    }

    private void bind (GenericArray<string> args, string kind, string source, string? target = null) {
        add (args, { kind, source, target ?? source });
    }

    /** Everything but the sockets and the command, which differ between the host and a terminal */
    public GenericArray<string> arguments (Paths paths, Permissions permissions, string id) {
        var args = new GenericArray<string> ();
        add (args, {
            "bwrap", "--unshare-all", "--unshare-user", "--disable-userns", "--die-with-parent", "--clearenv",
            "--ro-bind", "/usr", "/usr", "--symlink", "usr/lib", "/lib", "--symlink", "usr/lib64", "/lib64",
            "--symlink", "usr/bin", "/bin", "--symlink", "usr/sbin", "/sbin", "--dev", "/dev", "--tmpfs", "/tmp"
        });

        foreach (unowned var path in new string[] { "/etc/fonts", "/etc/ld.so.cache", "/etc/alternatives",
                                                    "/etc/localtime", "/sys/dev", "/sys/devices", "/sys/class",
                                                    "/sys/bus" }) {
            bind (args, "--ro-bind-try", path);
        }

        // To draw with the graphics card
        foreach (unowned var device in new string[] { "/dev/dri", "/dev/nvidia0", "/dev/nvidiactl", "/dev/nvidia-modeset",
                                                      "/dev/nvidia-uvm" }) {
            bind (args, "--dev-bind-try", device);
        }

        if (permissions.network) {
            add (args, { "--share-net" });
            foreach (unowned var path in new string[] { "/etc/resolv.conf", "/etc/hosts", "/etc/nsswitch.conf",
                                                        "/etc/ssl", "/etc/pki", "/etc/crypto-policies",
                                                        "/run/systemd/resolve" }) {
                bind (args, "--ro-bind-try", path);
            }
        }

        if (permissions.system_monitor) {
            bind (args, "--ro-bind", "/proc");
        } else {
            add (args, { "--proc", "/proc" });
        }

        bind (args, "--bind", paths.state_dir, paths.home);
        for (uint i = 0; i < permissions.folders.length; i++) {
            var folder = permissions.folders[i];
            bind (args, folder.write ? "--bind-try" : "--ro-bind-try", Path.build_filename (paths.home, folder.path));
        }
        string[] data_dirs = {};
        if (permissions.apps) {
            // The system image's apps are under /usr for every plugin; these are the ones the user added
            var own = Path.build_filename (paths.home, ".local/share");
            foreach (unowned var path in new string[] { "/var/lib/flatpak", Path.build_filename (own, "flatpak"),
                                                        Path.build_filename (own, "applications"),
                                                        Path.build_filename (own, "icons") }) {
                bind (args, "--ro-bind-try", path);
            }
            data_dirs = { "--setenv", "XDG_DATA_DIRS",
                          "/var/lib/flatpak/exports/share:%s/flatpak/exports/share:/usr/local/share:/usr/share".printf (own) };
        }

        bind (args, "--ro-bind-try", paths.theme_dir,
              Path.build_filename (paths.home, ".local/state/omarchy/current/theme"));
        // A folder rather than shell.json alone, so that a plugin can swap in a new file, as Omarchy's do
        if (paths.config_dir != null) {
            bind (args, "--bind", paths.config_dir, Path.build_filename (paths.home, ".config/omarchy"));
        }
        // After the folders, so that none of them makes the plugin's own code writable
        bind (args, "--ro-bind", paths.plugin_dir);

        add (args, {
            "--dir", paths.runtime_dir, "--chdir", paths.home,
            "--setenv", "HOME", paths.home, "--setenv", "XDG_RUNTIME_DIR", paths.runtime_dir,
            "--setenv", "PATH", Path.build_filename (paths.omarchy_path, "bin") + ":/usr/bin",
            "--setenv", "OMARCHY_PATH", paths.omarchy_path, "--setenv", "LANG", Environment.get_variable ("LANG") ?? "C.UTF-8",
            "--setenv", "ORBYLIS_PLUGIN_ID", id,
            // Quickshell starts apps through the stand-in gtk-launch, which asks outside
            "--setenv", "ORBYLIS_PLUGIN_LAUNCH", "1"
        });
        add (args, data_dirs);

        return args;
    }

    /**
     * The file behind a path the plugin names: its home is its state folder, apart from the folders it was given.
     * Null if it is neither, or if a link leads out of what it can see.
     */
    public string? host_path (Paths paths, Permissions permissions, string path) {
        if (!Path.is_absolute (path)) {
            return null;
        }

        var within = path;
        string root = paths.plugin_dir;
        if (!is_below (path, paths.plugin_dir)) {
            if (!is_below (path, paths.home)) {
                return null;
            }
            var relative = path.substring (paths.home.length + 1);
            root = paths.state_dir;
            within = Path.build_filename (paths.state_dir, relative);
            if (paths.config_dir != null && relative.has_prefix (".config/omarchy/")) {
                root = paths.config_dir;
                within = Path.build_filename (paths.config_dir, relative.substring (".config/omarchy/".length));
            }
            for (uint i = 0; i < permissions.folders.length; i++) {
                var folder = Path.build_filename (paths.home, permissions.folders[i].path);
                if (path == folder || is_below (path, folder)) {
                    root = folder;
                    within = path;
                }
            }
        }

        var real = Posix.realpath (within);
        var real_root = Posix.realpath (root);
        if (real == null || real_root == null || (real != real_root && !is_below (real, real_root))) {
            return null;
        }
        return real;
    }

    private bool is_below (string path, string folder) {
        return path.has_prefix (folder + "/");
    }
}
