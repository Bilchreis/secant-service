# system-view-layout Specification

## Purpose

The components with which a system definition lays out its panels, so that the service can fit a page to the window and fill it.

## Requirements

### Requirement: Panels in a grid
The service SHALL offer definitions components for a titled panel, for a grid of panels with a least column width, and for panels on top of each other in one column. A page made of them SHALL be laid out as `system-view-pages` says, without any style of its own in the definition.

#### Scenario: New definition
- **WHEN** a definition puts four panels with a plot each into the grid, and gives no class or style
- **THEN** on a window of 2560 × 1305 they are in two rows of two, equally high, and their plots fill the height

#### Scenario: Actions of a panel
- **WHEN** a panel is given a status and a stop button as its actions
- **THEN** they are beside its title

### Requirement: Content with a greatest height
The service SHALL offer definitions a component for content that can grow, which scrolls by itself above a greatest height. Its fields SHALL show their whole outline while focused. A definition MAY name it; it SHALL then be reachable by keyboard, and announced by that name.

#### Scenario: Long table without fields
- **WHEN** a table of 40 compounds is in it, named "Concentrations"
- **THEN** the page keeps its scale, and the table can be focused and scrolled with the arrow keys

#### Scenario: Short content
- **WHEN** its content is lower than the greatest height
- **THEN** it takes only the height of its content
