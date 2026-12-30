# Design

How secant looks and speaks, for whoever adds a page, a widget or a system
view. The values are in `assets/css/app.css`; this says what they are for.

## The idea

A control room, not an admin panel. People look at secant from across a
hutch, at night, while something expensive is cold. So it is calm when all is
well and plain when it is not:

* **The spine never moves.** Navigation, the Advanced switch and the pulse
  are on the dark bar at the left of every page (at the top on phones).
* **The pulse answers the first question.** "All steady · 10 recording", or
  which equipment is offline, on every page (`SecantServiceWeb.PulseLive`).
* **Quiet when fine.** What is idle has a green dot and no word beside it in a
  list. Colour is for a status, never for decoration.
* **A status is always a word too**, never only a colour.
* **A clear outline is a widget.** What belongs together has a dark line
  around it, and only that: lines inside a widget are pale.
* **The mark keeps its colours**, whatever the theme or the ground.

## Words

Write names as people say them: `SecantService.Util.display_name/1`, or
`<.tech_name name="gas_dosing" />`, which shows "Gas Dosing", and `gas_dosing`
with the advanced details. Sentence case everywhere, no capitals for emphasis.
A button says what it does ("Open view"), an empty page says what to do next.

## Numbers

A reading shows at most five significant digits and three decimals
(`SecantServiceWeb.ValueFormat.reading/2`), or as many decimals as the node
asks for (`fmtstr`, `"%.2f"`); all its digits are in the tooltip. What a node
accepted, and the limits of what can be sent, always have all of them.

## Everyday and advanced

The Advanced switch adds what only developers and sample environment staff
need. It is off until switched on and kept per browser, as `data-advanced` on
`<html>`. It works in CSS alone, so it costs the server nothing:

| Class | |
| --- | --- |
| `sc-adv` | shown with the advanced details only: addresses, UUIDs, interface classes, data types, JSON, schema references |
| `sc-plain` | shown without them, where something takes their place |

Modules and parameters that a node marks with the SECoP property `visibility`
as `advanced` or `expert` (`ww-`, `w--`) are folded away as well, and a note
says how many. A module with a warning or an error is never folded, and
nothing may be reachable in the everyday look only.

## Grouped and compact

The module cards of a node with several groups have a heading for each group,
or, when the user chooses Compact in the node's header, share one grid in the
same order. Like the Advanced switch this is kept per browser and works in CSS
alone, as `data-module-groups` on `<html>` (`on` unless chosen otherwise):

| Class | |
| --- | --- |
| `sc-grouped` | shown with the headings only: the headings themselves |
| `sc-ungrouped` | shown without them: the group's name on a card |

## Pieces

| Class | For |
| --- | --- |
| `sc-panel` | a widget: what belongs together, with its outline |
| `sc-panel sc-panel-soft` | the ground around widgets, and the bars above them |
| `sc-title` | the title of a page, or `title` of `Layouts.app` |
| `sc-label` | the heading of a group |
| `sc-chip` | a small fact beside a name |
| `sc-status` | a status as a tinted pill, with its `text-st-*` colour |
| `btn btn-primary` | the one thing to do here |
| `btn sc-btn` | every other button |
| `sc-seg` (`sc-seg-sm`) | one of a few: tabs, ranges, filters; the current one by `aria-pressed`, `aria-selected` or `aria-current="page"` |
| `sc-empty` | nothing to show, and what to do about it |

Colours are named by what they mean: `base-*` for surfaces, `edge` for
the outline of a widget, `line` for hairlines, `muted` for secondary text, `ink` for the accent as text, `st-*` for
the SECoP status ranges (`st-*-fill` for a dot or a shape). Both themes define
all of them; a colour of its own in a template does not follow the theme.

Text is Inter Tight. JetBrains Mono is for what is typed or copied and for
values in columns, not for labels.
