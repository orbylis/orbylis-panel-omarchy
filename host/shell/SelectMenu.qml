// SPDX-License-Identifier: GPL-3.0-or-later
// The list behind omarchy-menu-select: asked for by the plugin, answered through the two files it names, as Omarchy's
// menu does.
import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import Orbylis.Panel

Item {
  id: root

  property string pluginId: ""
  function show(payload) {
    if (!picks.show(payload)) return
    search.text = ""
    list.currentIndex = 0
    search.forceActiveFocus()
  }

  SelectModel { id: picks }

  PanelWindow {
    visible: picks.active
    anchors { top: true; left: true; right: true; bottom: true }
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.namespace: "orbylis-panel-plugin-select"
    WlrLayershell.keyboardFocus: picks.active ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
    BackgroundEffect.blurRegion: Commons.Color.glass ? blur : null
    Region { id: blur; item: card; radius: card.radius }

    MouseArea {
      anchors.fill: parent
      onClicked: picks.cancel()
    }

    Rectangle {
      id: card
      anchors.centerIn: parent
      width: 420
      height: column.implicitHeight + 24
      radius: Commons.Style.cornerRadius
      color: Commons.Color.glassed(Commons.Color.popups.background)
      border.width: 1
      border.color: Elementary.square ? Commons.Color.popups.border : Elementary.border

      MouseArea { anchors.fill: parent } // a click on the card is not one outside it

      Column {
        id: column
        x: 12; y: 12
        width: card.width - 24
        spacing: 8

        Text {
          textFormat: Text.PlainText
          width: parent.width
          elide: Text.ElideRight
          text: picks.prompt
          color: Commons.Color.popups.text
          font.family: Style.font.family
          font.pixelSize: Style.font.title
          font.bold: true
        }

        // Which plugin is asking, whatever it wrote as its question
        Text {
          textFormat: Text.PlainText
          text: root.pluginId
          color: Qt.alpha(Commons.Color.popups.text, 0.6)
          font.family: Style.font.family
          font.pixelSize: Style.font.bodySmall
        }

        TextField {
          id: search
          width: parent.width
          placeholderText: "Search"
          onTextChanged: { picks.filter = text; list.currentIndex = 0 }
          Keys.onEscapePressed: picks.cancel()
          Keys.onUpPressed: list.decrementCurrentIndex()
          Keys.onDownPressed: list.incrementCurrentIndex()
          Keys.onReturnPressed: picks.pick(list.currentIndex)
          Keys.onEnterPressed: picks.pick(list.currentIndex)
        }

        ListView {
          id: list
          width: parent.width
          height: Math.min(contentHeight, 360)
          clip: true
          model: picks.shown
          boundsBehavior: Flickable.StopAtBounds

          delegate: Rectangle {
            id: row
            required property var modelData
            required property int index
            readonly property bool current: index === list.currentIndex
            readonly property color ink: current && !Elementary.square ? Elementary.textOn(Commons.Color.accent)
              : Commons.Color.popups.text

            width: list.width
            height: modelData.subtext === "" ? 32 : 48
            radius: Elementary.controlRadius
            color: !current ? "transparent" : Elementary.square ? Elementary.rowFill : Commons.Color.accent

            Column {
              anchors.verticalCenter: parent.verticalCenter
              x: 8
              width: parent.width - 16

              Text {
                textFormat: Text.PlainText
                width: parent.width
                elide: Text.ElideRight
                text: (picks.multiple ? (picks.chosen.indexOf(row.modelData.value) >= 0 ? "✓ " : "    ") : "")
                  + (row.modelData.icon === "" ? "" : row.modelData.icon + "  ") + row.modelData.label
                color: row.ink
                font.family: Style.font.family
                font.pixelSize: Style.font.body
              }

              Text {
                textFormat: Text.PlainText
                visible: row.modelData.subtext !== ""
                width: parent.width
                elide: Text.ElideRight
                text: row.modelData.subtext
                color: Qt.alpha(row.ink, 0.7)
                font.family: Style.font.family
                font.pixelSize: Style.font.bodySmall
              }
            }

            MouseArea {
              anchors.fill: parent
              hoverEnabled: true
              onPositionChanged: list.currentIndex = row.index
              onClicked: picks.pick(row.index)
            }
          }
        }

        Button {
          visible: picks.multiple
          text: "Apply"
          bordered: true
          selected: true
          onClicked: picks.apply()
        }
      }
    }
  }
}
