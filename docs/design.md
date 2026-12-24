# Mac app design

[Back to the README](../README.md) · [Desktop guide](desktop.md) · [QA checklist](qa.md) · [Agent guide](../AGENTS.md)

The app reads like a well-kept ledger: ruled lines instead of cards, figures in columns that add up, and one
large number that sits on the line of your net worth. Read this before you change how a screen looks. The tokens
live in `Studio.swift` and the shared pieces in `LedgerColumns.swift` (sections, rows, columns, totals),
`LedgerTable.swift` (long tables), `LedgerList.swift` (short ones with a selection, and what's in a details
panel), `ValueLineChart.swift` (the figure on the line), `FormLayout.swift` (forms) and
`DesktopComponents.swift`; use them instead of new colours, sizes or boxes.

## Rules

1. **Figures are ink.** A loss is red and always carries a minus sign or the word "Down". A gain
   in a table is ink with a plus sign. Red means value was lost, so a purchase, a withdrawal or a
   fee in Activity stays ink.
2. **Green is MarketPulse's own colour, used sparingly:** your line on a chart, the headline change
   when it's up, the gained part of a bar, the bars of your income, and the one prominent button. Never a whole
   column.
3. **Rules, not cards.** Sections are separated by space and a hairline. No filled panels, no
   shadows and no borders around content.
4. **A total is ruled off as in a book:** one darker line above, two below. Only for a row that
   adds up the rows over it.
5. **Numbers are right-aligned with tabular digits, and so are their headers.** Text is
   left-aligned.
6. **The page title appears once,** in the toolbar, with a one-line subtitle and always a hairline under it.
7. **One word per thing.** "Transaction" and "Activity", "holding", "Record", "price" for what a market
   quotes, "exchange rate" (never "FX rate"), and an alert as `DesktopAlert.words` has it. Sentence case,
   no tracked capitals, no labels in capitals.
8. **Colour never carries meaning alone.** A sign, a word or a symbol says the same thing.
9. **Nothing smaller than 11 pt.** Body text is 13.

## Tokens

| Token | Light | Dark | Use |
| --- | --- | --- | --- |
| `background` | `#ffffff` | `#1e1e1f` | Content |
| `raised` | `#f4f4f6` | `#29292b` | Hovered row, field, segmented track |
| `panel` | `#ffffff` | `#2e2e31` | What lies over the window: the command palette |
| `text` | `#1d1d1f` | `#f1f1f3` | Text and figures |
| `muted` | `#5f5f66` | `#b4b4bb` | Second lines, headers, axes |
| `gain` | `#127a56` | `#5fcba4` | Your line, the headline when up, the gained part of a bar |
| `loss` | `#b82622` | `#ff9a92` | Losses |
| `caution` | `#885500` | `#f0b14a` | Triggered alerts, cached prices |
| `fill` | `#157356` | `#157356` | The prominent button, under a white label |
| `line` | `#e6e6e9` | `#353538` | Hairlines between rows, gridlines |
| `panelLine` | `#dcdce0` | `#4a4a4e` | The same on a panel, and around it |
| `rule` | `#8b8b91` | `#77777e` | Total rules, reference ticks |

Asset classes keep their colour whatever their rank, always beside a name and a percentage: ETF
`#2f6db5` / `#5c98de`, equity `#b68126` / `#c6923c`, fixed income `#8a4f9e` / `#b57bc4`, funds
`#004f6a` / `#8ce3f8`, crypto `#8f1340` / `#eda6c1`, real estate `#666820` / `#b5d160`, cash and anything
else `#85858c` / `#8f8f96`. Any two can end up side by side, so a new one also has to be told apart from all the
others, by people who see red and green alike too.

Text needs 4.5:1 on every surface it sits on, and marks 3:1, in both appearances
(`tests/test_palette_contrast.py`). A selected row is a surface too: the system fills it with grey while the
keyboard's focus is elsewhere, and its text keeps its colours. Don't use `.secondary` for text: at 50% black
it's about 4:1. Selection and focus use the reader's own accent colour, with the system's label colours.

