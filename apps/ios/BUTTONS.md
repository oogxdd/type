# Paper buttons: open question

The paper has three kinds of round buttons: the **menu** button (top left),
the **record** button (bottom right) and the menu's own **Close** and
**filter** buttons. All are a 38 pt circle on `secondarySystemBackground` with
a hairline border, inside a 44 pt target (`PaperIconButton` in
`Sources/MobileWorkspace/PaperControls.swift`).

The owner is not happy with how the menu button looks as a *button*. The icon
(`line.3.horizontal`) is fine. Changing one button alone does not settle it:
the record button and the menu's buttons should be rethought together.

## Tried

- **Bare icon, no circle** (commit `0912dd8`, reverted right after it). The
  icon alone, 19 pt, in the theme's text color at 55% (like the dimmed date),
  near full strength while pressed, same place and 44 pt target. The reasoning:
  the menu button now shows only at the top of the page, over bare paper, so it
  needs no plate to stay legible. The circle is the only "plastic" element on
  a page whose other chrome (date, pull hints, status bar fade) is drawn in the
  paper's and text's colors. The owner kept the circle for now.

## Constraints to keep

- 44 pt touch targets; VoiceOver labels unchanged.
- The menu button scrolls up and fades with the first line and hides while
  writing (Menu button only at top). An undecided idea: let an extra tap bring
  it back on a scrolled note.
- Record is the page's main action and stays easy to find.
- Every theme (System, Light, Paper, Sepia, Slate, Black, custom) must work;
  derive colors from the theme rather than system grays where possible.

## Directions not tried yet

- iOS 26 Liquid Glass (`glassEffect`) for floating controls. It suits content
  under the controls; over plain paper it may read as a gray blob.
- One shared style for all paper buttons (menu, record, Close, filter), so a
  change applies everywhere at once.
