# Design

## Context

`system-view-pages` fits and fills pages by measuring them, and lays out `.sv-grid`, `.sv-panel`, `.sv-panel-body` and `.sv-stack` by CSS. In secant-systems `View.section`, `View.grid` and `View.stack` write these classes. Four lists there have a greatest height of their own, each with its own styles. Tailwind does not scan definitions, so a class the service does not use has no effect there.

## Decisions

### A module of their own

`SecantServiceWeb.SystemView.Layout` has the four components. `Widgets` has about 2,000 lines, all about roles and values; layout knows neither. A definition imports both.

*Alternative:* in `Widgets`, with one import less. It would be the only part of it without a `sys`.

### Components

- `sv_panel`: `title`, `subtitle`, the slot `actions` beside the title, and the content. The heading is an `h3`.
- `sv_grid`: `min`, the least width of a column, 26rem if not given.
- `sv_stack`: panels on top of each other in one column.
- `sv_scroll`: content that can grow, at most `height` high (24rem if not given). `divided` draws a line above and below, for a form whose buttons follow. `label` names it and makes it reachable by keyboard (`role="region"`, `aria-label`, `tabindex="0"`): for content without a field or button in it.

All four take `class` and global attributes (`id`, `data-…`).

The styles of `sv_scroll` are a class in `app.css`, as definitions cannot rely on Tailwind. A plain one has no padding or margin, as the lists have none today; the outline of a field in it is drawn inside of the field's edge, so that it is not cut off. A `divided` one has the padding of today's technique forms (0.5rem 0.25rem, taken back at the sides by a margin), where an outline has its room.

In the queue editor, the queue and the finished runs keep their `<ol>` with its id inside `sv_scroll`. The queue's drop area, `data-queue`, goes to the scrolling element around it, so it stays the part that is visible; an empty queue keeps its own. The technique forms keep their ids, one per technique, their gap (`class="flex flex-col gap-2"`) and `data-scrolled`; the parameters that can only be read are named instead of having a bare `tabindex`.

Heights stay those the lists have now (12, 16 and 24rem). One height for all would change the layout of pages: the compounds of the gas analysis at 24rem would not fit into two rows any more.

### Checks in the tests of the definitions, not at a load

A test in secant-systems reads the sources for breakpoint classes. `SecantSystems.ViewCase` renders the views of all tests, with sim nodes and with sample modules. It refuses a view of `lib/` in which a page, also one not on screen, has neither a grid, a panel nor a fitted drawing. So a view without a sim node is checked too. The battery hotel is exempt by name: its cards are links to the slots, not panels, and it looks as it should. At a load these checks would turn a matter of looks into a view that does not open.

### Checklist in the guide

What to put on an overview, what to compare side by side, and where colour helps are choices of an author, not promises of the service. They are in the guide, not in a specification:

1. Put what one looks at first on the overview, a drawing where there is one. Give the parts of the setup pages of their own.
2. Put what can grow into `sv_scroll`, and buttons that must stay in sight outside of it.
3. Give plots that are to be compared the same `height`, and rows above them that stay on one line.
4. Use a coloured choice where colour helps to recognise a value, for example a gas.
5. Reuse the panel of a part in every system that contains it, so that it looks the same everywhere.

## Risks / Trade-offs

- [An older service does not have the module] → secant-systems is released after the service, as for `system-view-pages`; an older one keeps its last good definitions.
- [Two names for one thing, `View.section` and `sv_panel`] → the helpers of secant-systems only call the components; its guide names both.
