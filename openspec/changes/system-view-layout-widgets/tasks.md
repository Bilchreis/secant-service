# Tasks

Tests run with `mix test`. Nothing here starts the app against the development database.

## 1. Components

- [ ] 1.1 Add `SecantServiceWeb.SystemView.Layout` with `sv_panel`, `sv_grid`, `sv_stack` and `sv_scroll`, and the CSS of `sv_scroll`; verify markup, classes and attributes with component tests
- [ ] 1.2 Verify that a directory of definitions that uses them loads in `Systems.Build`

## 2. Guide

- [ ] 2.1 Use the components in the first example and in *Fitting the window* of `guides/system-views.md`, and in the sample definition, and add the checklist; verify that the first example compiles, that the examples which tests load still do, and that none has a breakpoint class

## 3. secant-systems

- [ ] 3.1 `View.section`, `grid` and `stack` call the components, and the compounds table, the queue, the finished runs and the technique forms use `sv_scroll`; change the tests that look for `data-queue` on the list, and verify that all others pass as they are
- [ ] 3.2 Refuse breakpoint classes in `lib/`, and in `ViewCase` pages without a grid, a panel or a fitted drawing; verify that each check fails for a breach
- [ ] 3.3 Point to the checklist in `AGENTS.md` and `guides/writing-systems.md`, name `SystemView.Layout` beside `View` in the latter, and use the layout in both of its examples

## 4. Checks

- [ ] 4.1 In a browser, before and after, live and historical, at 2560 × 1305, 1920 × 950 and 1536 × 730: columns, scale and growth of every page are the same, and so are the places and sizes of its panels and of the lists that scroll
- [ ] 4.2 In a browser, on a page with the service's CSS: four panels of plots in two rows of two; a named table of 40 rows can be focused and scrolled with the arrow keys; short content takes its own height; the outline of a focused field at the edge is whole, plain and divided
- [ ] 4.3 Run `mix precommit` in both repositories and fix what it reports
- [ ] 4.4 Once the service change is on its `main`: update `mix.lock` of secant-systems to it, so that its CI compiles and loads (`check_systems`) against a service with the module
