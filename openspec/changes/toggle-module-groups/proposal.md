# Proposal

## Why

The dashboard shows a heading over the cards of each module group again (#308). That makes a node with many modules easier to read, but every group starts a new row, so a node with many small groups gets long and has gaps. Which of the two is better depends on the node and on who is looking, so the user should be able to choose.

## What Changes

- The dashboard gets a switch for the module cards with two settings:
  - **Grouped**, the default: a heading over the cards of each group, as now.
  - **Compact**: no headings. All cards share one grid without gaps between groups, and each card names its group. This is how it looked before #308.
- The choice is **kept per browser**, like the Advanced switch, and holds for every node.
- The switch is only there when it would change something, that is when the node's cards form more than one group.
- The card of an acquisition controller names its group where the other cards do. Until now it never did.

Both settings show the cards in the same order: by group, then by name.

### Out of scope

- The list of modules at the side ("Find a module") and the data browser. They stay grouped.
- Another order of the cards, such as all modules by name regardless of group.
- Folding single groups, or a choice per node.
- Grouping of parameters and commands in the module panel, and of nodes in the equipment list.
- Storing the choice on the server or in the address.

## Capabilities

### New Capabilities

- `dashboard-module-groups`: how the dashboard arranges a node's module cards by their SECoP group, and the user's choice between grouped and compact. It also records the behaviour of the headings from #308, which has no spec yet.

### Modified Capabilities

None. `system-module-cards` covers what is on a card, not how cards are arranged.

## Impact

- `module_grid.ex`, `dashboard_components.ex` and the dashboard's template: the switch, and markup for both settings.
- `root.html.heex` and `app.css`: one more view choice and its CSS. No new JavaScript.
- `guides/design.md`: the new classes.
- No database, API or dependency changes. Nothing changes for recordings or node connections.
- Needs #308 (in `main` since 0.13.0).
