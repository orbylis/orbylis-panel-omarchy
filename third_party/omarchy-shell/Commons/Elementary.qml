pragma Singleton
import QtQuick

// The elementary stylesheet's colors and corners, for the kit's controls. The values are those of orbylis-stylesheet's
// src/gtk-4.0: _index.scss, _exported.scss and the widget files. Under the Tokyo theme shell.toml has a [square]
// section, and the colors are that theme's (_tokyo.scss): square corners, flat fills, a line, no bevels or shadows.
QtObject {
  readonly property bool dark: 0.299 * Color.background.r + 0.587 * Color.background.g + 0.114 * Color.background.b < 0.5

  readonly property bool square: Color.square
  readonly property int controlRadius: Style.cornerRadius > 0 ? 3 : 0
  // A radius that is not the controls', such as a slider's knob
  function corner(radius) { return square ? 0 : radius }

  readonly property color line: Color.pick("square.line", Color.muted)
  readonly property color raisedFill: square ? Color.pick("square.field", Color.background)
    : dark ? "#404040" : "#fafafa" // bg-color(0)
  readonly property color entryFill: square ? raisedFill : dark ? "#3a3a3a" : "#ffffff" // bg-color(1)
  readonly property color sunkenFill: square ? line : black(dark ? 0.15 : 0.05)
  readonly property color border: square ? line : black(dark ? 0.3 : 0.2)
  // The row of a list the pointer or keyboard is on
  readonly property color rowFill: square ? Color.pick("square.selection", accent(0.22)) : accent(0.22)

  // What reads on a fill of this color: white, but for the light accents
  function textOn(fill) {
    if (square) return Color.pick("square.on-accent", Color.background)
    return 0.299 * fill.r + 0.587 * fill.g + 0.114 * fill.b > 0.62 ? "#333333" : "#ffffff"
  }

  // The edge of a control filled with the accent color
  function accentBorder(fill, ratio) { return square ? fill : Qt.darker(fill, ratio) }
  // A switch's or a slider's handle. Without bevels, one the color of the card it sits on would disappear
  function knobFill(checked) { return !square ? raisedFill : checked ? textOn(Color.accent) : Color.foreground }

  // Shadows and bevels are made of these two, so under square corners there are none
  function black(alpha) { return Qt.rgba(0, 0, 0, square ? 0 : alpha) }
  // @highlight_color, which is itself faint in the dark style
  function highlight(alpha) { return Qt.rgba(1, 1, 1, square ? 0 : dark ? 0.2 * alpha : alpha) }
  function accent(alpha) { return Qt.rgba(Color.accent.r, Color.accent.g, Color.accent.b, alpha) }
}
