# system-view-fit Specification

## Purpose

Shows a system view so that the whole setup is seen at once: drawings are fitted to the space the screen has, can be shown at their natural size where that is too small to read, and get as much of the screen as possible.

## Requirements

### Requirement: Drawings are fitted to the screen
A drawing that takes part in fitting SHALL by default be scaled so that all of it fits into the width of the view and into the height between the bars kept in view and the bottom of the window. It SHALL keep its aspect ratio, and SHALL be scaled up as well as down, up to a largest width where the drawing sets one.

#### Scenario: WQHD
- **WHEN** a view with a drawing of 1750 × 962 is open in a window of 2560 × 1305 with the rail open
- **THEN** the whole drawing is visible once the view is scrolled to it, larger than its natural size, without scrolling sideways

#### Scenario: Lower resolution
- **WHEN** the same view is open in a window of 1536 × 730
- **THEN** the whole drawing is visible, smaller than its natural size

#### Scenario: Window resized
- **WHEN** the window is made smaller while the view is open
- **THEN** the drawing shrinks with it without a reload

#### Scenario: Small drawing
- **WHEN** a drawing sets a largest width of 620 pixels and the window has room for more
- **THEN** it is 620 pixels wide

### Requirement: The drawing starts on the first screen
When the first part of a live view is a fitted drawing, the whole drawing SHALL be visible when the page opens, without scrolling, unless the lower limit of the height applies. What follows it in the same body SHALL be visible too, both shown smaller, within the limits of the fitting of pages (`system-view-pages`).

#### Scenario: Opening the view
- **WHEN** the live view of `abstraction_layer` opens in a window of 2560 × 1305 and 15 systems are running
- **THEN** the whole drawing is visible, and nothing scrolls

### Requirement: Fitting has a lower limit
The height a drawing is fitted to SHALL NOT be less than 320 pixels. Where the window leaves less, the page SHALL scroll. The width can still make a drawing lower than that.

#### Scenario: Tall bars in a low window
- **WHEN** the bars kept in view leave 200 pixels of the window's height
- **THEN** the drawing is fitted to a height of 320 pixels

#### Scenario: Fitted on a phone
- **WHEN** the user chooses the fitted size for a drawing of 1750 × 962 in a window 375 pixels wide
- **THEN** the drawing is as wide as the view, and about 190 pixels high

### Requirement: Natural size
The user SHALL be able to switch between the fitted size and the natural size, at which one unit of the drawing is one CSS pixel. At the natural size, a drawing wider than the view SHALL scroll sideways within its frame. Switching SHALL NOT lose anything typed into the view.

#### Scenario: Reading a value on a laptop
- **WHEN** a drawing of 1750 × 962 is fitted in a window of 1536 × 730 and the user chooses 100 %
- **THEN** the drawing is 1750 pixels wide and its frame scrolls sideways

#### Scenario: Entry in progress
- **WHEN** the user has typed a target into a field of the drawing and switches the size
- **THEN** the field still holds what was typed

### Requirement: The size on phones
In a window narrower than 768 pixels a drawing SHALL be shown at its natural size unless the user has chosen otherwise.

#### Scenario: Phone
- **WHEN** a view is opened for the first time in a window 375 pixels wide
- **THEN** its drawing has its natural size and scrolls sideways

### Requirement: Fullscreen
The user SHALL be able to show a system view in fullscreen, which hides the service's top bar as well as the browser's. Fullscreen SHALL last while the user moves to another system view, and messages SHALL still show. Leaving it in any way SHALL bring the top bar back. Where the browser does not allow fullscreen, there SHALL be no button for it.

#### Scenario: More room for the drawing
- **WHEN** the user chooses fullscreen on a 1536 × 864 laptop
- **THEN** the top bar is hidden and the drawing is fitted to the larger space

#### Scenario: Switching systems
- **WHEN** the user chooses another system in the rail while in fullscreen
- **THEN** its view opens in fullscreen

#### Scenario: Leaving with the keyboard
- **WHEN** the user presses Escape in fullscreen
- **THEN** the top bar is back and the drawing is fitted to the smaller space

#### Scenario: Leaving for another page
- **WHEN** the user follows a link from a view in fullscreen to the dashboard
- **THEN** the dashboard shows the top bar

### Requirement: The size is remembered
The browser SHALL remember whether the user chose the fitted or the natural size, for all system views. A view SHALL open at that size from its first paint.

#### Scenario: Next visit
- **WHEN** the user chose 100 % and opens another system view the next day
- **THEN** its drawing has its natural size, and is not seen fitted before that

#### Scenario: Choice cannot be stored
- **WHEN** the browser refuses to store the choice
- **THEN** the choice holds until the page is loaded again

### Requirement: Slim header
The header of the live view SHALL take one line in a window at least 1280 pixels wide, for a system of one node without missing parts or a conflict. A description that does not fit SHALL be cut off, with all of it as a tooltip and for screen readers.

#### Scenario: Long description
- **WHEN** the system's description is longer than the room in the header
- **THEN** the header stays one line, and the whole description is available as a tooltip and to screen readers

#### Scenario: System in conflict
- **WHEN** the nodes of a distributed system are in conflict
- **THEN** the header still says so in full, and the drawing is fitted to the space left

### Requirement: Fitting in the historical view
The historical view SHALL fit drawings, offer the natural size and offer fullscreen as the live view does, with its timeline among the bars kept in view.

#### Scenario: Timeline above the drawing
- **WHEN** the historical view of `abstraction_layer` is open and scrolled to the drawing
- **THEN** the whole drawing is visible below the timeline, unless the lower limit of the height applies

#### Scenario: Lanes opened
- **WHEN** the user opens the nodes' lanes of a distributed system's history
- **THEN** the drawing is fitted to the space left below them

### Requirement: Views without a fitted drawing
A view whose body has no drawing that takes part SHALL offer the switch of the size only while it is higher than its space, and SHALL then be fitted as a page is (`system-view-pages`).

#### Scenario: Table view
- **WHEN** the view of `gas_dosing`, which has tables and panels only, is open in a window of 1536 × 730
- **THEN** all of it is visible at a smaller scale, and the header has the Fit / 100 % switch

#### Scenario: Definitions made before
- **WHEN** a definitions directory whose drawings do not take part is loaded
- **THEN** its views are fitted as a whole