| Role | Size | Weight |
| --- | --- | --- |
| Figure on the line | 52 (44 in a narrow window) | Semibold |
| Panel figure | 28 | Semibold |
| Section title | 15 | Semibold |
| Body and figures | 13 | Regular, totals semibold |
| Second line | 12 | Regular, `muted` |
| Column header, axis | 11 | Medium, `muted` |
| Help, note | 11 | Regular, `muted` |

SF Pro throughout. Spacing steps are 4, 8, 12, 20, 28 and 48; the content margin is 28 and the gap
between columns 48. One-line rows are 28 points high, two-line rows 46, a total 36.

## The figure on the line

The value line runs the full width of the content area and the net worth figure rests on it.

- **Pointing at a day** turns the figure into that day: its date, value, that day's change and the
  change since the range began. A dot marks the day and the line after it fades. There is no tooltip.
- **Ticks** under the line mark days with recorded transactions, taller for money in, money out and
  trades. Pointing at one names what was recorded.
- **Honest wording.** Net worth also moves with deposits. When money added or taken out in the range
  is more than 0.5% of the starting value, the line says how much and gives no percentage. A change from
  zero or from a debt has none either: `StatusPayload.dayPct` and `DesktopPayload.dayPct(of:)` give today's.
- **Never short without a word.** Totals leave out what has no price or no exchange rate, and the engine still
  sends them. `DesktopPayload.complete` says whether they're whole: show a caution note under a total that isn't.
- **Keyboard:** the chart is one stop. Left and Right move a day, Shift a week, Home and End go to
  the ends, Escape returns to today.
- **VoiceOver:** one adjustable element that speaks the day, its value and what was recorded. The
  summary of a line (`Spoken.history`) has the change in the words on the screen.
