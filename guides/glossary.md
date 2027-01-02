# Glossary

What the words of this project mean, in one place. Code, specs, guides, commit
messages and the interface use them as defined here. When a word is missing,
unclear or used for two things, change this page first and then the code.

Each entry names the module that owns the concept, where there is one; its
documentation has the details. At the end are the
[words with more than one meaning](#words-with-more-than-one-meaning) and the
[words to use](#one-thing-one-word) where several are around.

## SECoP

These come from the [SECoP specification](https://sampleenvironment.github.io/secop-site/).

* **SEC node**, or node: a server that speaks SECoP, reached at a host and port.
  A running one is known by its `node_id`, `{host, port}`
  (`SecantService.Topics`).
* **Address**: the same as text, `"host:port"`.
* **Equipment id**: the name a node gives itself. Several addresses can share
  one: a *node group* (`SecantService.NodeGroups`).
* **Description**: the JSON in which a node lists its modules. A changed
  description starts a new session.
* **Module**: one device or function of a node, with parameters and commands.
* **Accessible**: a parameter or a command.
* **Parameter**: a named value of a module. *Readonly* ones cannot be changed.
* **Command**: an action of a module, with an optional argument and result.
* **Interface class**: what kind of module it is: `Readable`, `Writable`,
  `Drivable`, `Communicator`, `AcquisitionController`, `AcquisitionChannel`. The
  service picks the card and the plot by the highest one it knows.
* **Datainfo**: the type of a value: `double`, `enum`, `struct`, `array` and so
  on, with unit and limits.
* **Qualifiers**: what comes with a value: `t`, its time, and `e`, its
  uncertainty.
* **Status**: the parameter `status` of a module, a code and a text. The hundreds
  of the code are its *range*: disabled, idle, warning, busy, error.
* **Target**: the value a module was told to go to.
* **Poll interval**: how often a node reads a value from the hardware, in seconds.
* **Visibility**: for whom a module or accessible is meant. See *Advanced*.
* **Module group**: a heading that modules share (the property `group`).
* **Proxy module**: a module that mirrors one on another node and names it in
  `_origin`.

## Recording

* **Session**: what was recorded from one node under one description, known by
  its uuid. It goes on across disconnects and restarts of the service, and ends
  when the description changes or the node is closed. In the code it is
  `SecantService.SecNodes.SecNode`, table `sec_nodes`, and every `sec_node_id` is
  the uuid of a session, not a node.
* **Recording**: the word for a session in the interface. In the list by system
  it can also be a *run*.
* **Session state**: *active* (being recorded, or waiting for its node),
  *processed* (ended, its size not counted yet), *archived*, *trashed*. What is
  deleted from the trash is *purged*. *Favourites* are never trashed by
  themselves.
* **Reading**: one value of a parameter with its time and qualifiers, as it is
  stored (`SecantService.SecNodes.Reading`).
* **Recording span**: a stretch of time in which a session's node was connected,
  active and sending (`SecantService.SecNodes.RecordingSpan`).
* **Gap**: time after the first recording span that no span covers. Plots break
  their lines there (`SecantService.PlotDB.Gaps`).
* **Node services**: the processes the service runs for one node: live values,
  plot cache, writer, recording tracker, acquisition recorder
  (`SecantService.NodeServices`).
* **Recording group**: the processes that connect to the nodes and record. They
  can start again without the web server (`SecantService.Recording`).
* **Recording period**: the time since the recording group started last. Only spans
  opened in it are carried on (`SecantService.RecordingTracker.new_period/0`).
* **Aggregates**: summaries of the readings per minute and per hour, kept by
  TimescaleDB. Of numbers the lowest, highest and mean value, of states which
  occurred (`SecantService.PlotDB.Aggregates`).

## Acquisitions

* **Acquisition**: one measurement of an AcquisitionController, from BUSY until
  its status is neither BUSY nor Prepared.
* **Acquisition cycle**, or cycle: the stored record of one acquisition
  (`SecantService.SecNodes.AcquisitionCycle`). It is *open* while the acquisition
  runs, *pending* until its data is fetched, then *done*.
* **Channel**: an AcquisitionChannel, the module that holds the data of an
  acquisition. Its *channel role* is its key in the controller's
  `acquisition_channels`, such as `t`.
* **Sample**: one point in the data of an acquisition. It is not a reading.
* **Chunk**: a piece of a channel's data, fetched while the acquisition runs. The
  *finaliser* joins the chunks into the channel's data.
* **Activity**: when a controller was acquiring, held or idle, drawn as a strip
  above a channel's plot (`SecantService.PlotDB.Activity`). Acquisitions too close
  together to draw apart are *merged*.

## Systems

* **System**: a part of a setup that a node describes in its `systems` property
  (RFC-104): an entry with a *local name*, a schema, and a module or another
  system for each role (`SecantService.Systems`).
* **Schema**: the kind of a system, such as `PowerSupply`, with a version. Both
  together are its *reference*, `PowerSupply:0`. In the API of the definitions the
  schema's name is called `system`.
* **Role**: a named part of a schema. A module or a *subsystem* fills it.
* **Role path**: the roles from a system down to a module, `X.current`.
* **Member path**: the way to a part of a structured value, `composition.2`
  (`SecantService.ValuePath`).
* **Binding**: the place of one module in one system: local name, schema, role and
  the systems around it (`SecantService.Systems.Binding`).
* **System definition**, or definition: the Elixir module that says how secant
  shows the systems of a schema: cards, plots and a view. Some are built in, others are loaded
  from a directory (`SecantServiceWeb.SystemDefinition`).
* **Distributed system**: a system with parts on several nodes (draft RFC-110).
  The entry they have in common is its *root*
  (`SecantService.Systems.Distributed`).
* **Contributor**: a node that provides a part of a distributed system now. A
  *member* is one that ever did, until it is forgotten
  (`SecantService.DistributedSystems.Member`).
* **Contribution**: a session that provided a part of a distributed system, with the
  time since when (`SecantService.DistributedSystems.Contribution`). Its recording
  spans are the system's *contributed spans*.
* **Assembly**: what the parts of a distributed system give when merged, shaped
  like the description of one node, the *virtual node*.
* **Conflict**: two contributors provide the same role, or disagree. The system is
  *locked*: only `stop` can be sent.

## System views

* **System view**, or view: the page that shows and operates a whole system
  (`SecantServiceWeb.SystemView`). It is *live*, or *historical*: then it shows a
  session at a time in the past.
* **Page** of a view: one of the tabs of a view that has several.
* **Widget**: a component that the body of a view is made of, `sv_value` or
  `sv_plot` (`SecantServiceWeb.SystemView.Widgets`).
* **Panel**: a box with an outline that holds what belongs together (`sv_panel`,
  and the class `sc-panel` on every other page).
* **Part state**: whether the module of a role is *present*, *offline*, *missing*
  (expected, but not there) or *absent* (optional, and not there).
* **Run**: a stretch in which the nodes of a distributed system were recorded
  without a pause of an hour. Runs are worked out, not stored
  (`SecantServiceWeb.SystemView.Runs`). A *lane* is the track of one node in it.

## Plots

* **Trace**: one line of a custom plot, as the author of a definition writes it
  (`SecantService.PlotDB.Trace`). A *series* is what ECharts draws.
* **Setpoint**: a line drawn in steps because its value holds until the next one,
  such as a target.
* **Field**: one number or state inside a parameter, thinned by itself
  (`SecantService.PlotDB.History.Field`). The parts of a struct are its *members*; a
  plotted member has one field, or several when it is a struct itself.
* **Thinning**: leaving out readings that a plot is too small to show, but keeping
  the lowest and highest numbers and every state that occurs.
* **Envelope**: the lowest, mean and highest value per bucket of time. The *band*
  is the area it is drawn as.
* **Session interval**: the part of a session that the page looks at, picked in the
  *session bar* (`SecantServiceWeb.SessionInterval`).
* **Timeline**: the track with the cursor of a historical view.
* **Sparkline**: the small line on a card. Its data is called the *trend*.

## Interface

* **Dashboard**: the page of the connected nodes, `/dashboard`.
* **Recordings list**: the page of the stored sessions, `/browse`.
* **Session page**: the page of one stored session, `/browse/node/…`.
* **Inspector**: the panel with everything about one module, at the side of the
  dashboard and on the session page.
* **Card**: a module, or a system, as a box on the dashboard.
* **Spine**: the dark navigation bar of every page. It holds the *pulse*, one line
  that says whether all equipment is well.
* **Rail**: a list at the left inside a page, of modules or of systems.
* **Advanced**: the switch that also shows what only developers and sample
  environment staff need. See [Design](design.md).
* **Freshness**: how old a value is. A readonly one is *stale* after ten poll
  intervals, or after 60 s if the node names none
  (`SecantServiceWeb.ValueFreshness`).
* **Offline**: the node is not connected. **Paused**: it is connected, but was
  told not to send, so nothing is recorded.

## Words with more than one meaning

Say which one is meant, or use the word in the last column.

| Word | Meanings | Say instead |
| --- | --- | --- |
| node | a SEC node; a session (`SecNode`, `sec_node_id`, `/browse/node/…`) | *session* for the second |
| recording | a session, in the interface also a run; the recording group | *session*, *run* |
| run | a run of a distributed system; in an x–y plot the readings for which the segment keeps its value (`PlotDB.XY.segment_start/2`) | *run of the segment* for the second |
| active, live | a session that has not ended, also while its node is offline; a node that sends; the live view | *active* for the session, *recording* for the node, *live* for the view |
| system | an entry on a node; the name of its schema (`Binding.system`, `def system`) | *schema* for the second, outside the API |
| role | a role of a system; a channel role | *channel role* for the second |
| path | a role path; a member path; a URL (`SystemNav.view_path/2`) | always with its first word |
| member | a member of a distributed system; of a node group; of a struct | always with what it is a member of |
| group | module group, node group, recording group | always with its first word |
| stale | an old value; the card of a node that is offline; a span whose heartbeat stopped | *stale* only for the value |
| state, status | *status* is the SECoP parameter; a connection, a session and a cycle have a *state* | |

## One thing, one word

| Use | Not |
| --- | --- |
| session (in the interface: recording) | stored node, run, dataset |
| session page | history view, data browser |
| recordings list | data browser |
| inspector | module panel, detail view |
| reading | datapoint, sample |
| acquisition; cycle for its record | run, scan |
| distributed system | system spread over several nodes |
| offline | disconnected, away |
| paused | deactivated, inactive |
| Advanced | developer mode, expert mode |
| favourite | starred |
| address | pubsub topic |
