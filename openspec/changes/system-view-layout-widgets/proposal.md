# Proposal

## Why

With `system-view-pages` the service fits every page to the window and lays out its panels. A definition gets that only if it uses the right class names in the right places, and only the guide tells it so. The components that do it are in secant-systems, the guide's first example still uses breakpoints, and lists that scroll by themselves are written by hand each time. The next view should get the same design without its author knowing all that.

## What Changes

- The service has **layout components** for definitions: `sv_panel`, `sv_grid`, `sv_stack` and `sv_scroll`. The helpers of secant-systems call them, and look as before.
- The **guide** uses them from its first example on, and has a short checklist for the design of a view. The guide and `AGENTS.md` of secant-systems point to it.
- **Tests in secant-systems** refuse breakpoint classes in definitions, and pages that have neither a grid, a panel nor a fitted drawing.

The classes `sv-grid`, `sv-panel`, `sv-panel-body` and `sv-stack` stay, so definitions that use them keep working.

### Out of scope

- Changing how any existing view looks.
- Refusing definitions at a load for their layout. What a page needs depends on the setup, and a view that is not laid out well still works.
- A component for the synoptic drawings; `sv-fit` stays a class.

## Capabilities

### New Capabilities

- `system-view-layout`: components a definition lays out its panels with.

## Impact

- **secant-service**: new module `SecantServiceWeb.SystemView.Layout`, `app.css`, the system views guide, the sample definitions.
- **secant-systems**: `HZB.Systems.View`, the compounds table and the lists of the queue editor use the components; guide, `AGENTS.md` and tests. It needs a service with this change, so the service is released first.
- No migration, no new query, no change to what is read from or written to nodes.
- Builds on `system-view-pages` and is archived after it.
