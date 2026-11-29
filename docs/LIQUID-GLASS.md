# Liquid Glass in the main window

UplinkDev follows Apple's split between two layers. The navigation and control layer (the sidebar,
the toolbar and its tab strip, popovers, hover cards, notices and floating controls) is Liquid Glass,
drawn by the system wherever the system draws it. The content layer (the transcript, the inspector's
lists, the terminal) is not glass of its own: it sits on the window's ground, which is what Settings,
Appearance, **Window background** chooses.

Apple's words, from the Human Interface Guidelines on materials: Liquid Glass "forms a distinct
functional layer for controls and navigation elements, like tab bars and sidebars, that floats above
the content layer", and "Don't use Liquid Glass in the content layer ... Instead, use Standard
materials for elements in the content layer, such as app backgrounds." From Adopting Liquid Glass:
"Reduce your use of custom backgrounds in controls and navigation elements", "avoid overcrowding or
layering Liquid Glass elements on top of each other", and "Prefer to remove custom effects and let
the system determine the background appearance".

## The window background

| Choice | Raw value | What it is |
| --- | --- | --- |
| **Frosted** (the default) | `frosted` | One `NSGlassEffectView` behind the window, with the window colour laid over it at 60 per cent (85 per cent with Increase Contrast). The desktop shows through faintly and text keeps its contrast. The toolbar has no band of its own: content scrolls under it with the soft scroll edge, and there is no title bar separator. |
| **Clear Glass** | `glass` | The same glass with nothing over it, which is what the first pass of this work shipped. More of what is behind the window shows through, and legibility over a busy desktop is lower (measured below). With Increase Contrast on it is drawn as Frosted. |
| **Solid** | `solid` | The plain window colour, with the system's hard toolbar band and separator. Reduce Transparency in System Settings always gives this, and so does full screen, where there is no desktop behind the window to show. |

`WindowGround` in `Sources/Core/Presentation/WindowGround.swift` holds the choices, the default, the
frost, the footnote the setting shows, and `shown(stored:reduceTransparency:increaseContrast:isFullScreen:)`,
which decides what is drawn. `glassWindowGround()` in
`Sources/UplinkDev/Design/WindowGlass.swift` is applied once, to the main window's root view: it sets
the window's container background, makes the window non-opaque for the two see-through choices, hides
the toolbar background (`toolbarBackgroundVisibility(.hidden, for: .windowToolbar)`), sets the top
scroll edge to `.soft` and turns the title bar separator off. Solid puts all of those back to the
system's.

**Where this departs from Apple.** Apple's own Mac apps put content on an opaque or standard
material ground and keep glass for the layer above it. The owner asked for the background to be
glass rather than solid, so Frosted keeps a glass ground under the content and lays the window colour
over it, which is the "dimming layer" Apple suggests for glass over rich content. The sidebar is the
system's floating glass sidebar above that ground, so the window has two glass layers where Apple's
apps have one. Solid is the choice that matches Apple's apps exactly. A standard behind-window
material (`NSVisualEffectView`, `.underWindowBackground`, `.sidebar`, `.windowBackground`,
`.hudWindow`, `.contentBackground`) was tried first as the default, because it is what Apple names
for app backgrounds; on macOS 26 each of them photographed as a flat colour with nothing behind the
window showing through, even with the state forced active, so it would have read as solid.

## Rules for a view

- Do not fill a whole column or a bar with `Palette.windowBackground` or `Palette.surface`. A card,
  a code block, the composer and a section header may paint their own ground; a column may not.
- A control that floats over content (a pill, a bar, a floating panel) uses
  `.glassEffect(.regular, in: shape)` or `.buttonStyle(.glass)`, not `.regularMaterial` with a
  border and a shadow, and several of them sit in one `GlassEffectContainer`.
- A pinned section header uses `.background(.bar)`, the system's bar material, not a flat colour.
- Corners: `Metrics.cornerLarge` for floating panels, `Metrics.corner` for rows, and a row inside a
  rounded container insets its plate by its own padding (`rowBackground(isConcentric:)`).

## Checking it

A picture of one window taken on its own never shows what is behind it, so it cannot tell glass from
a flat colour. `--window-ground-probe <dir>`, in a preview, puts a window of the preview's own behind
the main one, painted as a desktop would be: a mesh gradient from deep blue to orange, a white page
of black text and a dark terminal of green text. It photographs the two through one display filter
that names only the preview's own windows, and writes `<dir>/<ground>-<appearance>.png` and `.json`.
`seesThrough` is true when the colours behind reach the picture. `--select <workspace id>` opens a
workspace first. `--appearance` takes `light`, `dark`, `light-contrast` and `dark-contrast`, the last
two being the Increase Contrast appearances.

```sh
make preview
defaults write <the preview's bundle id> appearance.windowGround frosted
open -g ".build/preview/<name>.app" --args --window-ground-probe /tmp/ground --appearance dark --select <id>
```

Measured with the landing scenario (WCAG contrast of the text against the ground under it, at the
busiest part of the backdrop), Clear Glass first and Frosted second: transcript body in dark 5.3 to
8.5, the owner's own message bubble in dark 3.6 to 5.5, an inspector row in dark 4.6 to 7.8, the pull
request caption in dark 3.6 to 5.1; in light the body is 10.3 to 11.6. Solid gives the same figures
as the system does anywhere else.

What a preview cannot show: every photograph is of an inactive window, because opening the preview
with `open -g` never activates it, and the active appearance, the real desktop behind the window and
Reduce Transparency switched on in System Settings are only seen on the owner's own Mac.
