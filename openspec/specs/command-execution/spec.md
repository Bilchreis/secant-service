# command-execution Specification

## Purpose

Makes SECoP commands quickly reachable in the live module inspector and lets users enter typed and structured command arguments through generated forms with safety-first blank defaults and session memory.

## Requirements

### Requirement: Quick command button row in the live module inspector
When the module detail inspector is shown in live mode for a module that has commands, it SHALL display a row of clickable command buttons directly between the Plot section and the Parameters section, ordered with `stop` first and `go` second when present. Each button SHALL show the command's description on hover when present and behave like other command buttons, while the full grouped Commands section SHALL remain below Parameters.

#### Scenario: Live module with standard and custom commands
- **WHEN** the live dashboard inspector is opened for a module that defines commands `calibrate`, `go`, `reset`, and `stop`
- **THEN** a quick command button row appears after the Plot section and before the Parameters section with `stop` and `go` first followed by `calibrate` and `reset`, and the full grouped Commands section still appears below Parameters

#### Scenario: Module with no commands
- **WHEN** the live dashboard inspector is opened for a module that has no commands
- **THEN** no quick command button row is rendered between the Plot and Parameters sections

#### Scenario: Data browser history mode
- **WHEN** a module with commands is viewed in the data browser (non-live history mode)
- **THEN** no quick command button row is rendered between the Plot and Parameters sections

#### Scenario: Standard commands stay on generic cards
- **WHEN** a generic module card is rendered on the live dashboard for a module with `stop`, `go`, and a non-standard command `calibrate`
- **THEN** the card footer renders buttons only for `stop` and `go` and counts `calibrate` in its command count, while custom system cards continue to render any command they explicitly include

### Requirement: Typed argument modal for commands
When a command declares a non-null `argument` datainfo, opening its argument modal SHALL render generated typed form controls matching that datainfo (`struct`, `tuple`, `double`, `int`, `scaled`, `bool`, `enum`, `string`, `array`) rather than only a raw JSON text box. The modal SHALL also include an editable JSON preview synced two-way with the form controls, and SHALL place the raw Argument datatype JSON inside a disclosure element that starts collapsed.

#### Scenario: Multi-argument struct command
- **WHEN** the user opens the argument modal for a command whose argument is a `struct` with members `target` (`double`), `mode` (`enum`), and optional `label` (`string`)
- **THEN** the modal displays labeled controls for `target`, `mode`, and `label`, an editable JSON preview, and a collapsed Argument datatype section

#### Scenario: Single-argument scalar command
- **WHEN** the user opens the argument modal for a command whose argument is an `enum` or `bool`
- **THEN** the modal displays a select dropdown with the declared choices instead of requiring raw JSON input

#### Scenario: Argument datatype disclosure
- **WHEN** the user opens a command argument modal
- **THEN** the raw Argument datatype JSON is collapsed by default and can be expanded on demand

### Requirement: Safety-first blank initial values for command arguments
A command argument modal SHALL start with all fields blank rather than pre-filling concrete defaults. Required fields SHALL block submission with validation errors until valid values are entered, while optional `struct` members SHALL be omitted from the sent JSON payload unless the user provides a value.

#### Scenario: Submitting with empty required fields is blocked
- **WHEN** the user opens a command modal for a `struct` argument with required `target` (`double`) and clicks Run without entering `target`
- **THEN** the command is not sent to the node and a validation error is shown

#### Scenario: Omitting optional struct fields succeeds
- **WHEN** the user fills all required members of a `struct` command argument, leaves an `optional` member blank, and clicks Run
- **THEN** the sent JSON payload contains only the filled members and omits the blank optional member

#### Scenario: Explicit boolean and enum selection
- **WHEN** a command argument or one of its required struct members has type `bool` or `enum`
- **THEN** the control starts unselected (`"choose..."`) and does not implicitly submit `false` or the first enum member

### Requirement: Session memory for entered command arguments
Within a live component's lifetime, values entered in a command argument modal SHALL be preserved when the command finishes or when the modal is closed and reopened, so the user can adjust and re-run the command without re-entering every field.

#### Scenario: Re-running after adjusting one field
- **WHEN** the user runs a `struct` command with `{"target": 300, "rate": 2}`, closes the modal, and reopens it in the same session
- **THEN** the `target` and `rate` fields still show `300` and `2`
