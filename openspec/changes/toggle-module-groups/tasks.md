# Tasks

Start from `main` at 0.13.0 or later, which has the headings of #308. Nothing here starts the app against the development database.

## 1. The choice

- [x] 1.1 Add `groups` to `window.secantViewChoices` in `root.html.heex`; verify in `assets/js/view_prefs.test.mjs` that it is `on` at 375 and 2560 pixels, that toggling stores `off` under `secant:module-groups`, and that the inline script applies a stored `off`
- [x] 1.2 Add the rules for `sc-grouped` and `sc-ungrouped` to `app.css` beside those for `sc-adv`, and describe both classes and the choice in `guides/design.md`; verify that `mix assets.build` passes

## 2. The cards

- [x] 2.1 Move the grouping of cards (without claimed channels, controllers apart) from `module_grid/1` to a function in `DashboardComponents`; verify with a unit test for its order, for channels in another group than their controller, and for a node without groups, and that the existing dashboard tests pass unchanged
- [x] 2.2 With several groups, mark headings `sc-grouped` and render the group's line on module and system cards as `sc-ungrouped` instead of leaving it out; verify by adapting the test "several groups have headings, and then the cards do not name theirs", including a heading that is `sc-adv` too, and that "a single group has no heading, its cards name it" still passes with a line that is not `sc-ungrouped`
- [x] 2.3 Give the acquisition card the same line; verify in `acquisition_card_test.exs` with one group, with several, and without a group

## 3. The switch

- [x] 3.1 Add the buttons "Grouped" and "Compact" to the actions of the dashboard's header, only when there is more than one group of cards; verify with LiveView tests that both are there with several groups, and neither with a single group, without groups, when only a channel is in a second group, and in the data browser

## 4. Checks

- [x] 4.1 In a browser against a copy of the service with its own database and node discovery off, with a node of several small groups and an acquisition: switch both ways with mouse and keyboard, with a target typed into the open panel; reload in compact without the headings showing first; another node, a second tab, Advanced on and off; the header's buttons at 375, 1100 and 2560 pixels, in both themes
- [x] 4.2 Run `mix precommit` and fix what it reports
