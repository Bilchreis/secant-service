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

`body` and `pages` exclude each other. What the view reads and runs stays declared for the view as a whole: matching, the history's reads and the server's check of writes do not change. `key` is what the address carries, of lower case letters, digits, `-` and `_`, and unique in the view. `title` is not empty, and an empty list of pages is refused. The struct no longer enforces `body`; the check at a load does.

*Alternative:* a tabs component inside the body. The tabs would then not be in the sticky header, whose height the fitting needs, and the address would have to be passed through `sys`.

### `roles` says what a page is about

A list of role paths, of modules or subsystems, optional. It does two things:

- **Fault mark**: the worst state of `status` among the declared roles that are one of them or under one: error (400–499, or a status that cannot be read), else warning (200–299). As for `sv_status`, a role whose node is offline has no state; the header says that it is offline.
  The tooltip names all roles with a fault, errors first.
- **Presence**: a page other than the first is left out, of the tabs and of the document, when it names roles and `part_state/2` is `:absent` for all of them. While none of them is there but one is missing, the page of the service says so above the body, but not on the first page, whose drawing is there without them: panels usually leave out what is not there, and the page would be empty. This covers parts that left with their node.

The first page is always there, whatever it names. An overview names only what is on no other page (the abstraction layer's: the gas analysis), as it would repeat every other mark otherwise. With one page left there are no tabs.

### All pages are rendered, one is shown

Every page that is not left out is in the document, in its own container, and all but the current have the `hidden` attribute. A component's state, a field's text and a chart's window then survive switching without any code for it, in both views. Switching sends the changed attributes only.

The cost is that of today, when the same panels are below the drawing: they render and update although out of sight.

Pages are iterated by key, over what the view declares and nothing that changes. Which page is on screen and the faults are assigns of their own: a switch then sends attributes and tabs, but no body; a value sends no tabs; and a fault sends its tab and the widgets that show it.

A chart that starts on a hidden page has no size. The time chart loads and trims its data as today and is laid out again when it first gets a size: a title otherwise stays cut off at 80 px. The x–y chart draws once it has one. Both ignore a size of zero later, and one drawn while out of sight, for another theme or new data, is laid out again. Sparklines work this way today.

*Alternative:* rendering the current page only. Every definition with state would have to keep it elsewhere, and a queue half edited would be lost by a look at the overview.

### The address

`?page=<key>`; the first page has none. Tabs are `<.link patch>`, so back and forward go through pages. A key the view does not have, or whose page is absent now, shows the first page and leaves the address alone, so the page comes back with its part. The page that is asked for is therefore kept apart from the one on screen, also while the node is starting or a recording has no view at the time shown. Everything that builds an address of the same system has it: scrubbing, interval, lanes, another run, the reload after new definitions, and the links between live and history. A switch to another system or node starts at its first page.

A patch can also bring the address of another system, with the browser's back button. The live view then opens it anew, as the historical view does.

In the historical view the tabs carry time, interval and lanes, during playback the time on screen. While it plays nothing but the page is taken from an address, so a switch does not throw playback back. An address without a time is one of the end, also when back brings it.

### Tabs in the header's second row

A `<nav>` of links with `aria-current="page"`, at the left of the row that also has missing parts and conflicts, so there is at most one row more. On narrow windows it scrolls sideways. In the historical view it is a second row of the header, above the timeline. The mark is an icon with its state in the tab's text for screen readers and the roles in the tooltip.

*Alternative:* the ARIA tabs pattern. It is meant for panels without an address, and takes arrow keys and focus handling; links work without a script and can be opened in a new browser tab. The tabs of systems are links for the same reasons.

### Scrolling

Each page is a section with the frame that a body has today. From 768 px, a page of a view with pages has a `max-height` of what the bars leave, the calculation for a drawing without the 26 px of its frame, and not less than 346 px (320 + 26), and scrolls by itself. So a fitted drawing alone on a page always fits exactly. Browsers restore the scroll position of an element that was hidden (checked in Chrome), so each page has its own. On phones the document scrolls, as today, and has one position for all.

The rule that shows the Fit switch asks about the page on screen.

### Definitions

- Abstraction layer: *Overview* (drawing, and the mark for the gas analysis, whose plots are in it), *Gas routing*, *MFC groups* (with the calibration, which calibrates their MFCs), *Reactor*, *Sample changer*.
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