- **Reduce Motion:** nothing animates. Figures never animate while pointing.
- **[Privacy mode](desktop.md#privacy-mode)** hides the line and every amount.

`ValueLineChart` is the whole of it, for any workspace: give it to a `LedgerPage` as its `line`,
with one series or two, and a closure that words the caption, the figure and the notes for today or
for a day pointed at. The comment at its top has an example.

- `ValueLineGeometry.swift` works out where everything goes, without a view. The scale opens upward
  until the line passes 16 points under the figures, and with room to spare the figures come down to
  meet it. `scripts/check_native_value_line.swift` checks that they stay 14 points apart on every
  range, at every width.
- The figures keep the room of the widest day in the range, so nothing moves while pointing.
- With two lines, each is named beside it, and pointing reads the first. Performance rests the gain on
  the space between net worth and the money put in, and names the net worth when a day is pointed at.
- `ValueLineWords.swift` words a change. Use `ValueChange` for any change in net worth: it's what
  says how much was added. A change that's mostly a deposit or a withdrawal is ink, not green or
  red, and so is one it can't be told of. `MoneyMoved` (`LedgerDerived.swift`) says which: ask it, not
  `payload.flows`, how much was added between two saved values. The popover's days (`GlanceDays`) are worded
  there too.
- The labels of an axis come from `Format.axis` together, so those in one unit have the same decimals: 10.75K,
  10.50K, 10.25K.

## Rows that lead somewhere

A row about something with a workspace of its own opens it with a click: wrap it in a `LedgerLink`,
which lights it up under the pointer and says where it goes in the tooltip. `Place` in
`PortfolioWindowDraft.swift` names every destination. The window's `draft.show(_:)` goes there with
the right thing selected and no filter in the way.

What needs attention is a row in Overview's **Worth a look**, not a banner. Banners are for the app
itself: an error, a confirmation, an update, the demo.

## Days and counts

- A day is `shownDay`: "Dec 11", or "Dec 11, 2025" in another year. Each is kept once it's been worked
  out, so a table can ask for the same ones again and again. One with a line to itself, as over a figure,
  is `LedgerDate.full`: "Friday, December 11, 2026".
- A time is `BridgeDate.shown`: "Dec 11 at 7:56 PM". A table's rows say `BridgeDate.row`, "Today at 7:56 PM",
  and a sentence `BridgeDate.relative`, "2 hours ago".
- A count has a string of its own for one ("1 holding"), and nothing or a sentence for none, never "0 holdings":
  English and French don't agree on what zero is.

## Over the window

**The command palette** (⌘K, `CommandPalette.swift`) is the one thing with a shadow. It's 556 points
wide, 112 from the window's top, and doesn't dim what's behind it. Rows are 36 points: an icon, what
it is, a muted detail, and at the end an amount or a shortcut. The chosen row has the system's
selection colour. What it can do is listed in `CommandPaletteItems.swift`, in the menus' words: a new
command goes in both. It finds things from what the app already has, never from the network, and it
never saves: an entry typed in it opens the form.

**The menu bar's popover** (`MenuBarPopover.swift`) is a page 320 points wide: the figure at 28 points,
the last 30 days as on Overview, then ruled tables with totals. Its colours are the terminal theme's
(`Palette`), as Settings says, made readable where the theme's own are too faint. Opening it waits for
nothing, and it still works when only `status --json` answers.

## Menus

File is for the ledger (record, import, export, back up), View for how the window shows it (sidebar,
details, amounts, refresh), Workspace for the ten workspaces, and Edit has **Find Anything…**. A command
is in one menu, with its shortcut. Menu bar installs show no menus, so the toolbar's and the popover's
**…** repeat the few they need.

## Layout

The window opens at 1,200 points and narrows to 800. Below 960 points of window width, two columns
become one in reading order, the figure drops to 44 points, and tables fold their least important
columns into a second line. French labels run about a quarter longer: let headers wrap and size
buttons to their label.

| Workspace | What it answers |
| --- | --- |
| Overview | What do I have, what moved today, does anything need me? |
| Performance | How did I get here, and how fast? |
| Holdings | What do I own, at what cost? Selecting one opens its details |
| Allocation | How far am I from my targets, and where should new money go? |
| Watchlist | What am I watching for? |
| Activity | What did I record? |
| Accounts | What is where, and how much room is left? |
| Income | What do my holdings pay me? |
| Tax | What do I report, and what can I still do this year? |
| Automation | Is it all still running? |

An empty state is one sentence and one button where the first row would be, without an illustration.

A figure that can't be worked out is "—", with the reason on the row's second line or in its tooltip.
What's typed is answered beside the field: `Studio.caution` when it can't be used. An answer worked out as
the reader types waits a quarter of a second and leaves the last one on screen until it's ready, without a
spinner (`InvestPlanner`).

## Rows you can select

- A table of any length that has the page to itself is a `LedgerTable`. One short enough to draw whole, on a
  page with other sections, is a `LedgerList`: the same keys, selection colours and context menu, inside the
  page's own scrolling. Its rows can also be put in another order.
- A `LedgerTable`'s total stays at the bottom, and the last rows shown fade into it while there are more under
  them: ruled off right under a row, it would read as the total of the rows in sight.
- What's selected in Holdings, Activity or Accounts has details: on the content's background beside the
  table from 960 points of window, in a sheet over it below that. `DetailsPage` lays them out. A
  `DetailsHeading` has the name and one figure at 28 points; then come `LedgerFact`s, and sections whose
  rows are `DetailsLink`s where they lead somewhere. The `DetailsFooter` stays in sight at the bottom with
  what can be done with the selection.
- Something that's done on a row can be undone from the message that says so (`perform(…, undo:)`), or asks
  first when it can't be. A change that shows by itself, such as a new order, has no message.

## Forms

Every sheet is a `SheetLayout` of `FormGroup`s and `FormRow`s (`FormLayout.swift`), 500 points wide. A family of
sheets has a file of its own: `TransactionForm`, `AccountForms`, `AssetForms`, `AlertForm`, `TargetsSheet`,
`ImportSheet`, `RestoreBackupSheet`, `WelcomeSheet`.

- The title says what the form does. There's no sentence under it unless a person has to know something before
  they start.
- The fields' names stand in one muted column and the fields in another. Figures are typed on the right, so
  they line up over the total. Every field has the same edge (`fieldEdge`), dark enough to find: the system's own is
  barely there on a sheet.
- Only the fields the entry uses are there. One with a usual answer, such as an account, starts with it. What
  the app knows, such as the latest price or how many are held, is offered beside the field as a link: a person takes
  it, and nothing is filled in behind their back.
- Under a field there's at most one line, a `FormNote`. A problem (red, and only once Save has been tried) comes
  before a caution, and a caution before help. Help is for where a person would really be stuck; the rest is a
  tooltip.
- Save is never greyed out because something is missing: it says what, aloud too for VoiceOver (`announce`), and
  puts the cursor there.
- `FormTotal` says what will be saved, ruled off as a total. It says exactly what the command records, currency
  included, which `scripts/check_native_models.swift` checks for every type of entry. It doesn't change height, so
  the buttons stay put.
- `FormButtons` has Cancel and the action, named, on the right. Return saves and Escape cancels. Anything else
  is on the left. An action that replaces everything, such as Restore, is red and has no key.
- The first empty field has the focus. An edit leaves it alone, since any field could be the one.

Settings uses the same rows, with a wider column of names (`\.formNames`) and a hairline between groups.

## What redraws, and when

The app refreshes every minute, and usually only prices have changed, or nothing. Every
workspace is inside a `Gate`, and redraws only when its key in `DesktopViews.swift` does:

- `ledgerVersion` goes up when the ledger changes (an entry, an account, room, the base currency, the
  day) and `valuesVersion` when anything else on screen does. A workspace lists the ones it needs.
  Activity, for one, doesn't follow prices.
- A new field of the desktop JSON belongs to one of the two, in `LedgerSnapshot.swift`.
  `scripts/check_native_models.swift` changes every field in turn and fails if neither moved.
- A workspace takes `let model`, never `@ObservedObject var model`, and so does the window: the model
  publishes several times per refresh. What has to follow it is a small view of its own, such as
  `RefreshNowButton`, the notices above the workspace, or a toolbar button, which needs only `model.menu`.
- macOS lays the whole toolbar out again when anything in it comes, goes or changes, so a refresh leaves it
  alone: the spinner is always there, hidden while it's still, and what changes as a refresh starts and ends is
  in `model.menu.refreshed`, which only the menus follow. The sidebar's list is likewise apart from the lines
  under it.
- In a workspace, that model is for actions only. What it shows comes as values: `payload`, or
  `report: model.taxReport`. SwiftUI skips a view whose inputs are all the same, even once its `Gate` has
  opened, and the model is always the same one. `tests/test_native_payload.py` checks this. A part of a
  workspace takes only the values it shows, not `payload`: comparing two of those goes through every entry.
- A button that changes the ledger ends with `.needsEditing()`, so a save greys it out without
  redrawing the workspace. In the toolbar and a table's context menu, use `.needsEditing(model.menu)`.
- The controls over a table go in a `FilterBar`, as `FilterMenu`s that read as what they're set to, in semibold
  when that leaves rows out, and a `LedgerSearchField`. **Clear filters** follows the menus while one does.
  Another line of controls that has to wrap in a narrow window goes in `SideBySide`. `ViewThatFits` measures
  every arrangement again with each redraw of the window, which is slow with pickers in it.
- Two parts of a page side by side go in `PageColumns`. An `HStack` measures every row of both some ten times
  as the page opens, and again as it closes. Our own layouts are a `FixedLayout` for the same reason.
- A part of a page that writes to a value of the page's, as a table does to its selection, takes it as a
  `HeldBinding`. With a plain `@Binding`, SwiftUI draws the part twice as the page opens and once more as it
  closes. For the same reason, what a page looks up as it opens is published only when it changed.
- A menu behind an icon alone, like **More** (…) in a `DetailsFooter`, is an `IconMenu`: it's as high as
  the buttons beside it, which the system's isn't.
- A report that takes long loads when its workspace opens, and stays on screen while a new one loads
  (`OnDemandReport`).
