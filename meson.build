# The manager. The host is built with CMake from host/ (see README.md).
project('orbylis-panel-omarchy', 'vala', 'c', 'cpp', version: '0.1.0', meson_version: '>= 0.64',
        default_options: ['cpp_std=c++20'])

prefix = get_option('prefix')
libdir = prefix / get_option('libdir')
libexecdir = prefix / get_option('libexecdir')
datadir = prefix / get_option('datadir')
shell_dir = datadir / 'orbylis-panel-omarchy' / 'shell'

gio_deps = [dependency('gio-2.0'), dependency('gio-unix-2.0'), dependency('json-glib-1.0'), meson.get_compiler('vala').find_library('posix'),
            meson.get_compiler('c').find_library('m')]

# The launcher that puts a host behind a Wayland security context
scanner = find_program('wayland-scanner')
security_context = dependency('wayland-protocols').get_variable('pkgdatadir') / 'staging/security-context/security-context-v1.xml'
security_context_protocol = custom_target(output: 'security-context-v1-protocol.c', input: security_context,
                                          command: [scanner, 'private-code', '@INPUT@', '@OUTPUT@'])
launcher = executable(
    'orbylis-panel-sandbox',
    'src/sandbox/launcher.c',
    custom_target(output: 'security-context-v1-client-protocol.h', input: security_context,
                  command: [scanner, 'client-header', '@INPUT@', '@OUTPUT@']),
    security_context_protocol,
    dependencies: dependency('wayland-client'),
    install: true,
    install_dir: libexecdir
)

constants = configuration_data()
constants.set_quoted('HOST_PATH', libexecdir / 'orbylis-panel-host')
constants.set_quoted('SHELL_DIR', shell_dir)
constants.set_quoted('LAUNCHER_PATH', libexecdir / 'orbylis-panel-sandbox')
constants.set_quoted('EMOJI_PATH', libexecdir / 'orbylis-panel-emoji')

config_sources = files('src/manager/Config.vala', 'src/manager/Permissions.vala', 'src/manager/Sandbox.vala', 'src/manager/Scan.vala', 'src/manager/Theme.vala',
                       'src/manager/Menu.vala', 'src/manager/HyprlandModel.vala', 'src/manager/Desktop.vala', 'src/manager/HyprlandServer.vala',
                       'src/manager/Controls.vala')
service_sources = files('src/manager/Main.vala', 'src/manager/Application.vala', 'src/manager/Host.vala',
                        'src/manager/Broker.vala', 'src/manager/Wingpanel.vala')

executable(
    'orbylis-panel-plugins',
    config_sources,
    service_sources,
    configure_file(input: 'src/manager/Constants.vala.in', output: '@BASENAME@', configuration: constants),
    dependencies: gio_deps,
    install: true,
    install_dir: libexecdir
)

executable(
    'orbylis-panel-emoji',
    files('src/emoji/EmojiWindow.vala', 'src/emoji/Main.vala'),
    dependencies: [dependency('gtk4', version: '>=4.10')],
    install: true,
    install_dir: libexecdir
)

# The stand-ins for Omarchy's commands: one program under many names
bin_dir = datadir / 'orbylis-panel-omarchy' / 'bin'
install_data('shims/omarchy-shim', install_dir: bin_dir, install_mode: 'rwxr-xr-x')
foreach name : ['omarchy-notification-send', 'notify-send', 'omarchy-launch-floating-terminal-with-presentation',
                'omarchy-launch-tui', 'omarchy-launch-or-focus-tui', 'omarchy-launch-terminal', 'xdg-terminal-exec',
                'omarchy-launch-browser', 'omarchy-launch-webapp', 'xdg-open', 'omarchy-cmd-present',
                'omarchy-cmd-missing', 'omarchy-pkg-present', 'omarchy-pkg-missing', 'omarchy-version',
                'omarchy-menu', 'omarchy-menu-select', 'omarchy-menu-file', 'omarchy-menu-timezone',
                'omarchy-menu-keybindings', 'hyprctl', 'omarchy-shell', 'omarchy-brightness-display',
                'omarchy-toggle-nightlight', 'omarchy-powerprofiles-list', 'omarchy-powerprofiles-set',
                'omarchy-bluetooth-power', 'omarchy-launch-editor', 'omarchy-plugin-update', 'omarchy-plugin-remove', 'gtk-launch', 'gio', 'uwsm', 'uwsm-app',
                'omarchy-launch-or-focus', 'omarchy', 'omarchy-system-lock', 'omarchy-font-list', 'omarchy-font-current',
                'omarchy-font-set', 'omarchy-theme-bg-set', 'omarchy-theme-bg-switcher', 'omarchy-theme-switcher',
                'omarchy-theme-manager']
    install_symlink(name, pointing_to: 'omarchy-shim', install_dir: bin_dir)
