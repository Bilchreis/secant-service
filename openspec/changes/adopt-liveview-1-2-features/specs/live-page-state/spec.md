# Spec Delta

## Purpose

Keeps what a user has opened or triggered on a page as it is while the page updates with new values and states, so that live data never undoes what they just did.

## ADDED Requirements

### Requirement: Opened details stay open
A part of a page that the user opened or closed SHALL stay so while the page updates. This SHALL hold for the description JSON of a module and the argument datatype of a command.

#### Scenario: The page updates
- **WHEN** the user has opened "Description JSON" of a module on the dashboard and the node loses its connection
- **THEN** it is still open

#### Scenario: Typing an argument
- **WHEN** the user has opened "Argument datatype" in the dialog of a command and types an argument
- **THEN** it is still open

#### Scenario: Closed again
- **WHEN** the user closes "Description JSON" and the page updates
- **THEN** it stays closed

#### Scenario: Another module
- **WHEN** "Description JSON" of one module is open and the user selects another module
- **THEN** that of the other module is closed

### Requirement: Feedback of a copy button
A button that copies a text SHALL say for two seconds whether that worked, also while the page updates, and then show its hint again. Pressing it again within that time SHALL start the two seconds anew.

#### Scenario: The page updates after copying
- **WHEN** the user copies the UUID of a node and the page updates half a second later
- **THEN** the button still says that it was copied, and shows the UUID as its hint again two seconds after the click

#### Scenario: Copying is refused
- **WHEN** the browser does not allow the page to copy
- **THEN** the button says for two seconds that it failed

#### Scenario: Pressed twice
- **WHEN** the user presses the button again one second after the first time
- **THEN** the feedback stays until two seconds after the second press
