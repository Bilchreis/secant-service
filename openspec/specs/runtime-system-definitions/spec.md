# runtime-system-definitions Specification

## Purpose

Lets a deployment keep SECoP system definitions as source files in a directory of its own, which the running service loads and reloads without a rebuild or restart, so that institute-specific definitions need not ship with the application.

## Requirements

### Requirement: A definitions directory
A deployment MAY name one directory of system definition source files. The service SHALL load every Elixir source file (`.ex`) below it, at any depth, and SHALL ignore all other files and every file or directory whose name starts with a dot. With no directory named, the service SHALL behave as it does without this capability.

#### Scenario: No directory named
- **WHEN** the service runs without a definitions directory
- **THEN** only the built-in system definitions are used, and nothing is watched or compiled

#### Scenario: Files in subdirectories
- **WHEN** the directory holds `power_supply.ex` and `power_supply/current.ex`
- **THEN** both are loaded

#### Scenario: Other files
- **WHEN** the directory also holds `notes.md`, `check.exs` and `.git/hooks/x.ex`
- **THEN** they are ignored

### Requirement: Definitions from the directory are used
After a successful load, every system definition defined in the directory SHALL be available for matching, together with the role definitions and any other modules its files define.

#### Scenario: A definition in the directory
- **WHEN** the directory defines a `PowerSupply` system definition handling version 0 with a card for role `current`, and a node binds `magcur_x` as `PowerSupply:0` role `current`
- **THEN** `magcur_x` is shown with that card

#### Scenario: Helper modules
- **WHEN** a role definition in the directory calls a helper module defined in another file of the directory
- **THEN** the helper is loaded with it and the card renders

### Requirement: Loading at start
The service SHALL load the directory when it starts, without delaying or preventing its start. A missing, empty or broken directory SHALL leave the service running with the built-in definitions.

#### Scenario: Broken directory at start
- **WHEN** the service starts and a file in the directory does not compile
- **THEN** the service starts, nodes connect and record, and no definition from the directory is in use

#### Scenario: Missing directory at start
- **WHEN** the named directory does not exist when the service starts
- **THEN** the service starts, and the directory is loaded once it appears

### Requirement: Reloading on change
While the service runs, a change to the directory (a file added, changed or removed) SHALL start a load without a restart, within 5 seconds of the last change or, if a load is running then, within 5 seconds after that load has ended. The change SHALL be in effect when its load has ended. Loads SHALL run one at a time. Node connections and recordings SHALL continue undisturbed.

#### Scenario: Card edited
- **WHEN** the body of a card in the directory is edited and saved
- **THEN** a load starts within 5 seconds, and when it has ended the service uses the new body

#### Scenario: Definition added
- **WHEN** a file defining a new system definition is added to the directory
- **THEN** after the load that follows, modules bound to that system match it

#### Scenario: Function added to a shared module
- **WHEN** a module of the directory gains a function, and another file is changed to import it, in one change
- **THEN** the load that follows succeeds and both changes are in effect

#### Scenario: Shared macro changed
- **WHEN** only the file defining a macro changes, and a card in another file uses that macro
- **THEN** after the load that follows the card uses the new macro

#### Scenario: Recording during a reload
- **WHEN** the directory is reloaded while a node is being recorded
- **THEN** the node stays connected and no reading is lost

#### Scenario: Several files copied in
- **WHEN** ten files are copied into the directory over three seconds without a pause longer than a second
- **THEN** they are loaded together, once the copying has stopped

#### Scenario: Change during a load
- **WHEN** a file is changed while a load is running
- **THEN** that load is not disturbed and the change is loaded by a load that follows it

### Requirement: Removed definitions go away
After a successful load, a system definition that an earlier load defined and the directory no longer defines SHALL no longer be used.

#### Scenario: File removed
- **WHEN** the file defining the `PowerSupply` system definition is deleted from the directory
- **THEN** after the load that follows, modules bound as `PowerSupply:0` get the generic card and plot again

#### Scenario: Directory emptied
- **WHEN** every file is removed from the directory, which still exists
- **THEN** the load succeeds and no definition from the directory is in use

### Requirement: The directory loads as a whole
Once a load has ended, either every file of the directory SHALL be in effect or, after a failure, the code of the last successful load SHALL be in effect exactly as it was (the built-in definitions alone if there was none). While a load is running, parts of it MAY already be in effect.

#### Scenario: Syntax error
- **WHEN** a card in use is edited so that its file no longer parses
- **THEN** the card keeps rendering as before the edit

#### Scenario: One file of several fails
- **WHEN** two files are changed, one compiles and the other does not
- **THEN** once the load has ended neither change is in effect

