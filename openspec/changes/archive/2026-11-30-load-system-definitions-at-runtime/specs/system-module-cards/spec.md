# Spec Delta

## MODIFIED Requirements

### Requirement: Finding system definitions
The available system definitions SHALL be those the application defines in its system namespace together with those loaded from the definitions directory (see `runtime-system-definitions`), without registration, unless configuration lists them explicitly. Configuration MAY switch single definitions off, whichever source they come from.

#### Scenario: A definition found without registration
- **WHEN** a `PowerSupply` system definition is added to the system namespace and nothing is configured
- **THEN** modules bound as `PowerSupply:0` match it

#### Scenario: A definition switched off
- **WHEN** configuration switches the `PowerSupply` definition off
- **THEN** modules bound as `PowerSupply:0` get the generic card and plot

#### Scenario: A definition from the directory
- **WHEN** the definitions directory defines an `MfcGroup` system definition and nothing is configured
- **THEN** modules bound as `MfcGroup:0` match it

#### Scenario: An explicit list
- **WHEN** configuration lists the system definitions explicitly and the definitions directory defines one that is not listed
- **THEN** the unlisted definition is not used

### Requirement: Matching a role definition to a module
A module SHALL match a role definition when one of its bindings has an available system definition's system name and one of its versions, that version has a role definition for the binding's role, and the module has every parameter the role definition requires. Names and roles SHALL be compared exactly. With several matching bindings, the first in binding order SHALL be used; with several system definitions for one name, the first in their order: those from the definitions directory by module name, then the built-in ones by module name, or as configuration lists them.

#### Scenario: Matching role
- **WHEN** a `PowerSupply` system definition handles version 0 with a role definition for `current` requiring `control_active`, and `magcur_x` is bound as `PowerSupply:0` role `current` and has `control_active`
- **THEN** `magcur_x` matches that role definition

#### Scenario: Version the system does not handle
- **WHEN** the same system definition is configured and `magcur_x` is bound as `PowerSupply:1` role `current`
- **THEN** `magcur_x` is shown with the generic card and plot

#### Scenario: Role without a definition
- **WHEN** the same system definition has no role definition for `resistance`, and `magres_x` is bound as `PowerSupply:0` role `resistance`
- **THEN** `magres_x` is shown with the generic card and plot

#### Scenario: Required parameter missing
- **WHEN** `magcur_x` is bound as `PowerSupply:0` role `current` but has no parameter `control_active`
- **THEN** `magcur_x` is shown with the generic card and plot and the dashboard keeps working

#### Scenario: Module bound twice
- **WHEN** `magtemp` is bound in `cryo1` and in `mag5t`, and both systems have a matching role definition
- **THEN** `magtemp` uses the role definition of its `cryo1` binding

#### Scenario: Module inside a subsystem
- **WHEN** `magcur_x` is role `current` of `mag5t_x` (`PowerSupply:0`), which is role `X` of `mag5t` (`VectorMagnet:0`), and only a `PowerSupply` system definition is configured
- **THEN** `magcur_x` matches the `PowerSupply` role definition for `current`

#### Scenario: Directory definition replaces a built-in one
- **WHEN** the application ships a `PowerSupply` system definition with a card for role `current`, and the definitions directory defines another `PowerSupply` system definition with a card for the same version and role
- **THEN** a module bound as `PowerSupply:0` role `current` gets the directory's card

#### Scenario: Directory definition without the role
- **WHEN** the directory's `PowerSupply` definition has no role definition for `voltage` and the built-in one has
- **THEN** a module bound as `PowerSupply:0` role `voltage` gets the built-in card
