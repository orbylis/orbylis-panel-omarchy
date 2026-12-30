//@ pragma OmarchyLoadPatch
// SPDX-License-Identifier: GPL-3.0-or-later
// One Omarchy bar widget, drawn over its slot in Wingpanel. The manager says where the slot is, over a socket;
// this says how wide the widget is and whether it has a panel open.
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Orbylis.Panel
import qs.Commons
import qs.Commons as Commons
import qs.Ui

ShellRoot {
  id: root

  // Tells the shared drawing library which style the theme is, before anything is drawn with it
  readonly property bool styled: Elementary.dark

  readonly property string pluginId: Quickshell.env("ORBYLIS_PLUGIN_ID")
  readonly property string widgetPath: Quickshell.env("ORBYLIS_PLUGIN_WIDGET")
  readonly property string servicePath: Quickshell.env("ORBYLIS_PLUGIN_SERVICE")
  readonly property string panelPath: Quickshell.env("ORBYLIS_PLUGIN_PANEL")
  readonly property var settings: JSON.parse(Quickshell.env("ORBYLIS_PLUGIN_SETTINGS") || "{}")

  property var widget: null
  property var panel: null
  readonly property var slot: link.slot.type === "slot" ? link.slot : null
  readonly property bool popupOpen: (widget !== null && widget.opened === true) || (panel !== null && panel.opened === true)
  onPopupOpenChanged: link.sendPopup(popupOpen)

  PanelIpc { id: ipc }

  HostLink {
    id: link
    path: Quickshell.env("ORBYLIS_PLUGIN_SOCKET")
    ipc: ipc
    onReady: root.sendState()
    onLost: Qt.quit()
    onSelectRequested: payload => selectMenu.show(payload)
  }

  PluginShell {
    id: shellApi
    pluginId: root.pluginId
    link: link
    widget: root.widget
    panel: root.panel
    onMenuRequested: (method, payload) => Quickshell.execDetached(["omarchy-shell", "shell", method, "omarchy.menu", payload])
  }

  PluginLoader { id: loader }

  // The kit reads the theme once, since Omarchy's shell pushes later ones to it; here the manager rewrites the files
  readonly property string themeDir: Quickshell.env("ORBYLIS_THEME_DIR") || Commons.Color.currentThemePath

  // The kit's own watcher: it reads afresh after each change, which a FileView on its own does not reliably
  Commons.WatchedFile {
    path: root.themeDir + "/colors.toml"
    onTextChanged: Commons.Color.loadColors(text)
  }

  Commons.WatchedFile {
    path: root.themeDir + "/shell.toml"
    onTextChanged: Commons.Color.loadShell(text)
  }

  PluginBarApi {
    id: barApi
    pluginId: root.pluginId
    moduleName: root.pluginId
    shell: shellApi
    foreground: Commons.Color.foreground
    // The panel's text color suits the wallpaper, not a popup, and many plugins color their popups with it: while one
    // is open they get the theme's, and the widget with them
    barForeground: root.slot && !root.popupOpen ? root.slot.foreground : Commons.Color.foreground
    background: Commons.Color.background
    urgent: Commons.Color.urgent
    fontFamily: Style.font.family
    barSize: root.panelHeight
    _requestPopout: owner => shellApi.requestPopout(barApi, owner)
    _releasePopout: owner => shellApi.releasePopout(barApi, owner)
    _moduleWidgets: id => root.widget ? [root.widget] : []
    _showTooltip: (target, text) => tooltip.show(target, text)
    _hideTooltip: target => tooltip.hide(target)
    _run: command => Quickshell.execDetached(["sh", "-c", command])
  }

  // As tall as the panel, so that popups the kit places by the bar's size open below all of it
  readonly property int panelHeight: slot ? (slot.panel_height || slot.y + slot.height) : 30

  function sendState() {
    link.sendWidth(widget ? widget.implicitWidth : 0)
    link.sendPopup(popupOpen)
  }

  Tooltip { id: tooltip; host: window }

  SelectMenu {
    id: selectMenu
    pluginId: root.pluginId
  }

  PanelWindow {
    id: window

    // Full width, because Omarchy's panels place themselves as if the bar spans the screen. Only the widget's slot
    // takes clicks.
    anchors { top: true; left: true; right: true }
    implicitHeight: root.panelHeight
    screen: Quickshell.screens.find(s => root.slot && s.name === root.slot.output) ?? Quickshell.screens[0]
    visible: root.slot !== null && root.slot.visible
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.layer: WlrLayer.Top
    WlrLayershell.namespace: "orbylis-panel-plugin"
    mask: Region { item: holder }

    Item {
      id: holder
      x: root.slot ? root.slot.x : 0
      y: root.slot ? root.slot.y : 0
      width: childrenRect.width
      height: root.slot ? root.slot.height : root.panelHeight

      // The panel cannot see the pointer under this surface, and switches popovers as it moves along
      HoverHandler {
        onHoveredChanged: if (hovered) link.sendHover()
      }
    }

    PanelAttach { item: holder }
  }

  // The desktop's interface font and a popover's corners, in place of Omarchy's monospace and square ones. Both are
  // Omarchy's again under a theme that asks for square corners, which is Tokyo, and follow a change of theme
  function applyStyle() {
    Commons.Style.fontFamily = Qt.binding(() => Commons.Color.square ? "JetBrains Mono" : "Inter")
    Commons.Style.resolvedFontFamily = Qt.binding(() => Commons.Color.square ? "JetBrains Mono" : "Inter")
    Commons.Style.cornerRadius = Qt.binding(() => Commons.Color.square ? 0 : 6)
  }

  function load() {
    applyStyle()
    shellApi.service = loader.create("service", servicePath, root, { shell: shellApi })
    panel = loader.createPanel(panelPath, root, {
      shell: shellApi, service: shellApi.service, omarchyPath: Quickshell.env("OMARCHY_PATH"),
      manifest: { id: pluginId }, pluginId: pluginId
    })
    widget = loader.create("widget", widgetPath, holder, { bar: barApi, moduleName: pluginId, settings: settings })
    if (widget) {
      widget.height = Qt.binding(() => holder.height)
      widget.implicitWidthChanged.connect(sendState)
    }
    link.open()
  }

  Component.onCompleted: load()
}
