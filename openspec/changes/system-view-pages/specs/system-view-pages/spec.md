# Spec Delta

## Purpose

Splits a system view into pages, so that what does not fit next to the drawing is one click away instead of a long scroll below it, without losing sight of faults on the other pages.

## ADDED Requirements

### Requirement: Pages of a view
A view MAY give an ordered list of pages, each with a key, a title and a body, and MAY name for each the roles it is about. One page SHALL be on screen at a time, the first by default, in the live and in the historical view. Definitions whose pages have no key, a key used twice or no body SHALL be refused when they are loaded. A view that gives a body SHALL look and work as before.

#### Scenario: Opening a view with pages
- **WHEN** the live view of `abstraction_layer` opens, whose view gives the pages Overview, Gas routing and MFC groups
- **THEN** Overview is on screen, and the header has a tab for each of the three, with Overview marked as current

#### Scenario: View with a body
- **WHEN** a view that gives a body is opened
- **THEN** there are no tabs, and the page scrolls as a whole

#### Scenario: Key used twice
- **WHEN** two pages of a view in the definitions directory have the key `reactor`
- **THEN** the load is refused with a message that names the definition

### Requirement: Switching pages
A click on a tab SHALL show its page without loading the view again. What was typed or edited in a page and not yet sent, and its scroll position, SHALL be kept while another page is on screen, also while values update.

#### Scenario: Queue being edited
- **WHEN** the user changes a technique in the queue editor of a slot, looks at another page and comes back
- **THEN** the changed technique is still there, not sent

#### Scenario: Half-typed target
- **WHEN** the user types a setpoint without sending it, switches to another page while values update, and comes back
- **THEN** the typed setpoint is still in its field

### Requirement: The page in the address
The page on screen SHALL be kept in the address of the view, except for the first page, which is the address without one. Switching a page SHALL add an entry to the browser's history. The links between the live and the historical view of a system SHALL keep the page, as SHALL scrubbing, playback and a load of new definitions. An address with a page that the view does not have SHALL show the first page.

#### Scenario: Sharing a page
- **WHEN** the user opens the tab Reactor and copies the address
- **THEN** opening the address shows Reactor

#### Scenario: Back
- **WHEN** the user goes from Overview to Reactor and presses the browser's back button
- **THEN** Overview is on screen

#### Scenario: From live to history
- **WHEN** Reactor is on screen in the live view and the user follows History
- **THEN** the historical view shows Reactor, and scrubbing keeps it

#### Scenario: Unknown page
- **WHEN** the address names the page `nope`
- **THEN** the first page is on screen

### Requirement: Faults on the tabs
A tab SHALL carry a mark while a module of a role its page names, or of a role under it, has a status of error or warning, or a status that cannot be read, for the roles whose status the view reads. An error SHALL be told apart from a warning, not by colour alone, and the mark SHALL name the roles concerned. Roles whose node is not connected SHALL NOT count. In the historical view the marks SHALL be those of the time shown.

#### Scenario: Fault on another page
- **WHEN** Overview is on screen and the module in `heating.temperature`, which the page Reactor names, changes its status to error
- **THEN** the tab Reactor shows an error mark without a reload, whose tooltip names `heating.temperature`

#### Scenario: Fault over
- **WHEN** the status goes back to idle
- **THEN** the mark is gone

#### Scenario: Warning and error
- **WHEN** one module of a page has a warning and another an error
- **THEN** the tab shows the error mark

### Requirement: Pages of absent parts
A page that names roles SHALL have no tab while none of them is there and none is missing. Its tab SHALL appear without a reload once one is. If the page on screen goes that way, the first page SHALL be shown.

#### Scenario: Setup without a sample changer
- **WHEN** a setup has no sample changer, which the view declares as optional
- **THEN** there is no tab Sample changer

#### Scenario: Missing part
- **WHEN** a part that the view expects is missing
- **THEN** its page has a tab, and shows the part as missing

### Requirement: Pages scroll by themselves
In windows from 768 pixels, a page that is higher than the space below the header SHALL scroll in itself, and the header with the tabs SHALL stay in place. The space SHALL NOT be taken for less than 320 pixels. A fitted drawing alone on a page SHALL NOT need scrolling. In narrower windows the document SHALL scroll.

#### Scenario: Long table
- **WHEN** a page with a table of 40 rows is on screen in a window of 1536 × 730
- **THEN** the table is scrolled below the header, and the tabs stay visible

#### Scenario: Drawing on a page of its own
- **WHEN** the page Overview consists of a fitted drawing in a window of 2560 × 1305 or 1536 × 730
- **THEN** the whole drawing is visible, and nothing scrolls
