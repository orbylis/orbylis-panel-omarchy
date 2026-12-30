# Orbylis-original component (no upstream elementary repo): runs Omarchy bar plugins in Wingpanel.

Name:           orbylis-panel-omarchy
Version:        27.0
Release:        %autorelease -b 7
Summary:        Omarchy plugin indicator for the panel
# Ours is GPL-3.0-or-later; the bundled Quickshell is LGPL-3.0-only and Omarchy's QML kit is MIT
License:        GPL-3.0-or-later
URL:            https://github.com/orbylis/orbylis-panel-omarchy
# This spec lives in the source repository; the archive is "git archive" of the released commit
Source0:        %{name}-%{version}.tar.gz

BuildRequires:  meson
BuildRequires:  cmake
BuildRequires:  ninja-build
BuildRequires:  gcc
BuildRequires:  gcc-c++
BuildRequires:  vala
BuildRequires:  python3
# for the tests
BuildRequires:  dbus-daemon
BuildRequires:  git-core
BuildRequires:  cli11-devel
BuildRequires:  jemalloc-devel
BuildRequires:  vulkan-headers
BuildRequires:  spirv-tools
BuildRequires:  wayland-protocols-devel
BuildRequires:  pkgconfig(wayland-client)
BuildRequires:  pkgconfig(wayland-server)
BuildRequires:  pkgconfig(gtk4)
# The settings the controls test changes
BuildRequires:  gnome-settings-daemon
BuildRequires:  gsettings-desktop-schemas
BuildRequires:  pkgconfig(json-glib-1.0)
BuildRequires:  pkgconfig(gio-unix-2.0)
BuildRequires:  pkgconfig(glib-2.0)
BuildRequires:  pkgconfig(libpipewire-0.3)
BuildRequires:  pkgconfig(libdrm)
BuildRequires:  pkgconfig(gbm)
BuildRequires:  pkgconfig(xcb)
BuildRequires:  pkgconfig(polkit-agent-1)
BuildRequires:  pam-devel
BuildRequires:  qt6-qtbase-devel
BuildRequires:  qt6-qtbase-private-devel
BuildRequires:  qt6-qtdeclarative-devel
BuildRequires:  qt6-qtdeclarative-private-devel
BuildRequires:  qt6-qtwayland-devel
BuildRequires:  qt6-qtshadertools-devel
BuildRequires:  qt6-qtsvg-devel

# The attach protocol, and window pictures
Requires:       orbylis-gala >= 27.0-47
# The panel indicator service
Requires:       orbylis-wingpanel >= 27.0-20
Requires:       bubblewrap
Requires:       xdg-dbus-proxy
Requires:       git-core
Requires:       python3
Requires:       python3-gobject
Requires:       jq
# The names of keyboard layouts
Requires:       libxkbcommon-utils
Requires:       rsms-inter-fonts
# How the kit's controls are drawn (the Orbylis.Draw QML module)
Requires:       orbylis-qt-quick >= 27.0-1
# Plugins draw their icons with Nerd Font glyphs, as Omarchy ships them
Requires:       cascadia-mono-nf-fonts
Requires:       qt6-qtsvg%{?_isa}
Requires:       qt6-qtwayland%{?_isa}
# What plugins import and run that the OS does not otherwise have
Requires:       qt6-qtmultimedia%{?_isa}
Requires:       qt6-qt5compat%{?_isa}
Requires:       wl-clipboard
# The compositor is what keeps the clipboard from a plugin that was not allowed it
Requires:       mutter >= 51.2-1.orbylis7

Provides:       bundled(quickshell) = 0.3.2
# Plugins under Tokyo
Requires:       jetbrains-mono-fonts

%description
The panel indicator that shows Omarchy bar plugins in the panel.

%prep
%autosetup

%build
%meson
%meson_build
# Quickshell links its own static libraries
%cmake -S host -B build-host -G Ninja -DBUILD_SHARED_LIBS=OFF -DCMAKE_SKIP_RPATH=ON -DCMAKE_BUILD_TYPE=RelWithDebInfo
%__cmake --build build-host %{?_smp_mflags}

%check
%meson_test --timeout-multiplier 3

%install
%meson_install
install -Dpm0755 build-host/quickshell/src/orbylis-panel-host %{buildroot}%{_libexecdir}/orbylis-panel-host
install -Dpm0644 third_party/quickshell/LICENSE %{buildroot}%{_licensedir}/%{name}/LICENSE.quickshell
install -Dpm0644 third_party/omarchy-shell/LICENSE %{buildroot}%{_licensedir}/%{name}/LICENSE.omarchy
install -Dpm0644 COPYING %{buildroot}%{_licensedir}/%{name}/COPYING

%files
%license COPYING
%license %{_licensedir}/%{name}/LICENSE.omarchy
%license %{_licensedir}/%{name}/LICENSE.quickshell
%{_bindir}/omarchy
%{_bindir}/omarchy-shell
%{_libexecdir}/orbylis-panel-emoji
%{_libexecdir}/orbylis-panel-host
%{_libexecdir}/orbylis-panel-plugins
%{_libexecdir}/orbylis-panel-sandbox
%{_datadir}/dbus-1/services/org.orbylis.PanelPlugins.service
%{_datadir}/orbylis-panel-omarchy/
%{_datadir}/omarchy

%changelog
%autochangelog
