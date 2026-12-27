# Spec Delta

## MODIFIED Requirements

### Requirement: The drawing starts on the first screen
When the first part of a live view is a fitted drawing, the whole drawing SHALL be visible when the page opens, without scrolling, unless the lower limit of the height applies. What follows it in the same body SHALL be visible too, both shown smaller, within the limits of the fitting of pages (`system-view-pages`).

#### Scenario: Opening the view
- **WHEN** the live view of `abstraction_layer` opens in a window of 2560 × 1305 and 15 systems are running
- **THEN** the whole drawing is visible, and nothing scrolls

### Requirement: Views without a fitted drawing
A view whose body has no drawing that takes part SHALL offer the switch of the size only while it is higher than its space, and SHALL then be fitted as a page is (`system-view-pages`).

#### Scenario: Table view
- **WHEN** the view of `gas_dosing`, which has tables and panels only, is open in a window of 1536 × 730
- **THEN** all of it is visible at a smaller scale, and the header has the Fit / 100 % switch

#### Scenario: Definitions made before
- **WHEN** a definitions directory whose drawings do not take part is loaded
- **THEN** its views are fitted as a whole
