# Design

## Context

See [proposal.md](proposal.md) for why. All of this is about `main` from 0.13.0 on:

- `ModuleGrid.module_grid/1` renders one CSS grid. Each group is a `<section class="contents">`, so all cards are items of the same grid and only the heading (`col-span-full`) starts a new row. With more than one group it sets `headed`, which renders the headings and leaves the group's line out of the cards.
- View choices per browser exist: `window.secantViewChoices` in `root.html.heex` sets an attribute on `<html>` before the first paint, `view_prefs.mjs` stores it and follows other tabs, and the `ViewChoice` hook works the buttons. The Advanced switch and Fit / 100 % use them.
- The server does not know these choices.

## Goals / Non-Goals

**Goals:**

- Reuse the view choices as they are, with no new JavaScript.
- No round trip to the server, and no card that is moved or mounted again, so that sparklines and typed text stay.

**Non-Goals:**

- A general system for user settings.

## Decisions

### A view choice in CSS, not an assign

A new entry `groups: { key: "secant:module-groups", attr: "data-module-groups", values: ["on", "off"], from: 0 }`. The first value is the default from `from` pixels on, so `on` holds at every width.

The server renders both settings when there are several groups: the heading with the class `sc-grouped`, the group's line on the card with `sc-ungrouped`. CSS hides one of them:

```css
html[data-module-groups="off"] .sc-grouped,
html:not([data-module-groups="off"]) .sc-ungrouped {
  display: none !important;
}
```

Without the attribute it is grouped. A heading can have `sc-adv` as well; it is hidden when either rule hides it, which is what is wanted.

*Alternative: an assign with an event.* The server learns the stored value only once the socket is connected, so every load would show the headings first. It would also need storage of its own.

### Compact keeps the order by group

Compact hides the headings and does not sort again, so it is what the dashboard showed before #308. The names on the cards make sense because cards of a group are beside each other.

*Alternative: all modules by name.* In CSS (`order`) the order on screen would differ from that of the keyboard and of screen readers. On the server it would move live components between parents, with the flash described above. It can become a third value later if someone asks for it.

The sections and their labels stay in both settings: they still say truthfully for a screen reader which cards belong together.

### Two buttons, "Grouped" and "Compact"

An `sc-seg` with two `ViewChoice` buttons that have a `data-value`, like Fit / 100 %, in a `role="group"` with a label. The hook already sets `aria-pressed` on them.

*Alternative: one switch "Groups".* The hook reports a `role="switch"` as on while the *second* value is in effect. The default is the first, so it would read "off" while grouped, and the hook would have to change. "Ungrouped" is avoided as a label because it is the heading of modules without a group.

### In the actions of the node's header

The buttons go into the `:actions` slot that the dashboard gives `node_header`, before History. A row of their own above the grid would take height, which is what compact is meant to save. The data browser uses the same header without that slot, so it does not get them.

They show when there is more than one group *of cards*. Channels of an acquisition have no card of their own, so this is not the number of groups in the list at the side. The grid and the header must agree, so the grouping of cards moves out of `module_grid/1` into a function in `DashboardComponents` that both use.

### Acquisition cards name their group

`acquisition_card` never showed the group, so in compact nothing would say it. It gets the same line as `card_shell`, by the same rule: always with a single group, as `sc-ungrouped` with several. Channel tiles stay as they are, inside their controller's card.

## Cost

No migration, no query and no change to plots. The first render has one short line more per card with a group; switching sends nothing to the server.

## Risks / Trade-offs

- [Tests cannot see what CSS hides] → LiveView tests check the classes, as for `sc-adv`; the node tests check the default and storing; the result is looked at in a browser.
- [The header's row of buttons gets longer and may wrap on narrow windows] → It wraps already. Checked at phone width and between `lg` and `xl`, where the panel leaves the least room.
- [Compact still has gaps around acquisition cards, which take a full row] → Accepted; it was so before #308.
- [A browser that blocks storage altogether] → Not covered: LiveView's client itself does not start then, so no page of the service works. A write that fails is handled by `view_prefs.mjs`.
