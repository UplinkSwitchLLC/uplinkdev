# The window's ground

The main window has no solid background of its own. Behind the sidebar, the transcript, the tabs and
the inspector there is one sheet of Liquid Glass the size of the window, so whatever is behind the
window, the desktop or another app, shows through it, softened and tinted for the appearance in use.

Settings, Appearance, **Window background** chooses between **Liquid Glass**, which is what a new
install shows, and **Solid**, the plain window colour the app had before. Reduce Transparency in
System Settings always gives Solid, whatever is chosen. The choice is the default
`appearance.windowGround`, and `WindowGround` in the core decides what is shown from it.

## How it is drawn

`glassWindowGround()` in `Sources/UplinkDev/Design/WindowGlass.swift` is applied once, to the root
view of the main window. It sets the window's container background to a `WindowBackdrop`, which holds
an `NSGlassEffectView` filling the window for Liquid Glass and nothing for Solid, where the window
colour is painted instead. The backdrop also makes the window non-opaque while it is glass, which is
what lets the glass sample what is behind the window, and opaque again for Solid.

The panes draw nothing opaque over it. A pane that wants a ground of its own, a card, a code block or
the composer, paints its own, and everything else lets the glass through. A new pane should do the
same: do not fill a whole column with `Palette.windowBackground`.

The other windows, Settings, Fleet, Spend and the project settings, keep their own solid ground.

## Checking it

A picture of one window taken on its own never shows what is behind it, so a snapshot cannot tell
glass from a flat colour. `--window-ground-probe <dir>`, in a preview, puts a window of the preview's
own behind the main one, red on the left and blue with white text on the right, photographs the two
together, and writes `<dir>/<ground>.png` and `<dir>/<ground>.json`. `seesThrough` is true when the
colours behind reach the picture, decided by `WindowGroundReading` from six samples across an empty
part of the window. `--appearance light|dark` chooses the appearance.

```sh
make preview
defaults write <the preview's bundle id> appearance.windowGround glass
open -g ".build/preview/<name>.app" --args --window-ground-probe /tmp/ground --appearance dark
```

Measured on this Mac: glass sees through in both appearances (a spread of 0.41 between the two
sides in light, 0.60 in dark) with the window reported non-opaque, and Solid gives one flat colour
with the window opaque. The text behind is blurred past reading.
