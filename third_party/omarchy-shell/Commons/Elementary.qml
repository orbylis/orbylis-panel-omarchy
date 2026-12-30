pragma Singleton
import QtQuick
import Orbylis.Draw
// Under its own name: a bare "Color" is QtQuick's
import qs.Commons as Commons

// The stylesheet's colors and corners, for the kit's controls, from the desktop's shared Qt library (Orbylis.Draw). This
// tells it which style Omarchy's theme is. Under Tokyo shell.toml has a [square] section, and the colors are that
// theme's: square corners, flat fills, a line, no bevels or shadows.
QtObject {
  id: root

  readonly property bool dark: 0.299 * Commons.Color.background.r + 0.587 * Commons.Color.background.g
    + 0.114 * Commons.Color.background.b < 0.5
  readonly property bool square: Commons.Color.square

  readonly property int controlRadius: Tokens.controlRadius
  readonly property color line: Tokens.line
  readonly property color raisedFill: Tokens.raisedFill
  readonly property color entryFill: Tokens.entryFill
  readonly property color sunkenFill: Tokens.sunkenFill
  readonly property color border: Tokens.border
  readonly property color rowFill: Tokens.rowFill

  function corner(radius) { return Tokens.corner(radius) }
  function textOn(fill) { return Tokens.textOn(fill) }
  function accentBorder(fill, ratio) { return Tokens.accentBorder(fill, ratio) }
  function knobFill(checked) { return Tokens.knobFill(checked) }
  function black(alpha) { return Tokens.black(alpha) }
  function highlight(alpha) { return Tokens.highlight(alpha) }
  function accent(alpha) { return Tokens.tint(alpha) }

  readonly property list<Binding> inputs: [
    Binding { target: Tokens; property: "dark"; value: root.dark },
    Binding { target: Tokens; property: "square"; value: root.square },
    Binding { target: Tokens; property: "accent"; value: Commons.Color.accent },
    Binding { target: Tokens; property: "controlRadius"; value: Style.cornerRadius > 0 ? 3 : 0 },
    // The theme's own colors, which follow high contrast
    Binding {
      target: Tokens; property: "background"; when: root.square
      value: Commons.Color.background
    },
    Binding {
      target: Tokens; property: "foreground"; when: root.square
      value: Commons.Color.foreground
    },
    Binding {
      target: Tokens; property: "line"; when: root.square
      value: Commons.Color.pick("square.line", Commons.Color.muted)
    },
    Binding {
      target: Tokens; property: "raisedFill"; when: root.square
      value: Commons.Color.pick("square.field", Commons.Color.background)
    },
    Binding {
      target: Tokens; property: "rowFill"; when: root.square
      value: Commons.Color.pick("square.selection", Tokens.tint(0.22))
    },
    Binding {
      target: Tokens; property: "onAccent"; when: root.square
      value: Commons.Color.pick("square.on-accent", Commons.Color.background)
    }
  ]
}
