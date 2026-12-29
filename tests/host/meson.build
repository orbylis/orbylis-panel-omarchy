# The host itself is built with CMake (it includes Quickshell). Its own classes are plain Qt, and are built here to be
# tested with Qt Test; PanelIpc is built against stand-ins for the little of Quickshell it uses.
qt6 = import('qt6')
qt = dependency('qt6', modules: ['Core', 'Gui', 'Network', 'Qml', 'Quick', 'Test'], private_headers: true)
module = '../../host/module'
protocol = '..' / '..' / 'host' / 'module' / 'orbylis-desktop-shell-v1.xml'
attach_protocol = [
    custom_target(output: 'orbylis-desktop-shell-v1-client-protocol.h', input: protocol,
                  command: [scanner, 'client-header', '@INPUT@', '@OUTPUT@']),
    custom_target(output: 'orbylis-desktop-shell-v1-protocol.c', input: protocol,
                  command: [scanner, 'private-code', '@INPUT@', '@OUTPUT@']),
]

host_module = static_library(
    'orbylis-panel-module',
    module / 'hostlink.cpp', module / 'pluginshell.cpp', module / 'pluginloader.cpp', module / 'selectmodel.cpp',
    module / 'tooltipstate.cpp', module / 'panelattach.cpp',
    qt6.compile_moc(headers: [module / 'hostlink.hpp', module / 'pluginshell.hpp', module / 'pluginloader.hpp',
                              module / 'selectmodel.hpp', module / 'tooltipstate.hpp', module / 'panelattach.hpp'],
                    dependencies: qt),
    attach_protocol,
    dependencies: [qt, dependency('wayland-client')],
)

foreach name : ['hostlink', 'selectmodel', 'qml']
    test(
        name,
        executable('tst_' + name, 'tst_' + name + '.cpp',
                   qt6.compile_moc(sources: 'tst_' + name + '.cpp', dependencies: qt),
                   include_directories: include_directories(module), link_with: host_module, dependencies: qt),
        env: {'QT_QPA_PLATFORM': 'offscreen', 'QT_QUICK_BACKEND': 'software'},
        suite: 'host',
    )
endforeach

test(
    'panelipc',
    executable('tst_panelipc', 'tst_panelipc.cpp', module / 'panelipc.cpp',
               qt6.compile_moc(headers: module / 'panelipc.hpp', dependencies: qt),
               qt6.compile_moc(sources: 'tst_panelipc.cpp', dependencies: qt),
               include_directories: include_directories('stubs', module), dependencies: qt),
    suite: 'host',
)
