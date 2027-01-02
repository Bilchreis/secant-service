# system-view-pages Specification

## Purpose

Splits a system view into pages, so that what does not fit next to the drawing is one click away instead of a long scroll below it, without losing sight of faults on the other pages.

## Requirements

### Requirement: Pages of a view
A view MAY give an ordered list of pages, each with a key, a title and a body, and MAY name for each the roles it is about. One page SHALL be on screen at a time, the first by default, in the live and in the historical view. Where one page is left (Pages of absent parts), there SHALL be no tabs. A view that gives a body SHALL look and work as before.

#### Scenario: Opening a view with pages
- **WHEN** the live view of `abstraction_layer` opens, whose view gives the pages Overview, MFC groups and Reactor
- **THEN** Overview is on screen, and the header has a tab for each of the three, with Overview marked as current

#### Scenario: View with a body
- **WHEN** a view that gives a body is opened
- **THEN** there are no tabs, and the body fits the window as a page does (Pages fit the window)

### Requirement: Checks of pages at a load
Definitions with an empty list of pages, or with a page without a title or a body, with a key that is used twice or is not made of lower case letters, digits, `-` and `_`, SHALL be refused when they are loaded.

#### Scenario: Key used twice
- **WHEN** two pages of a view in the definitions directory have the key `reactor`
- **THEN** the load is refused with a message that names the definition

### Requirement: Switching pages
A click on a tab SHALL show its page without loading the view again. What was typed or edited in a page and not yet sent SHALL be kept while another page is on screen, also while values update, as SHALL the scroll position of a page shown at 100 %. A plot on a page opened later SHALL fill its place as on a page opened first.

#### Scenario: Queue being edited
- **WHEN** the user changes a technique in the queue editor of a slot, looks at another page and comes back
- **THEN** the changed technique is still there, not sent

#### Scenario: Half-typed target
- **WHEN** the user types a setpoint without sending it, switches to another page while values update, and comes back
- **THEN** the typed setpoint is still in its field

### Requirement: The page in the address
The page on screen SHALL be kept in the address of the view, except for the first page, which is the address without one. Switching a page SHALL add an entry to the browser's history. The links between the live and the historical view of a system SHALL keep the page, as SHALL scrubbing, playback and a load of new definitions. An address with a page that the view does not have, or not now, SHALL show the first page, and SHALL keep the page asked for.

#### Scenario: Sharing a page
- **WHEN** the user opens the tab Reactor and copies the address
- **THEN** opening the address shows Reactor

#### Scenario: Back
- **WHEN** the user goes from Overview to Reactor and presses the browser's back button
- **THEN** Overview is on screen

#### Scenario: From live to history
- **WHEN** Reactor is on screen in the live view and the user follows History
- **THEN** the historical view shows Reactor, and scrubbing keeps it

#### Scenario: Switching during playback
- **WHEN** a recording is played and the user opens another page
- **THEN** playback goes on from where it was

#### Scenario: Part that comes and goes with the time
- **WHEN** the historical view shows Reactor, and is scrubbed to a time without the reactor and back
- **THEN** the first page is shown in between, and Reactor afterwards

#### Scenario: Back to another system
- **WHEN** the browser's back button leads from the page of one system to that of another
- **THEN** the other system is shown, with its own controls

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
A page other than the first that names roles SHALL have no tab while none of them is there and none is missing. Its tab SHALL appear without a reload once one is. If the page on screen goes that way, the first page SHALL be shown. A page other than the first, none of whose roles is there while one is missing, SHALL say so.

#### Scenario: Setup without a sample changer
- **WHEN** a setup has no sample changer, which the view declares as optional
- **THEN** there is no tab Sample changer

#### Scenario: Missing part
- **WHEN** a part that the view expects is missing
- **THEN** its page has a tab, and says that the part is missing

### Requirement: Pages fit the window
In windows from 768 pixels, whatever a definition puts on a page, or in a body, SHALL be shown without scrolling: what is higher than the space below the header SHALL be laid out wider and shown smaller, by as little as it takes, in the live and in the historical view. The scale SHALL follow the window, the header and the content, and SHALL NOT change back and forth with values. In narrower windows pages SHALL be at 100 %, and the document SHALL scroll.

#### Scenario: Page higher than the window
- **WHEN** a page with four plots over four tables is on screen in a window of 1536 × 730
- **THEN** all of it is visible at a smaller scale, and nothing scrolls

#### Scenario: Page that fits
- **WHEN** the same page is on screen in a window of 2560 × 1305, where its panels are side by side
- **THEN** it is shown at 100 %

#### Scenario: Pointing at a plot
- **WHEN** the pointer is over a plot of a page that is shown smaller
- **THEN** the readout is that of the time under the pointer, beside it

#### Scenario: Drawing on a page of its own
- **WHEN** the page Overview consists of a fitted drawing in a window of 2560 × 1305 or 1536 × 730
- **THEN** the whole drawing is visible, and nothing scrolls

### Requirement: Pages fill the window
A page at its natural size SHALL have the panels in the service's grid in as few columns as fit the height, two at least where there is width for them. The height that is left SHALL go to its plots, up to three times the height they ask for. Plots MAY be up to 15 % lower than that where it saves a column.

#### Scenario: Room for two rows
- **WHEN** the view of `gas_analysis`, with four panels, is open in a window of 2560 × 1305
- **THEN** its panels are in two rows of two, and fill the height

#### Scenario: Fewer columns do not fit
- **WHEN** the page MFC groups, whose four groups and calibration need more height in two or three columns than there is, is open in the same window
- **THEN** the four groups are in one row, with the calibration below them

#### Scenario: Values change
- **WHEN** a value takes a line more and less in a panel
- **THEN** the number of columns stays

### Requirement: Even rows of panels
The panels of a row SHALL end at the same height. All plots of a page SHALL grow by the same factor, and a panel with less content than those beside it SHALL stay empty at the bottom. One panel left over in the last of two or more rows of two or three SHALL take the whole row.

#### Scenario: Mixtures of two and of five gases
- **WHEN** MFC groups with different numbers of gases are beside each other
- **THEN** their plots are equally high, and the panels with fewer gases have the space at the bottom

### Requirement: Content that scrolls by itself
A definition MAY give a list or a form that can grow a greatest height, within which it scrolls. The page SHALL then keep its scale and its columns however long the content gets, and SHALL keep how far it was scrolled while values update.

#### Scenario: Technique with many parameters
- **WHEN** a potentiostat offers a technique with 60 parameters, and the user chooses it
- **THEN** the parameters scroll within the queue's panel, the buttons of the form stay in sight, and the page keeps its scale

### Requirement: Least scale of a page
A page SHALL NOT be shown at less than 50 %: one that needs less SHALL scroll below the header, which stays in place. The space of a page SHALL NOT be taken as less than 346 pixels, the least a drawing takes with its frame.

#### Scenario: Very long page
- **WHEN** a page would have to be shown at 30 % to fit
- **THEN** it is shown at 50 % and scrolls

### Requirement: Natural size of a page
While a page is higher than its space, the header SHALL offer the choice between Fit and 100 %, which is that of the drawings. At 100 % the page SHALL scroll below the header.

#### Scenario: Reading a small page
- **WHEN** the user chooses 100 % on a page that is shown smaller
- **THEN** it is shown at its natural size and scrolls below the header, and the tabs stay visible