endforeach

configure_file(
    input: 'data/org.orbylis.PanelPlugins.service.in',
    output: 'org.orbylis.PanelPlugins.service',
    configuration: {'libexecdir': libexecdir},
    install_dir: datadir / 'dbus-1' / 'services'
)

# For keyboard shortcuts and scripts outside the sandbox
install_data('shims/omarchy-shell', install_dir: prefix / get_option('bindir'), install_mode: 'rwxr-xr-x')

install_data('store/omarchy', install_dir: prefix / get_option('bindir'), install_mode: 'rwxr-xr-x')
test('store', find_program('python3'), args: ['-I', files('tests/store_test.py')])
test('shims', find_program('python3'), args: ['-I', files('tests/shim_test.py')])

# Omarchy's kit, with the host's shell on top
# Some plugins name Omarchy's own folder, not OMARCHY_PATH
install_symlink('omarchy', pointing_to: 'orbylis-panel-omarchy', install_dir: datadir)

install_subdir('third_party/omarchy-shell/Ui', install_dir: shell_dir)
install_subdir('third_party/omarchy-shell/Commons', install_dir: shell_dir)
install_data('host/shell/shell.qml', 'host/shell/SelectMenu.qml', 'host/shell/Tooltip.qml', install_dir: shell_dir)

gnome = import('gnome')
test_schemas = gnome.compile_schemas(build_by_default: true, depend_files: files(
    'tests/schemas/org.gnome.settings-daemon.plugins.color.gschema.xml'))
test(
    'config',
    executable('test-config', config_sources, files('tests/ConfigTest.vala'), dependencies: gio_deps)
)

test(
    'hyprland',
    executable('test-hyprland', config_sources, files('tests/HyprlandTest.vala'), dependencies: gio_deps),
    env: {'GSETTINGS_SCHEMA_DIR': meson.current_build_dir(), 'GSETTINGS_BACKEND': 'memory'},
    depends: test_schemas
)

test(
    'sandbox',
    executable('test-sandbox', config_sources, files('tests/SandboxTest.vala'), dependencies: gio_deps)
)

test(
    'menu',
    executable('test-menu', config_sources, files('tests/MenuTest.vala'), dependencies: gio_deps)
)

# The service as a program, with stand-ins for what it starts
fakes = meson.current_source_dir() / 'tests' / 'fake'
test_constants = configuration_data({'FAKE': fakes})
service_under_test = executable(
    'service-under-test',
    config_sources, service_sources,
    configure_file(input: 'tests/Constants.vala.in', output: 'TestConstants.vala', configuration: test_constants),
    dependencies: gio_deps,
)
test('service', executable('test-service', files('tests/ServiceTest.vala'), dependencies: gio_deps),
     args: [service_under_test, fakes], depends: service_under_test, timeout: 90)

test(
    'broker',
    executable('test-broker', config_sources, files('src/manager/Host.vala', 'src/manager/Broker.vala', 'src/manager/Controls.vala', 'tests/BrokerTest.vala'),
               configure_file(input: 'tests/Constants.vala.in', output: 'BrokerConstants.vala', configuration: test_constants),
               dependencies: gio_deps)
)

subdir('tests/host')

test('controls',
     executable('test-controls', files('src/manager/Controls.vala', 'tests/ControlsTest.vala'),
                dependencies: gio_deps),
     env: {'GSETTINGS_SCHEMA_DIR': meson.current_build_dir(), 'GSETTINGS_BACKEND': 'memory'},
     depends: test_schemas)

test('emoji', executable('test-emoji', files('src/emoji/EmojiWindow.vala', 'tests/EmojiTest.vala'),
                         dependencies: [dependency('gtk4', version: '>=4.10')]),
     env: {'GTK_A11Y': 'none', 'GSK_RENDERER': 'cairo'})

test(
    'launcher',
    executable('test-launcher', 'tests/LauncherTest.c',
               custom_target(output: 'security-context-v1-server-protocol.h', input: security_context,
                             command: [scanner, 'server-header', '@INPUT@', '@OUTPUT@']),
               security_context_protocol,
               dependencies: [dependency('wayland-server'), dependency('glib-2.0'), dependency('threads')]),
    args: launcher,
)
