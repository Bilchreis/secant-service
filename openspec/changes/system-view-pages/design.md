# Design

## Context

- A view gives one `body`, a function component whose only assign is `sys`. The page fetches it when it loads (`Systems.view_body/1`) and calls it with the change tracking of `sys`, so an update sends only what changed.
- The live view has no `handle_params`; the historical view has one, and keeps time, interval and lanes in the address.
- The queue editor of a potentiostat keeps its draft in a LiveView component, which lives as long as it is rendered. Text typed into a field lives in the browser as long as the field is.
- `fit-system-views` measures the sticky header as `--sv-bars-h` and switches on `:has(.sv-fit)`.
- The panels that become pages are rendered today, partly in a closed `<details>`.

## Decisions

### Pages are declared by the view, and the page draws the tabs

    %SystemView{
      required: …, optional: …, commands: …,
      pages: [
        %{key: "overview", title: "Overview", body: &overview/1},
        %{key: "reactor", title: "Reactor", roles: ["heating", "reactor_pressure"], body: &reactor/1}
      ]
    }

`body` and `pages` exclude each other. What the view reads and runs stays declared for the view as a whole: matching, the history's reads and the server's check of writes do not change. `key` is what the address carries, of lower case letters, digits, `-` and `_`, and unique in the view.

*Alternative:* a tabs component inside the body. The tabs would then not be in the sticky header, whose height the fitting needs, and the address would have to be passed through `sys`.

### `roles` says what a page is about

A list of role paths, of modules or subsystems, optional. It does two things:

- **Fault mark**: the worst state of `status` among the declared roles that are one of them or under one: error (400–499, or a status that cannot be read), else warning (200–299). As for `sv_status`, a role whose node is offline has no state; the header says that it is offline.
- **Presence**: a page with `roles` is left out when `part_state/2` is `:absent` for all of them. A part that is expected and missing keeps its page, which shows it as missing.

An overview names no roles: it is always there, and has no mark, as it would repeat every other mark. A subsystem that is on no page's `roles` is marked nowhere; that is up to the definition.

### All pages are rendered, one is shown

Every page is in the document, in its own container, and all but the current have the `hidden` attribute. A component's state, a field's text and a chart's window then survive switching without any code for it, in both views. Switching sends the changed attributes only.

The cost is that of today, when the same panels are below the drawing: they render and update although out of sight. Charts out of sight already neither draw nor catch up until they are visible.

*Alternative:* rendering the current page only. Every definition with state would have to keep it elsewhere, and a queue half edited would be lost by a look at the overview.

### The address

`?page=<key>`; the first page has none. Tabs are `<.link patch>`, so back and forward go through pages. A key the view does not have, or whose page is absent now, shows the first page and leaves the address alone, so the page comes back with its part. Everything that builds an address of the page itself keeps the page: scrubbing, interval, lanes and the reload after new definitions. So do the links between live and history. A switch to another system or node starts at its first page.

### Tabs in the header's second row

A `<nav>` of links with `aria-current="page"`, at the left of the row that also has missing parts and conflicts, so there is at most one row more. On narrow windows it scrolls sideways. In the historical view the row is the same, in the header above the timeline. The mark is an icon with its state in the tab's text for screen readers and the roles in the tooltip.

*Alternative:* the ARIA tabs pattern. It is meant for panels without an address, and takes arrow keys and focus handling; links work without a script and can be opened in a new browser tab. The tabs of systems are links for the same reasons.

### Scrolling

From 768 px, a page of a view with pages has a `max-height` of what the bars leave, the same calculation as for a drawing without the frame's 26 px, not less than 320 px, and scrolls by itself. A fitted drawing alone on a page fits exactly. Browsers keep the scroll position of an element that is hidden, so each page has its own. On phones the document scrolls, as today.

The rules that ask whether the view has a drawing (the Fit switch, the frame around the body) ask about the page on screen.

### Definitions

- Abstraction layer: *Overview* (drawing), *Gas routing*, *MFC groups* (with the calibration, which calibrates their MFCs), *Reactor*, *Sample changer*.
- Hardware layer: *Overview*, *Gas analysis*, *Reactor*, *Gas dosing*, *Sample changer*.
- Battery hotel slot: *Cell* (queue, drawing, voltammogram), *Pressure and temperature*.

The `<details>` around panels go away with it.

## Risks / Trade-offs

- [The first load is as large as today although less is on screen] → accepted; measured in task 4.2.
- [The tabs take about 30 px of height, 5 % of a drawing on a laptop] → only views with pages have them.
- [A definition forgets a role in `roles`, and a fault goes unmarked] → the drawing shows it; the guide says so, and a test in secant-systems checks that every role with a status is on a page of its view.
- [Several scrolling areas: page, wide table, drawing at 100 %] → each has one direction in the common case, except for a drawing at 100 %.
- [secant-systems needs the newer service] → released after it; an older service keeps its last good definitions and reports the load as failed.

## Migration Plan

Deploy the service, then release secant-systems. To roll back, first secant-systems, then the service. The struct gains a field; compiled definitions are built again when the service starts.
