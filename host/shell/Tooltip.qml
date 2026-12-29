// SPDX-License-Identifier: GPL-3.0-or-later
// The bar's tooltip, which Omarchy's bar draws for a widget that asks: under it, after a moment over it. It looks
// like the panel's own tooltips (orbylis-stylesheet and Granite's Tooltip.scss), the same in the light and dark styles.
// Under a square theme it is flat, with a line round it, in that theme's colors.
import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import Orbylis.Panel

Item {
  id: root

  /** The widget's own window, to stand beside */
  property var host: null
  function show(item, words) { tooltip.show(item, words) }
  function hide(item) { tooltip.hide(item) }

  TooltipState { id: tooltip }

  // A layer surface like the widget's own: a popup of it does not show in our compositor
  PanelWindow {
    id: tip
    // Room around the box for its shadow, the stylesheet's tooltip margin
    readonly property int edge: 3

    visible: tooltip.shown && tooltip.target.visible
    screen: root.host ? root.host.screen : null
    anchors { top: true; left: true }
    margins.top: root.host && tooltip.target ? root.host.margins.top + tooltip.target.height + 2 - edge : 0
    margins.left: tooltip.target && root.host
      ? Math.max(0, Math.min(root.host.width - implicitWidth,
                             Math.round(tooltip.target.mapToItem(null, 0, 0).x + (tooltip.target.width - implicitWidth) / 2)))
      : 0
    implicitWidth: Math.ceil(label.width) + 12 + 2 * edge
    implicitHeight: Math.ceil(label.height) + 10 + 2 * edge
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.namespace: "orbylis-panel-plugin-tooltip"
    mask: Region {} // the pointer goes through to whatever is under it

    // The stylesheet's shadow(1), without effects that need the graphics card
    Rectangle {
      visible: !Commons.Color.square
      anchors.fill: box
      anchors.margins: -2
      anchors.topMargin: 0
      radius: 5
      color: Qt.rgba(0, 0, 0, 0.12)
    }

    Rectangle {
      visible: !Commons.Color.square
      anchors.fill: box
      anchors.topMargin: 1
      anchors.bottomMargin: -1
      radius: 3
      color: Qt.rgba(0, 0, 0, 0.18)
    }

    Rectangle {
      id: box
      anchors.fill: parent
      anchors.margins: tip.edge
      radius: Commons.Color.square ? 0 : 3
      color: Commons.Color.tooltip.background
      border.width: Commons.Color.square ? 1 : 0
      border.color: Commons.Color.tooltip.border

      Text {
        id: label
        anchors.centerIn: parent
        textFormat: Text.PlainText
        text: tooltip.text
        width: Math.ceil(Math.min(implicitWidth, 320))
        wrapMode: Text.Wrap
        color: Commons.Color.tooltip.text
        style: Commons.Color.square ? Text.Normal : Text.Raised
        styleColor: Qt.rgba(0, 0, 0, 0.6)
        // The panel's font, whatever the theme gives plugins for their own text
        font.family: "Inter"
        font.pixelSize: 12
      }
    }
  }
}
