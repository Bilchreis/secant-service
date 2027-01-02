# System views

A *system view* shows and operates a whole SECoP system on one page: all
the modules its roles bind, laid out however suits the system: a table of
mass flow controllers, a valve manifold drawn in SVG, a synoptic picture of
a setup. A system definition (see [System definitions](system-definitions.md))
gives the view; the service then opens it for every system of that schema
on any node.

Every view comes in two forms, rendered by the same body:

  * **live**, at `/systems/<host:port>/<local name>`: current values, and
    writes and commands sent to the node;
  * **historical**, at `/browse/node/<session uuid>/systems/<local name>`:
    any recorded session, including one still recording, read-only, at a
    moment chosen on a timeline.

Systems [spread over several nodes](#systems-spread-over-several-nodes) have
addresses of their own for both.

The *Systems* page (`/systems`) lists the systems of all connected nodes,
subsystems collapsed under the systems containing them, and links each one
that has a view. The node headers on the dashboard and on the session page
link to the views too.

*Recordings › Systems* (`/browse/systems`) lists every system that was
recorded, whether or not its nodes are there now: one row per equipment id and
local name, or per distributed system. A row opens to its recordings, the
latest first, each leading to the historical view. A system without a view is
greyed out, and its recordings lead to those of its node; those of a
distributed system always lead to its history.

## A first view

A view is the optional callback `c:SecantServiceWeb.SystemDefinition.view/1`
of a definition. For each schema version it returns a
`SecantServiceWeb.SystemView`: what the view reads and runs, and a body.

```elixir
defmodule HZB.Systems.PowerSupply do
  @behaviour SecantServiceWeb.SystemDefinition
  use Phoenix.Component

  import SecantServiceWeb.SystemView.Layout
  import SecantServiceWeb.SystemView.Widgets

  def system, do: "PowerSupply"
  def versions, do: [0]
  def roles(0), do: %{}

  def view(0) do
    %SecantServiceWeb.SystemView{
      required: %{"current" => ["value", "target", "status"]},
      optional: %{"voltage" => ["value"]},
      commands: %{"current" => ["stop"]},
      body: &body/1
    }
  end

  def body(assigns) do
    ~H"""
    <.sv_grid>
      <.sv_panel title="Current">
        <:actions>
          <.sv_status sys={@sys} role="current" />
          <.sv_command sys={@sys} role="current" command="stop" />
        </:actions>
        <span class="text-2xl"><.sv_value sys={@sys} role="current" param="value" /></span>
        <.sv_input sys={@sys} role="current" param="target" label="Set current" />
        <span>Voltage: <.sv_value sys={@sys} role="voltage" param="value" /></span>
      </.sv_panel>
      <.sv_panel title="Last readings">
        <.sv_plot sys={@sys} role="current" />
      </.sv_panel>
    </.sv_grid>
    """
  end
end
```

Put the file in the definitions directory (`SECANT_SYSTEMS_DIR`); within a
few seconds every `PowerSupply:0` system opens in this view, and open pages
pick up later edits by themselves. `test/fixtures/systems_sample` in the
repository holds complete examples.

The widgets show and set values. `SecantServiceWeb.SystemView.Layout` lays them
out, so that the page fits the window: see
[Fitting the window](#fitting-the-window) and the
[checklist](#designing-a-view) for a view that looks like the others.

### What the declarations mean

  * `required`: `%{role_path => [parameter]}`. A system matches the view
    only when each of these roles resolves to a module with all of the
    listed parameters.
  * `expected`: what belongs to a complete system, but the view works
    without: read when the role resolves and the module has the parameter;
    an absent role is marked as missing.
  * `optional`: as `expected`, for what a system may well not have: an
    absent role is drawn faintly.
  * `commands`: `%{role_path => [command]}`, the commands the body may run.
  * `body`: a function component. Its only assign is `sys`, a
    `SecantServiceWeb.SystemView.Context`.

A role named at several levels has the strictest of them. When to use which
is under [Setups that vary](#setups-that-vary).

The declarations bound the view: only the declared parameters re-render it,
the historical view reads only them, and the server accepts writes and
commands only for what is declared, whatever the browser sends.

### Role paths

A role path is a role of the system (`"current"`) or a path of roles into
its subsystems joined with `.`: `"X.current"` is role `current` of the
subsystem bound in role `X`. A path always ends at a module.

```elixir
# RockitGasDosing binds mfc_1 … mfc_10 to MassFlowController subsystems,
# each with its module in role "flow"
required: Map.new(1..10, &{"mfc_#{&1}.flow", ["value", "target", "status"]})
```

### Panels of subsystems

A device's panel can serve both its own system and every system that
contains it: give the panel an `at` attr (the subsystem role path, nil for
the system itself) and pass it on to each widget, which looks up
`role` under it. Build the panel's declarations with
`SecantServiceWeb.SystemView.at/2`, and combine the parts of a system with
`merge/1`; for a part a setup may lack, `expected/1` and `optional/1` weaken
its declarations to that level.

```elixir
def declarations(at) do
  SystemView.at(%{required: %{"flow" => ["value", "target", "status"]}}, at)
end

attr :sys, :map, required: true
attr :at, :string, default: nil

def panel(assigns) do
  ~H"""
  <.sv_value sys={@sys} at={@at} role="flow" param="value" digits={2} width={10} />
  <.sv_status sys={@sys} at={@at} role="flow" width={24} />
  """
end
```

Pass `at` on rather than computing the role path in the panel with
`assign/3`: see [Keeping views fast](#keeping-views-fast). Only the widgets
take `at`; functions that name a role, like `present?/2`, take the whole
role path, and a panel that shows a subsystem of its own passes that
subsystem's path on:

```elixir
<div :if={present?(@sys, SystemView.role_path(@at, "heating.temperature"))}>
  <TemperatureController.panel sys={@sys} at={SystemView.role_path(@at, "heating")} />
</div>
```

The `sv_field`s of an `sv_form` take the form's `at`, as they take its
`role` and `param`.

## Widgets

The widgets are in `SecantServiceWeb.SystemView.Widgets`. Every widget takes
`sys={@sys}` and a `role`; value widgets also a `param` the view declares,
and optionally a member `path`.

| Widget | Shows | Writes |
| --- | --- | --- |
| `sv_value` | a value with its unit, an error the node reported, or `—` before the first value | – |
| `sv_status` | a module's status colour and text | – |
| `sv_input` | a field and Set button, validated against the datainfo while typing | the parameter or member |
| `sv_toggle` | a switch for a bool or a two-member enum | the other state |
| `sv_choice` | a select of an enum's members | the chosen member |
| `sv_form` | a form around `sv_field`s with one Set button | the fields' members together, in one change |
| `sv_field` | a member's field in an `sv_form`: a select for an enum or bool, a text field otherwise | – (its form) |
| `sv_command` | a button, with a field when the command takes an argument | runs the command |
| `sv_plot` | the role's module plot, live or recorded | – |
| `sv_sparkline` | the trend of the role's `value` (and `target`) over 10 minutes, without axes; `param` picks another numeric parameter | – |
| `sv_xy_plot` | one quantity against another (current against potential), one line per `series`, from the latest change of a `segment`; see below | – |
| `sv_svg_text` | an SVG `<text>` showing what `sv_value` shows | – |
| `sv_svg_state` | an SVG group whose state follows a value | toggles a bool or two-member enum |
| `sv_part` | a piece of the layout or, with `svg`, of a drawing that belongs to a role or subsystem; see [Setups that vary](#setups-that-vary) | – |

Writing widgets are disabled in a historical view, while the node is
disconnected and for read-only parameters. They show the write's progress
and the node's reply. A widget whose parameter or path does not resolve
shows itself as missing, and one of an absent role as a part that is not
there; neither fails the view. Text from the node is always rendered as
text.

While a node is disconnected, the widgets of its roles keep the last values
and mark them, with hatching, an icon and a tooltip; a status loses its
colour. A value drawn without a widget, and a component's own controls,
should follow the same rules. Ask per role:

  * `offline?(@sys, role)`: what is shown for the role is only the last value
    of a disconnected node or, in the history of a system spread over several
    nodes, of one that was not recorded at the time shown;
  * `writable?(@sys, role)`: something can be written to the role now.
    `@sys.writable?` is not enough for that: it says that *some* node of the
    system is connected, and a system can be spread over several.

`sv_choice` takes `options` to offer only some of an enum's members, or to
name them otherwise: a list of member names, or of `{name, label}`. A
current value that is not offered still shows as chosen, by its name. With
`coloured`, it looks like a badge, in the colour the member has on dashboard
cards and in plots. With `confirm="Set the gas to %{option}?"` the browser asks
before it writes, for a choice that must not be made by accident.

`sv_command` runs its command at the first click. With
`confirm="Reset the controller?"` the browser asks before it runs, for a
command that must not be run by accident. Leave it off `stop`, which should
never wait for an answer. A control of the view's own can ask in the same way,
with `data-confirm="…"` on its button.

To show the same target twice on one page, give the second widget a
`key="…"`: widget ids are built from the role, parameter and path.

`sv_value` takes `digits` (a number always shows that many decimals) and
`width` (a least width in characters), so a live number does not shift the
layout as it changes; `sv_status` takes a fixed `width` and shows its whole
text as a tooltip. Put a view in an element with class
`sv-float-feedback` to have the widgets' feedback (an invalid entry, the
node's reply) float under its field instead of taking a line of its own.

### Member paths

`path` addresses a member of a structured value: `path="valves.v3"` is
member `v3` of struct member `valves`, `path="composition.2"` the third
element of an array. Members can be shown and written like whole
parameters.

### Members written together

Where a node checks members only together (fractions that must add up, a
total flow with them), write them with one form: `sv_field`s inside an
`sv_form` of the same parameter are sent in one change. A text field left
empty keeps the member's current value; each field is validated while
typing, the whole value before it is sent (it is read fresh from the node
unless the struct lets the members go alone).

```heex
<.sv_form sys={@sys} role="composition" param="target">
  <.sv_field :for={i <- 0..3} sys={@sys} role="composition" param="target" path={"composition.#{i}"} />
  <.sv_field sys={@sys} role="composition" param="target" path="total_flow" />
</.sv_form>
```

The fields can sit anywhere inside the form, e.g. in the rows of a table,
but not other writing widgets: they are forms of their own, which cannot
nest. A select left at the member's current value is not sent, and a field
whose member the node does not have shows as missing and is not sent
either; once the write is accepted, the fields show the node's values again.

**Writing a single member.** When every other member of each struct on the
path is listed in the datainfo's `optional`, only that member is sent
(`{"v3": true}`). Otherwise the service reads the parameter's current value
fresh from the node, replaces the member, checks the whole value against the
datainfo and sends it. A change another client makes between that read and
the node applying ours is overwritten, so schemas that want safe member
writes should mark members optional.

### x–y plots

`sv_xy_plot` plots a quantity `y` against a quantity `x`, live and
recorded. Instead of a `role` it takes quantities: a role (its `value`),
`{role, param}` or `{role, param, path}`. `x` and `y` must lead to numbers;
they can be two members of one struct value. The plot loads its own
readings, so the view need not declare the parameters, but it must declare
the roles (an empty list will do).

```elixir
%SecantServiceWeb.SystemView{
  required: %{"potential" => [], "current" => []},
  optional: %{"cycle" => [], "sequence" => []},
  body: &body/1
}
```

```heex
<.sv_xy_plot sys={@sys} x="potential" y="current" series="cycle" segment="sequence" />
<.sv_xy_plot sys={@sys} x={{"heater", "target"}} y="resistance" pair={{:asof, 5_000}} />
<.sv_xy_plot sys={@sys} x={{"loop", "value", "field"}} y={{"loop", "value", "moment"}} y_scale="log" />
```

- **`pair`** says which readings make a point. `:exact` (the default)
  pairs readings with the same timestamp: what a node measured together and
  stamped once, and two members of one value, which always share theirs.
  An ordinary node stamps each module at its own poll, so its modules
  rarely pair exactly; for them, and for a setpoint reported only when it
  changes, `{:asof, ms}` pairs each `y` reading with the latest `x` reading
  at most `ms` before it.
- **`series`** (a number, enum, bool or string) picks each point's line by
  its value at the point, e.g. a cycle number. The latest 12 lines have
  their own colours and legend entries; older ones are drawn muted.
- **`segment`**: the plot shows the points from the latest change of its
  value, e.g. a run number or a queue's current item, and starts afresh
  when it changes. An empty value (`""`, as a queue's current item while it
  is idle) is no change: the last run stays on the plot. The value must
  differ from one run to the next; a run number that starts again at 1
  with each queue does not. Without one,
  or before its first reading, the plot shows the last `window` seconds
  (3600 unless given, at least 60).
- **`x_scale`, `y_scale`**: `"linear"` or `"log"`; on a log axis, points
  at or below zero are left out.

At most 20 000 points are shown, thinned evenly over a long run. In the
historical view the plot shows what was recorded up to the chosen time,
and follows it. A plot whose `x` or `y` does not resolve to a number shows
"No plot".

### Drawings

`sv_svg_state` and `sv_svg_text` place values in an SVG drawing. A state
group carries its value's state in `data-state`: `on`/`off` for a bool, the
member name for an enum, the status colour for a status, `value` for any
other value, and `none`/`missing`/`error` without one. A bool or two-member enum also gets
`data-on`. Shapes with the class `sv-shape` are filled by the state, so a
body from the definitions directory, which Tailwind does not scan, needs no
classes of its own. Clicking a group toggles a writable bool or two-member
enum.

```elixir
<svg viewBox="0 0 240 60" class="w-full max-w-xl">
  <line x1="10" y1="30" x2="230" y2="30" stroke="currentColor" stroke-width="4" />
  <.sv_svg_state
    :for={{valve, x} <- [{"V1", 60}, {"V2", 120}, {"V3", 180}]}
    sys={@sys} role="valves" param="target" path={valve}
  >
    <rect x={x - 10} y="20" width="20" height="20" rx="4" class="sv-shape" />
    <text x={x} y="56" text-anchor="middle" font-size="9" fill="currentColor">{valve}</text>
  </.sv_svg_state>
</svg>
```

Here the valves are the members of the struct parameter `target`; each
click writes one member.

A large drawing can be fitted to the screen. Put it in a frame with the class
`sv-fit`, directly inside it, and give the frame the width of the view box:

```elixir
<div class="sv-fit" style="--sv-drawing-w: 1750px">
  <svg viewBox="0 0 1750 920" style="width: 100%">
    …
  </svg>
</div>
```

The page then makes the whole drawing visible below its header without
scrolling, and shows a switch between **Fit** and **100 %**, which is one
unit of the view box per pixel. On a phone the drawing starts at 100 % and
scrolls in its frame. An own `max-width` keeps a small drawing small when
fitted. If the view box depends on the setup, so must the width.

- Draw for a full screen of 2560 × 1440. With a ratio of about 1.9:1 the
  drawing fills the window there; smaller screens shrink it and larger ones
  scale it up to fit.
- Text of 12 units is about 8 px high on a laptop. Do not go below that.
- The height allows for 26 px of padding and border around the drawing
  (12 px and 1 px on each side). A frame with more makes the page a little smaller.
- What follows the drawing in the body makes both smaller. Put it on another
  page.

## A small drawing for lists

With the optional callback `c:SecantServiceWeb.SystemDefinition.thumbnail/1` a
definition gives a small drawing of its system. It leads the name on the
Systems page and in the list beside a view, and is what is left when that is
collapsed. Without it a few letters of the name take its place.

```elixir
def thumbnail(0), do: &thumbnail_svg/1

defp thumbnail_svg(assigns) do
  ~H"""
  <rect x="13" y="7" width="22" height="22" rx="3" class="sv-thumb-soft" />
  <circle cx="24" cy="18" r="4" class="sv-thumb-fill" />
  <path d="M4 18H13M35 18H44" />
  """
end
```

It gives the shapes only, on a view box of `0 0 48 36`, and has no assigns.
Shapes are outlines in the colour of the text; `sv-thumb-fill` fills one in the
accent colour, `sv-thumb-soft` tints it. It is shown about 48 pixels wide, so a
few large shapes say more than detail. Where several systems in the list have
the same drawing, the number at the end of their names is added.

## Fitting the window

A view, or a page of it (see [Pages](#pages)), does not scroll: what is higher
than the window is laid out wider and shown smaller until it fits, down to
50 %. Below that it scrolls. **100 %** in the header shows it at its natural
size. On a phone the document scrolls.

A page that has room to spare fills it: its panels are in as few columns as
fit, and the height that is left goes to the plots, by the same factor for all.
The panels of a row are equally high; one with less in it is empty at the bottom.
A definition uses the components of `SecantServiceWeb.SystemView.Layout` for
that:

```elixir
<.sv_grid min="26rem">
  <.sv_panel title="Heating">
    <:actions><.sv_status sys={@sys} role="heating.temperature" /></:actions>
    <.sv_plot sys={@sys} role="heating.temperature" height={200} />
  </.sv_panel>
  <.sv_stack>
    <.sv_panel title="Inlet">…</.sv_panel>
    <.sv_panel title="Concentrations">
      <.sv_scroll height="16rem" label="Concentrations">
        <table class="table">…</table>
      </.sv_scroll>
    </.sv_panel>
  </.sv_stack>
</.sv_grid>
```

- `sv_grid` places its children in columns of at least `min`. Put all panels of
  a page directly in one grid, so that they share its rows.
- `sv_panel` is a titled panel, with `actions` beside the title.
- `sv_stack` has several panels on top of each other in one column.
- `sv_scroll` is for what can grow, such as a queue, a table or a form that the
  node describes: above `height` it scrolls by itself, where it would make the
  whole page smaller. Give it a `label` if there is no field or button in it, so
  that it can be scrolled with the keyboard, and `divided` for a form, with the
  buttons after it.
- `height` of a plot is what it asks for: it gets between 85 % and three times
  that. A plot in a drawing keeps it.

A definition with a panel of its own can use the classes the components have:
`sv-grid` with the style `--sv-grid-min`, `sv-panel` with what follows its
heading in `sv-panel-body`, and `sv-stack`.

### Designing a view

So that a view works like the others, on a laptop too:

1. Put what one looks at first on the overview, a drawing where there is one.
   Give the parts of the setup [pages](#pages) of their own, and also what still
   needs less than about 70 % to fit.
2. Put what can grow into `sv_scroll`, and buttons that must stay in sight
   outside of it.
3. Give plots that are to be compared the same `height`, and rows above them that
   stay on one line. They are then drawn equally high, side by side.
4. Use `coloured` on an `sv_choice` where colour helps to recognise a value, for
   example a gas.
5. Reuse the [panel of a part](#panels-of-subsystems) in every system that
   contains it, so that it looks the same everywhere.
6. Do not use breakpoints (`lg:grid-cols-3`): they see the window, not the width
   a page is laid out at.

## Pages

What does not fit next to a drawing is better on a page of its own than far
below it. Give `pages` instead of `body`, and the header has a tab for each:

```elixir
def view(0) do
  %SecantServiceWeb.SystemView{
    required: %{"gas.flow" => ["value", "target", "status"]},
    optional: %{"heating.temperature" => ["value", "target", "status"]},
    pages: [
      %{key: "overview", title: "Overview", body: &overview/1},
      %{key: "gas", title: "Gas flow", roles: ["gas"], body: &gas/1},
      %{key: "reactor", title: "Reactor", roles: ["heating"], body: &reactor/1}
    ]
  }
end
```

Each `body` is a function component with `sys`, as the body of a view. What
is read and run is declared for the view as a whole.

`key` is the page in the address (`?page=gas`): lower case letters, digits,
`-` and `_`. Changing it breaks links that people have kept.

`roles` says what a page is about, with roles or role paths of subsystems:

- The tab is marked while the `status` of a module there is a warning or an
  error. Name each role whose status the view reads on one page, or a fault
  of it marks nothing. Usually the overview names none, as every mark would
  be on it twice.
- A page is left out while the setup has none of its parts. If one of them is
  missing (see [Setups that vary](#setups-that-vary)), the page stays and says
  so. The first page is always there.

All pages are rendered, also those not on screen: a component keeps its state
and a field its text while another page is shown. Links between the live and
the historical view keep the page.

## Setups that vary

A setup rarely has everything its schema allows. The level a view declares a
role at says what its absence means:

| Level | Declare so | When the role is absent |
| --- | --- | --- |
| `required` | what the view cannot do without: its body, or a component in it, relies on it | the view does not open, and its page names the role |
| `expected` | what belongs to a complete setup | the view opens; the part is marked as missing, and the header counts it |
| `optional` | what a setup may well not have | the view opens; the part is only hinted at, faintly |

A role is absent when the node's `systems` property leaves it out, or names
a module the node does not have. A role that a node provided since the
service started, and that went with that node, is marked as missing at
either level, and the tooltip names the node. The parts show up without a
reload once they are there.

Every widget of an absent role shows this by itself and keeps its place. For
the symbols, pipes and labels around it, wrap the whole piece in an
`sv_part`, with `svg` inside a drawing: everything in it is then faint, or
outlined and marked once. Its `role` is a role or the role path of a
subsystem, which is there when any role the view declares under it is.

```elixir
defmodule HZB.Systems.BatterySlot do
  @behaviour SecantServiceWeb.SystemDefinition
  use Phoenix.Component

  import SecantServiceWeb.SystemView.Widgets

  def system, do: "BatterySlot"
  def versions, do: [0]
  def roles(0), do: %{}

  def view(0) do
    %SecantServiceWeb.SystemView{
      required: %{"potentiostat" => ["value", "status"]},
      expected: %{"temperature.sensor" => ["value"], "temperature.heater" => ["value", "target"]},
      optional: %{"pressure" => ["value"]},
      commands: %{"potentiostat" => ["stop"]},
      body: &body/1
    }
  end

  def body(assigns) do
    ~H"""
    <div id="slot-body" class="grid gap-4">
      <div class="sv-fit" style="--sv-drawing-w: 260px">
        <svg viewBox="0 0 260 90" class="w-full max-w-xl">
          <rect x="100" y="20" width="60" height="50" rx="4" fill="none" stroke="currentColor" />
          <.sv_svg_text sys={@sys} role="potentiostat" param="value" x="106" y="48" font-size="9" />
          <.sv_part sys={@sys} role="temperature" svg>
            <path d="M 60 45 h 40" fill="none" stroke="currentColor" />
            <circle cx="45" cy="45" r="15" fill="none" stroke="currentColor" />
            <.sv_svg_text sys={@sys} role="temperature.sensor" param="value" x="20" y="80" font-size="9" />
          </.sv_part>
          <.sv_part sys={@sys} role="pressure" svg>
            <path d="M 160 45 h 40" fill="none" stroke="currentColor" />
            <circle cx="215" cy="45" r="15" fill="none" stroke="currentColor" />
            <.sv_svg_text sys={@sys} role="pressure" param="value" x="200" y="80" font-size="9" />
          </.sv_part>
        </svg>
      </div>
      <.sv_input sys={@sys} role="temperature.heater" param="target" />
      <.stop_button sys={@sys} role="potentiostat" />
    </div>
    """
  end

  attr :sys, :map, required: true
  attr :role, :string, required: true

  # a control of the view's own, under the rules of the widgets
  defp stop_button(assigns) do
    ~H"""
    <button
      id="slot-stop"
      type="button"
      class="btn btn-sm btn-error"
      phx-click="sv_command"
      phx-value-role={@role}
      phx-value-session={session(@sys, @role)}
      phx-value-command="stop"
      disabled={not writable?(@sys, @role)}
      title={offline?(@sys, @role) && "Last value only"}
    >
      Stop
    </button>
    """
  end
end
```

`session(@sys, role)` says which node the control is meant for: if another
one has taken its place by the time of the click, nothing is sent. In a system
spread over several nodes a control without it is refused, except for `stop`.
The widgets do this by themselves.

A body that needs to know can ask `part_state(@sys, role)`: `:present`,
`:offline` (there, but only with the last values), `:missing` or `:absent`.
Recorded sessions follow the same rules, except that nothing is `:offline` in
the history of a single node.

To leave an absent part out altogether, ask
`SecantServiceWeb.SystemView.Widgets.present?/2`. That suits a list of
devices of which each setup has some:

```elixir
@parts [
  {"mass_spectrometer.spectrum", "Mass spectrometer"},
  {"gas_chromatograph.concentration", "Micro GC"},
  {"ftir.concentration", "FTIR"}
]

def view(0) do
  roles = Enum.map(@parts, &elem(&1, 0))

  %SecantServiceWeb.SystemView{
    optional: Map.new(roles, &{&1, ["status", "mode"]}),
    commands: Map.new(roles, &{&1, ["go", "stop"]}),
    body: &body/1
  }
end

def body(assigns) do
  assigns = assign(assigns, :parts, @parts)

  ~H"""
  <p :if={not Enum.any?(@parts, fn {role, _} -> present?(@sys, role) end)}>
    No gas analysis device in this setup.
  </p>
  <section :for={{role, title} <- @parts} :if={present?(@sys, role)}>
    <h2>{title}</h2>
    <.sv_status sys={@sys} role={role} />
    <.sv_choice sys={@sys} role={role} param="mode" />
    <.sv_command sys={@sys} role={role} command="go" />
  </section>
  """
end
```

## Links to subsystems

`subsystem_path(@sys, role)` gives the address of the view of the subsystem
in a role path, for a card that opens the subsystem it shows. In a live view
that is the subsystem's live view, in a historical view the one of the same
recording, or of the same distributed system, at the time shown. It is nil for a role that leads to no subsystem
or to one without a view.

```elixir
defmodule HZB.Systems.BatteryHotel do
  @behaviour SecantServiceWeb.SystemDefinition
  use Phoenix.Component

  import SecantServiceWeb.SystemView.Widgets

  @slots ["slot1", "slot2"]

  def system, do: "BatteryHotel"
  def versions, do: [0]
  def roles(0), do: %{}

  def view(0) do
    %SecantServiceWeb.SystemView{
      optional: Map.new(@slots, &{"#{&1}.potentiostat", ["value"]}),
      body: &body/1
    }
  end

  def body(assigns) do
    assigns = assign(assigns, :slots, @slots)

    ~H"""
    <div id="hotel-body" class="grid gap-4">
      <.sv_part :for={slot <- @slots} sys={@sys} role={slot}>
        <.sv_value sys={@sys} at={slot} role="potentiostat" param="value" />
        <.link
          :if={subsystem_path(@sys, slot)}
          id={"open-" <> slot}
          navigate={subsystem_path(@sys, slot)}
          class="link"
        >
          Open {slot}
        </.link>
      </.sv_part>
    </div>
    """
  end
end
```

## Systems spread over several nodes

Following the draft SECoP RFC-110, a system can be declared in parts by
several SEC nodes. Each node declares what it hosts, with the chain of systems
up to a shared root: a system no other system of that node contains. Roots of
exactly the same name on several running nodes are one system, merged from the
root down by role name:

```json
{
  "slot1": {"system": "BatterySlot:0", "description": "slot 1",
            "modules": {"potentiostat": "potentiostat_channel1"}},
  "HZB_sotex_hotel1": {"system": "BatteryHotel:0", "description": "hotel 1",
                       "modules": {"slot1": "slot1"}}
}
```

Another node declares the same root with the other roles of `slot1`; what it
calls its own part of the slot does not matter. A view needs no change for
this: its role paths lead to modules wherever they are, and values, plots,
writes and commands go by the node of each module.

  * The assembled system is on the Systems page and in the tabs once, at
    `/distributed/<root>`, and its subsystems at
    `/distributed/<root>.<role>`. `@sys.node` stands for the whole
    there; `SecantServiceWeb.SystemView.Context.node/2` gives a role's node.
  * A node's part has no view of its own: its address leads to the assembled
    system. **For a view of one node alone, declare a second root** on that
    node, with a name no other node uses. It can bind the same subsystems and
    modules, which then open as systems of that node.
  * When a node disconnects, its widgets keep their last values, marked; the
    others go on. When its services stop, its roles are absent and marked as
    missing, and the system names the node as missing until it returns.
  * A system that two nodes have declared once is **remembered**, also when the
    service restarts: with one node left, or none, it is still a distributed
    system at the same address. Those without a running node are only listed
    with the recorded systems (`/browse/systems`).
  * A node that was retired is no longer missed once it is **forgotten**, with
    the × beside its name on the system's page, the Systems page or the list of
    recorded systems. “Forget system” there does the same for a whole system
    while at most one of its nodes is connected; if that one still declares it,
    it is a system of that node again. Recordings are kept, and what is
    connected again with its part is remembered again.
  * Whether all roles a schema requires are there is not checked here;
    secop-checker checks several descriptions together.
  * Its past is at `/distributed/<root>/history`, assembled as it was then;
    see [The history of a distributed system](#the-history-of-a-distributed-system).

**Root names must be unique in a deployment**, like equipment ids: two
unrelated nodes that both call a root `cryo` are taken for one system. If
their roles do not collide, they are shown as one.

### Conflicts

Nodes of a system are in conflict when two provide one role, also when one of
them is disconnected or missing, when they declare different schemas or
versions, or when a role leads to nothing. Then:

  * The system's page, and those of every node's part of it, show a warning
    with the reasons and the nodes. Every control is locked: nothing but `stop`
    is sent. The dashboards of the nodes are not locked.
  * A remembered system stays assembled from the nodes that belong to it, and
    the parts of the others stay with their nodes. A system that is not
    remembered yet, or whose own nodes contradict each other, is not assembled.

It ends by itself, with what was typed still there, once the nodes agree:
switch off the node that does not belong, or give its root another name. If it
replaces a node that is off, forget that one; the warning has a button for it.

A control of a view's own asks `Widgets.writable?/2`, and for a command
`Widgets.runnable?/3`, whether it can be used: `sys.writable?` does not know of
a conflict, though the page refuses what such a control sends.

## Views with state

A body is a function of `sys` and keeps nothing between renders. A view
that needs state of its own (which item of a queue is chosen, which one is
open for editing) renders a LiveView component: a module in the definitions
directory, like the definition itself.

```heex
<.live_component module={HZB.Systems.Queue.Mover} id={dom_id(@sys, ["queue", "mover"])} sys={@sys} />
```

`SecantServiceWeb.SystemView.Widgets.dom_id/3` gives an id that is unique
to the page and the view. The component keeps its state while the view's
values update, and starts anew whenever the page loads again, which
includes a load of the definitions.

```elixir
defmodule HZB.Systems.Queue.Mover do
  use Phoenix.LiveComponent

  alias SecantServiceWeb.SystemView
  alias SecantServiceWeb.SystemView.Widgets

  @role "queue"
  @command "_move"

  @impl true
  def mount(socket), do: {:ok, assign(socket, :clicks, 0)}

  # `sys` is new on every value update: what the template shows is assigned
  # piece by piece, so only a piece that changed is sent
  @impl true
  def update(%{id: id, sys: sys}, socket) do
    target = Widgets.command_target(@role, @command)

    {:ok,
     socket
     |> assign(:id, id)
     |> assign(:sys, sys)
     |> assign(:enabled, Widgets.writable?(sys, @role))
     |> assign(:run, sys.writes[target])
     |> assign(:invalid, get_in(sys.drafts, [target, :error]))}
  end

  @impl true
  def handle_event("move", _params, socket) do
    arg = Jason.encode!(%{ids: ["a"], position: socket.assigns.clicks})
    SystemView.run_command(socket.assigns.sys, @role, @command, arg)
    {:noreply, update(socket, :clicks, &(&1 + 1))}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id} class="flex items-center gap-2">
      <button
        id={@id <> "-move"}
        type="button"
        class="btn btn-sm"
        phx-click="move"
        phx-target={@myself}
        disabled={not @enabled}
      >
        Move
      </button>
      <span id={@id <> "-clicks"}>{@clicks}</span>
      <span :if={@invalid} id={@id <> "-invalid"} class="text-error">{@invalid}</span>
      <span id={@id <> "-run"}>{run_text(@run)}</span>
    </div>
    """
  end

  defp run_text({:pending, _ref}), do: "Running…"
  defp run_text({:ok, summary}), do: summary
  defp run_text({:error, message}), do: message
  defp run_text(nil), do: ""
end
```

  * **`update/2` gets a new `sys` on every value update.** Assign from it
    what the template shows, each piece under its own name: a piece that
    did not change is not sent again, so a value update costs nothing for
    this component. Reading `@sys` in the component's template would send
    that part on every update, as in a body (see
    [Keeping views fast](#keeping-views-fast)). Passing `@sys` on to a
    widget is fine.
  * **`SecantServiceWeb.SystemView.run_command/4`** runs a command the view
    declares, with an argument the component built (JSON text, or nil for
    a command without one), under the rules of an `sv_command` widget: the
    node must be connected, the argument must fit the command's datainfo,
    and a command runs once at a time. In a historical view it does
    nothing.
  * **The outcome** is in the next `sys`, under
    `Widgets.command_target(role, command)`: `sys.writes` has
    `{:pending, ref}` while the node has not answered, then
    `{:ok, summary}` or `{:error, message}`, and is empty before the first
    run; `sys.drafts` has an `error` message for an argument that was not
    valid, which was then not sent. An `sv_command` widget for the same
    role and command shows the same state, and the argument in its field.
  * **A component that raises** fails the page like a body that raises.

Writing a parameter is left to the widgets, which a component can render
like a body does.

A component that needs a script brings it as a runtime colocated hook,
which the browser registers without the service's bundler. It is plain
browser JavaScript and evaluates to the hook; where it can, a view should
still work without its script.

```heex
<ul id={@id <> "-items"} phx-hook=".Sortable">…</ul>
<script :type={Phoenix.LiveView.ColocatedHook} name=".Sortable" runtime>
  {
    mounted() {
      this.el.addEventListener("dragend", () => this.pushEventTo(this.el, "moved", {}))
    }
  }
</script>
```

## The historical view

The historical view shows a recorded session as it was at a chosen time:
each parameter's last reading at or before it. Its timeline spans the
session and marks the stretches that were not recorded.

  * **Scrubbing**: drag the cursor or click the track; arrow keys step by
    1/200 of the session, Page Up/Down by 1/20, Home/End jump to the ends.
  * **Playback** at 1×, 10×, 60× or 600×, skipping the gaps.
  * **The address** keeps the chosen time (`?at=<ISO 8601 time>`) once
    scrubbing or playback stops, so a moment can be shared as a link.
  * **Plots** mark the chosen time with a line and follow it: each shows a
    window centred on the cursor, 20 minutes wide until zoomed to another
    width, which it then keeps.

The header has the menu of subsystems that the live view has, made from what
the session declared. It leads to their views at the time on screen, in the
same interval. *Recorded systems* leads back to the list, with the row of the
system open, and *Recording* to that of the node.

The body renders the recorded values exactly as it renders live ones;
`@sys.mode` is `:historical` there, and `@sys.at` the time shown (Unix ms),
should a body want to show it.

### The history of a distributed system

A recorded session belongs to one node. The history of a system spread over
several nodes puts the sessions together: at `/distributed/<root>/history`,
and for a subsystem at `/distributed/<root>.<role>/history`, the view is
assembled from the descriptions and readings that its nodes had at the chosen
time. No node needs to be running for it. The list of recorded systems, the
system's live view, its entry on the Systems page and the recordings of its
nodes link there. The menu of subsystems follows the time, and keeps its
entries while the nodes' parts do not fit together.

  * **Runs**: the timeline spans a *run*, a time in which its nodes were
    recorded without a common pause of an hour. A node that restarts, or the
    service, does not end it. The header lists the runs and leads to the one
    before and after. The address needs only the time to find its run.
  * **Lanes** above the timeline show when each node was recorded. The button
    with the number of nodes shows and hides them; other runs, and an address
    with `nodes=open`, open with them. A line marks
    where another session of the node begins, as when its description changed,
    and each leads to that node's own recording.
    Pauses too short to be seen are left out until the interval is shorter.
  * **A node that was off** at the chosen time keeps its last values, marked as
    not recorded, unless another took its address or one of its roles since.
    One that was first recorded later in the run is absent until then.
  * **No view**: where the parts of that time do not fit together, or a
    required role was not there yet, the page says why. The timeline stays.
  * **Plots** show one session of a node, on the time axis of the whole run,
    and end where it does. With the cursor in the next session, they show that.
  * Playback skips only what no node recorded.

Only sessions that contributed to the system count, not those of a node that
was kept out of a conflict. When a system is first remembered, the sessions
stored before that declare it are added, also after it was forgotten. A session
in the trash is left out until it is restored, and one that was deleted for
good is missing from its run.

## Keeping views fast

  * **Don't declare long arrays** (spectra): the historical view reads every
    declared parameter whole at every chosen time. Show them with
    `sv_plot`, which loads its plot's own parameters.
  * **Read values through widgets.** A value update re-renders the body,
    and each widget sends only what changed for it: a few hundred bytes for
    a view of a hundred widgets. An expression in the body that reads
    `@sys` itself, rather than passing it to a widget, is sent again on
    every update; keep those few, like the `present?/2` and
    `subsystem_path/2` calls above.
  * **Don't `assign/3` in a component between the body and its widgets.**
    A key a function component assigns is marked changed on every render,
    and the widgets below then re-send everything: a panel of ten rows
    that computes its role path with `assign` sends kilobytes per update
    instead of tens of bytes. Pass `at` to the widgets instead; for other
    values a component computes, use
    `SecantServiceWeb.SystemView.Widgets.derive/3`, which marks a value
    changed only when it is.

## Checking a view

A view is checked when its directory loads: `view/1` is called for every
listed version and must return nil or a well-formed `SystemView`, and
`thumbnail/1`, if there is one, nil or a drawing that renders, or the load
fails and the previous definitions stay in effect. Check a directory
without a running service, e.g. in the CI of a repository of definitions:

    docker run --rm -v "$PWD/lib:/systems:ro" ghcr.io/bilchreis/secant-service:latest /app/bin/check_systems /systems

A body that raises while rendering breaks only the pages showing that
view, until the file is fixed.

## Everyday and advanced

What only developers or sample environment staff need in a view gets the class
`sc-adv`: it is shown with the Advanced switch of the navigation on, and
costs nothing without it. `sc-plain` is the reverse. Never put a control that
is needed to operate the system behind it. The [design guide](design.md) has
the other classes a view can use, e.g. `sc-label` for the heading of a group.
The cell with a stop button, in a table that may scroll sideways, gets `sv-keep`:
it stays in view at the right, except on phones, where it would cover the
table.
