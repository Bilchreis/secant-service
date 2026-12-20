# structured-value-forms Specification

## Purpose

Defines the shared recursive SECoP datainfo form inputs and two-way JSON validation/synchronisation used across command argument modals and composite parameter change modals.

## Requirements

### Requirement: Typed form controls per SECoP datainfo
The shared form-field renderer SHALL render a typed control matching each SECoP datainfo type: `double` with decimal steps (`step="any"`) and `int`/`scaled` with integer steps (`step="1"`) plus unit/range hints, `string` as unquoted plain text, `bool` as an explicit `"choose..."`/`true`/`false` select, `enum` as a select with a `"choose..."` prompt, `struct` with required members ordered before marked optional members, `tuple` as indexed fields, and `array` as a JSON array input.

#### Scenario: Decimal input on a double field
- **WHEN** a `struct` or command argument contains a `double` field and the user enters `2.5`
- **THEN** the input allows fractional values without browser step validation errors and validates `2.5` as valid

#### Scenario: Plain text in a struct string member
- **WHEN** a `struct` contains a `string` member `label` and the user types `sample_A` (without JSON quotes)
- **THEN** the field validates without error and encodes `"label": "sample_A"` in the assembled JSON

#### Scenario: Optional struct member indicator and omission
- **WHEN** a `struct` declares `"optional": ["note"]`
- **THEN** `note` is marked as optional in the form, leaving it blank produces no field error, and clearing a previously filled `note` removes `"note"` from the assembled JSON

### Requirement: Blank-start composite assembly and validation
Composite form validation SHALL assemble a valid JSON value from individual field edits even when the starting JSON value is empty or `null` (such as a fresh command argument or a parameter whose current value is `null`). Submitting a composite modal SHALL validate every member field and the overall datainfo (including required struct members, tuple arity, numeric bounds, string length/ASCII rules, and array constraints) before sending to the node.

#### Scenario: Filling fields from an empty command argument
- **WHEN** a `struct` modal starts with an empty JSON value and the user enters `target = 10` and `rate = 1.5`
- **THEN** the JSON preview updates to `{"target": 10, "rate": 1.5}` and validates cleanly

#### Scenario: Filling tuple elements from an empty base
- **WHEN** a `tuple` modal for `[int, string]` starts blank and the user enters `1` in item 1 and `hi` in item 2
- **THEN** the JSON preview updates to `[1, "hi"]` and validates cleanly

#### Scenario: Clearing a required struct member shows an error
- **WHEN** the user clears a required member of a `struct`
- **THEN** submitting is rejected and validation reports the missing required field

### Requirement: Two-way sync between form fields and JSON preview
Editing any individual form field SHALL update the JSON preview, and editing or pasting valid JSON into the JSON preview SHALL update the individual form fields to match, without creating atoms from user input or crashing on string-keyed maps or omitted optional members.

#### Scenario: Pasting JSON populates struct and tuple fields
- **WHEN** the user pastes `{"target": 250.5, "label": "cool"}` into the JSON preview of a `struct` modal
- **THEN** the `target` field updates to `250.5` and the `label` field updates to `cool` (unquoted)

#### Scenario: Invalid JSON in preview keeps field values intact
- **WHEN** the user types malformed JSON into the JSON preview
- **THEN** an error is shown on the preview field and existing field inputs are not cleared or crashed

#### Scenario: String-keyed values create no atoms
- **WHEN** a `struct` value containing an unseen member key is flattened or validated
- **THEN** no new atoms are created via `String.to_existing_atom/1` or `String.to_atom/1`