#### Scenario: Fixed afterwards
- **WHEN** the broken file is corrected
- **THEN** the next load succeeds and both changes take effect

#### Scenario: Directory disappears
- **WHEN** the directory no longer exists after a successful load
- **THEN** the load fails and the previously loaded definitions stay in use

### Requirement: Definitions are checked when loaded
A load SHALL fail when a system or role definition in the directory breaks its contract: a callback is missing, raises, or returns a value of the wrong shape. A system definition's view SHALL be checked the same way for every version it lists, when the definition gives views. A load SHALL also fail when it does not finish within a time limit.

#### Scenario: Role module missing
- **WHEN** a system definition names a role module that the directory does not define
- **THEN** the load fails and names the definition and the role

#### Scenario: Callback raises
- **WHEN** a system definition's `roles` raises for a version it lists
- **THEN** the load fails and the dashboard keeps working with the previous definitions

#### Scenario: Compilation never finishes
- **WHEN** a file loops forever while compiling
- **THEN** the load fails after the time limit, nothing of it keeps running, and later changes are still picked up

#### Scenario: Malformed view
- **WHEN** a system definition's view for version 0 names its required roles as a list of numbers, or gives no body
- **THEN** the load fails, names the definition and the version, and open system views keep the previous definitions

#### Scenario: Definition without views
- **WHEN** a definition written before views existed is loaded
- **THEN** it loads as before

### Requirement: The service's own modules are protected
A load SHALL fail when a file in the directory defines a module that the service or one of its dependencies provides. Once the load has ended, the service's module SHALL be in effect.

#### Scenario: Copied module not renamed
- **WHEN** a file in the directory defines a module with the name of the service's card helper components
- **THEN** the load fails, names the file and the module, and the service's own components are in use

### Requirement: The service uses directory code through system definitions only
The service SHALL use code loaded from the directory only through the system definitions it contains. It SHALL NOT serve pages, routes, browser scripts or stylesheets from the directory.

#### Scenario: A module no definition names
- **WHEN** the directory defines a component module that no system definition refers to
- **THEN** it is loaded and nothing in the UI changes

### Requirement: Open pages follow a successful load
After a successful load, an open dashboard, data-browser, system-view or Systems page that shows a node declaring at least one system SHALL show cards, plots, views, matches and links according to the new definitions without a manual reload. It SHALL keep the selected node and module, or the open system and, in a historical view, the chosen time. After a failed load, open pages SHALL keep showing the previous definitions.

#### Scenario: Card changed while the dashboard is open
- **WHEN** a dashboard shows `magcur_x` with a custom card, with `magcur_x` selected, and the card's body is changed in the directory
- **THEN** the page shows the new body, with the same node and `magcur_x` still selected

#### Scenario: Node without systems
- **WHEN** a dashboard shows a node that declares no systems and the directory is reloaded
- **THEN** the page is left as it is

#### Scenario: Failed load
- **WHEN** a load fails while a dashboard shows a custom card
- **THEN** the page keeps showing that card

#### Scenario: Historical view keeps its time
- **WHEN** the historical view of `mag5t_x` is open at 10:03 and the view's body is changed in the directory
- **THEN** the page shows the new body at 10:03

#### Scenario: View-only system
- **WHEN** a dashboard shows a node declaring `gas1` (`GasManifold:0`), for which no definition has role definitions, and a definition giving a `GasManifold:0` view is added
- **THEN** after the load, the node header links `gas1` to its live view

### Requirement: Load results are logged
Every load SHALL be logged once with its outcome. A failed load's entry SHALL give its errors, and a successful load's entry its warnings, each with file and line where known. An unchanged directory SHALL NOT be loaded or logged again.

#### Scenario: Compile error
- **WHEN** a load fails on an undefined variable in `power_supply/current.ex` line 12
- **THEN** the log has one error entry naming that file, that line and the compiler's message

#### Scenario: Call to a function that no longer exists
- **WHEN** a file calls a function of the service that does not exist, and compiles
- **THEN** the load succeeds and the log has a warning naming the file, line and function

#### Scenario: Broken directory left alone
- **WHEN** a load has failed and the directory is not changed
- **THEN** no further load is attempted and nothing more is logged

### Requirement: A directory can be checked without running the service
The release SHALL provide a command that loads a given directory the way the service does and exits successfully only if the load succeeds, printing the definitions found or the errors. It SHALL need no database and SHALL NOT connect to nodes.

#### Scenario: Valid directory
- **WHEN** the command is run on a directory that loads
- **THEN** it lists the definitions and exits with status 0

#### Scenario: Broken directory
- **WHEN** the command is run on a directory with a file that does not compile
- **THEN** it prints the error with file and line and exits with a non-zero status
