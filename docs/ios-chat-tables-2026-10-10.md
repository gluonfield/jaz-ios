# iOS chat tables — 2026-10-10

Request: Markdown tables on iOS look ugly; match the improved desktop design (desktop `982ff572`, `docs/requests-chat-tables.md` in the desktop repo).

- [x] Draw tables on a card with no column lines: a heavier rule under the bold, left-aligned header and hairlines between rows, top-aligned cells at prose size, GFM alignment preserved.
- [x] Size columns to their content instead of a fixed 132 pt, scrolling sideways only when needed.
- [x] Verify rendered tables in the simulator, run the unit suite and commit.

## What changed

`MarkdownTable` now uses a `Grid` on a card: surface fill, a 60% border ring, card radius, and padding of 0.25 em vertically and 1 em horizontally. The header row is semibold with a 1.5 pt rule beneath it, and body rows are separated by hairlines. Cells pad 0.6 em vertically and 0.75 em horizontally, with no outer padding on the first and last columns, as on desktop.

`MarkdownTableColumns` gives each column the width of its widest cell on one line, with its longest word as the floor, which approximates the browser's automatic table layout. If the table fits, the spare room goes to the last column. If it is too wide, columns narrower than a quarter of the width keep one line, so dates and amounts don't wrap, and the long columns share the rest in proportion to how much they can wrap. A table that still cannot fit scrolls sideways inside its card, with columns kept at a readable width instead of being squeezed to single words.

## Verification

- A local fixture server answered with three tables: events with a linked first cell, a right-aligned price table, and a six-column table wider than the screen. All three rendered in the simulator (`../.jaz-attachments/20261010-chat-tables/`). Dates and amounts stay on one line, numbers align right, and the wide table scrolls inside its card.
- Unit suite: 148 tests, 145 passed, 0 failed, 3 skipped (real-audio voice tests).
- Not verified: a physical iPhone, or a light-themed card (the app forces dark mode).

## Known gap

Desktop also fixed text after a wrapped inline link starting a new line. On iOS, a link (its favicon and label) wraps as a block and the following text, such as ". It explicitly…", starts on the next line. That needs links to flow inline in the paragraph's text, a separate change to `MarkdownInlineFlowText`.
