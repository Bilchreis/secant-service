# Spec Delta

## MODIFIED Requirements

### Requirement: System and role definitions
A system definition SHALL name a system schema, the versions it handles and, per version, a role definition for each role it customises. It MAY also give, per version, a view of the whole system (see `system-views`). A role definition SHALL name the parameters a module must have, and MAY give a card (a body and the parameters it shows) and a module plot, each independently. With no definitions available, every module SHALL get the generic card and plot.

#### Scenario: No systems configured
- **WHEN** no system definitions are available and a node binds `magcur_x` as `PowerSupply:0` role `current`
- **THEN** `magcur_x` is shown with the generic card and the generic module plot

#### Scenario: Definition with a view and no roles
- **WHEN** a `GasManifold` system definition handles version 0 with a view requiring role `manifold`, and no role definitions, and a node's `gas1` (`GasManifold:0`) binds module `manifold1` as role `manifold`, with every parameter the view requires
- **THEN** `manifold1` keeps the generic card and plot on the dashboard, and `gas1` has its view
