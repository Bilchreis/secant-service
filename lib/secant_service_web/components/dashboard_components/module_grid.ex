defmodule SecantServiceWeb.DashboardComponents.ModuleGrid do
  @moduledoc """
  Card grid of the live dashboard: one card per module, acquisition cards
  for acquisition modules, and a system role's custom card for a module
  matched to one (see `SecantServiceWeb.Systems`).
  """
  use Phoenix.Component

  alias SecantService.Acquisition
  alias SecantService.SecNodes.Module
  alias SecantService.Systems.Binding
  alias SecantService.Util
  alias SecantService.Visibility
  alias SecantServiceWeb.Components.AcquisitionGoal
  alias SecantServiceWeb.Components.CommandDisplay
  alias SecantServiceWeb.Components.ModuleIndicator
  alias SecantServiceWeb.Components.ParameterValueDisplay
  alias SecantServiceWeb.Components.Sparkline
  alias SecantServiceWeb.Systems
  alias SecantServiceWeb.ValueFormat

  import SecantServiceWeb.DashboardComponents
  import SecantServiceWeb.SECoPComponents, only: [proxy_badge: 1]
  import SecantServiceWeb.CoreComponents, only: [icon: 1]

  @card_commands ["stop", "go"]

  attr :node, :map, required: true
  attr :selected, :string, default: nil
  attr :status_map, :map, default: %{}, doc: "module name → status, for the card tint"

  attr :node_state, :atom,
    default: :initialized,
    doc: ":initialized, :paused or a disconnected state"

  attr :matches, :map,
    default: %{},
    doc: "module name → system match (`SecantServiceWeb.Systems.matches/2`)"

  def module_grid(assigns) do
    groups = group_cards(assigns.node.modules)

    folded =
      for {_label, _controllers, modules} <- groups,
          module <- modules,
          folded?(module, assigns.status_map[module.name], module.name == assigns.selected),
          into: MapSet.new(),
          do: module.name

    # with several groups, headings or the cards name them, whichever the user
    # chose (`group_switch/1`); a single one has no heading, its cards name it
    assigns = assign(assigns, groups: groups, folded: folded, headed: length(groups) > 1)

    ~H"""
    <div
      id="module-grid"
      class="grid min-w-0 grid-cols-[repeat(auto-fill,minmax(min(100%,228px),1fr))] gap-3"
    >
      <section
        :for={{label, controllers, modules} <- @groups}
        class="contents"
        aria-label={label || "Modules"}
      >
        <.group_heading
          :if={@headed}
          label={label}
          count={length(controllers) + length(modules)}
          folded={Enum.count(modules, &(&1.name in @folded))}
        />
        <div :if={controllers != []} class="col-span-full flex flex-col gap-3">
          <.acquisition_card
            :for={controller <- controllers}
            module={controller}
            node={@node}
            headed={@headed}
            selected={@selected}
            node_state={@node_state}
            status_map={@status_map}
          />
        </div>
        <%= for module <- modules do %>
          <.system_card
            :if={Systems.card(@matches[module.name])}
            match={@matches[module.name]}
            module={module}
            node={@node}
            headed={@headed}
            selected={module.name == @selected}
            node_state={@node_state}
            status={Map.get(@status_map, module.name)}
          />
          <.module_card
            :if={!Systems.card(@matches[module.name])}
            module={module}
            node={@node}
            headed={@headed}
            selected={module.name == @selected}
            node_state={@node_state}
            status={Map.get(@status_map, module.name)}
          />
        <% end %>
      </section>
      <div :if={MapSet.size(@folded) > 0} class="sc-plain col-span-full">
        <.folded_note id="grid-folded" count={MapSet.size(@folded)} what="module" />
      </div>
    </div>
    """
  end

  @doc """
  Chooses between a heading for each group of module cards and one compact grid.
  Kept per browser and applied in CSS alone, like the Advanced switch. Nothing
  for a node whose cards are all in one group.
  """
  attr :node, :map, required: true

  def group_switch(assigns) do
    ~H"""
    <div
      :if={match?([_, _ | _], group_cards(@node.modules))}
      id="module-groups"
      class="sc-seg sc-seg-sm shrink-0"
      role="group"
      aria-label="Arrangement of the module cards"
    >
      <button
        :for={
          {value, label, title} <- [
            {"on", "Grouped", "A heading for each group of modules"},
            {"off", "Compact", "All modules in one grid, each with the name of its group"}
          ]
        }
        id={"module-groups-" <> value}
        type="button"
        phx-hook="ViewChoice"
        data-choice="groups"
        data-value={value}
        title={title}
      >
        {label}
      </button>
    </div>
    """
  end

  attr :label, :string, required: true
  attr :count, :integer, required: true
  attr :folded, :integer, required: true, doc: "how many of them only Advanced shows"

  # over the cards of a group; gone with them when only Advanced shows them
  defp group_heading(assigns) do
    ~H"""
    <h2 class={[
      "sc-grouped col-span-full mt-2 truncate text-sm font-semibold text-muted [section:first-child>&]:mt-0",
      @count == @folded && "sc-adv"
    ]}>
      {@label}
      <span class="font-normal">
        · <span class="sc-plain">{@count - @folded}</span><span class="sc-adv">{@count}</span>
      </span>
    </h2>
    """
  end

  attr :group, :string, required: true
  attr :headed, :boolean, required: true, doc: "a heading names it too, unless Compact is chosen"

  defp group_name(assigns) do
    ~H"""
    <span
      :if={@group}
      data-group-name
      class={["block truncate text-xs font-semibold text-muted", @headed && "sc-ungrouped"]}
    >
      {Util.display_name(@group)}
    </span>
    """
  end

  @acquisition_commands ["prepare", "go", "hold", "stop"]

  attr :module, :map, required: true, doc: "the AcquisitionController module"
  attr :node, :map, required: true
  attr :selected, :string, default: nil
  attr :node_state, :atom, default: :initialized
  attr :status_map, :map, default: %{}
  attr :headed, :boolean, default: false, doc: "a heading names the group"

  # An AcquisitionController with its channels (its `acquisition_channels`
  # property) as tiles. The channel tiles reuse the component ids of a plain
  # module card, so the dashboard's value routing reaches them unchanged.
  defp acquisition_card(assigns) do
    module = assigns.module

    commands =
      @acquisition_commands
      |> Enum.map(fn name -> Enum.find(module.commands, &(&1.name == name)) end)
      |> Enum.reject(&is_nil/1)

    assigns =
      assigns
      |> assign(:node_id_str, node_id_str(assigns.node))
      |> assign(:channels, Acquisition.channels(module, assigns.node.modules))
      |> assign(:commands, commands)
      |> assign(:other_commands, length(module.commands) - length(commands))
      |> assign(:status, assigns.node_state == :initialized && assigns.status_map[module.name])

    ~H"""
    <article
      id={"acq-" <> @module.name}
      data-card
      class={[
        "@container relative [--tip-max:calc(100cqw-2.5rem)] flex min-w-0 flex-col gap-3 overflow-hidden sc-panel p-3.5 transition-[color,background-color,border-color,opacity]",
        if(@module.name == @selected,
          do: "border-primary ring-2 ring-primary/20",
          else: "hover:border-primary"
        ),
        card_tint(@status),
        @node_state != :initialized && "border-dashed opacity-75"
      ]}
      data-stale={to_string(@node_state != :initialized)}
      data-status={@status}
    >
      <span
        :if={@status in [:busy, :warning, :error]}
        class={["absolute inset-y-0 left-0 w-1", card_edge(@status)]}
        aria-hidden="true"
      ></span>
      <header class="flex flex-wrap items-start gap-x-4 gap-y-2">
        <button
          type="button"
          phx-click="select_module"
          phx-value-module={@module.name}
          data-card-open
          class="min-w-0 cursor-pointer text-left"
          title={@module.description}
        >
          <.group_name group={@module.group} headed={@headed} />
          <span class="block truncate text-base leading-snug font-semibold hover:underline">
            {Util.display_name(@module.name)}
          </span>
          <span class="block text-xs text-muted">
            <span class="sc-adv font-mono">{class_label(@module.highest_interface_class)} ·</span>
            {length(@channels)} {if length(@channels) == 1, do: "channel", else: "channels"}
          </span>
        </button>
        <.proxy_badge id={"acq-" <> @module.name <> "-proxy"} module={@module} compact />
        <div :if={Module.has_status?(@module)} class="min-w-0 flex-1 basis-40">
          <.live_component
            module={ModuleIndicator}
            id={"module_indicator_mod:" <> @node_id_str <> ":" <> @module.name}
            host={@node.host}
            port={@node.port}
            module_name={@module.name}
            highest_if_class={@module.highest_interface_class}
            status_param={Module.get_parameter(@module, "status")}
            node_state={@node_state}
            indicator_select={:inner}
          />
        </div>
        <div class="ml-auto flex flex-wrap items-center gap-1.5">
          <.live_component
            :for={command <- @commands}
            module={CommandDisplay}
            id={"module_dash:" <> @node_id_str <> ":" <> @module.name <> ":" <> command.name}
            class=""
            host={@node.host}
            port={@node.port}
            location="module_dash"
            module_name={@module.name}
            command={command}
            variant={:button}
            id_str={"module_dash:" <> @node_id_str <> ":" <> @module.name <> ":" <> command.name}
          />
          <button
            type="button"
            phx-click="select_module"
            phx-value-module={@module.name}
            class="cursor-pointer rounded-md px-1.5 py-1 text-xs font-medium text-ink hover:bg-base-200"
          >
            <.more module={@module} other_commands={@other_commands} />
          </button>
        </div>
      </header>

      <div
        :if={@channels != []}
        class="grid grid-cols-[repeat(auto-fill,minmax(200px,1fr))] gap-2"
      >
        <%= for {role, name, channel} <- @channels do %>
          <.acquisition_channel
            :if={channel}
            role={role}
            module={channel}
            node={@node}
            node_id_str={@node_id_str}
            selected={name == @selected}
            node_state={@node_state}
            status={@node_state == :initialized && @status_map[name]}
          />
          <div
            :if={!channel}
            id={"acq-channel-missing-" <> name}
            class="rounded-box border border-dashed border-line p-2.5 text-xs text-muted"
          >
            <span class="font-mono font-semibold">{role}</span>
            → <span class="font-mono">{name}</span> is not a module of this node
          </div>
        <% end %>
      </div>
      <p :if={@channels == []} class="text-xs text-muted">
        No channels listed in <span class="font-mono">acquisition_channels</span>.
      </p>
    </article>
    """
  end

  attr :role, :string, required: true
  attr :module, :map, required: true
  attr :node, :map, required: true
  attr :node_id_str, :string, required: true
  attr :selected, :boolean, default: false
  attr :node_state, :atom, default: :initialized
  attr :status, :any, default: nil

  # One channel: role, own status (channels can be busy on their own, e.g. a
  # detector still counting), value, progress towards its goal and trend.
  defp acquisition_channel(assigns) do
    value_param = Module.get_parameter(assigns.module, "value")

    assigns =
      assigns
      |> assign(:value_param, value_param)
      |> assign(:has_goal, Module.get_parameter(assigns.module, "goal") != nil)

    ~H"""
    <div
      id={"acq-channel-" <> @module.name}
      data-card
      class={[
        "@container relative [--tip-max:calc(100cqw-2.5rem)] flex min-w-0 flex-col gap-1.5 overflow-hidden rounded-box border bg-base-100 p-2.5 transition-colors",
        if(@selected, do: "border-primary ring-2 ring-primary/20", else: "hover:border-primary"),
        card_tint(@status)
      ]}
      data-status={@status}
    >
      <span
        :if={@status in [:busy, :warning, :error]}
        class={["absolute inset-y-0 left-0 w-1", card_edge(@status)]}
        aria-hidden="true"
      ></span>
      <div class="flex items-start gap-2">
        <button
          type="button"
          phx-click="select_module"
          phx-value-module={@module.name}
          data-card-open
          class="min-w-0 flex-1 cursor-pointer text-left"
          title={@module.description}
        >
          <span class="block truncate font-mono text-sm font-semibold hover:underline">
            {@role}
          </span>
          <span class="block truncate text-xs text-muted">
            {Util.display_name(@module.name)}
          </span>
        </button>
        <.proxy_badge id={"acq-channel-" <> @module.name <> "-proxy"} module={@module} compact />
        <.live_component
          :if={Module.has_status?(@module)}
          module={ModuleIndicator}
          id={"module_indicator_mod:" <> @node_id_str <> ":" <> @module.name}
          host={@node.host}
          port={@node.port}
          module_name={@module.name}
          highest_if_class={@module.highest_interface_class}
          status_param={Module.get_parameter(@module, "status")}
          node_state={@node_state}
          indicator_select={:compact}
        />
      </div>

      <.live_component
        :if={@value_param}
        module={ParameterValueDisplay}
        id={"module_dash:" <> @node_id_str <> ":" <> @module.name <> ":value"}
        class=""
        host={@node.host}
        port={@node.port}
        location="module_dash"
        module_name={@module.name}
        parameter={@value_param}
        variant={:hero}
        id_str={"module_dash:" <> @node_id_str <> ":" <> @module.name <> ":value"}
      />

      <.live_component
        :if={@has_goal}
        module={AcquisitionGoal}
        id={AcquisitionGoal.id(@node_id_str, @module.name)}
        host={@node.host}
        port={@node.port}
        channel={@module}
      />

      <.live_component
        :if={@value_param && ValueFormat.numeric?(@value_param.datainfo)}
        module={Sparkline}
        id={sparkline_id(@node, @module.name)}
        value_param={@value_param}
        target_param={nil}
      />
    </div>
    """
  end

  attr :module, :map, required: true
  attr :node, :map, required: true
  attr :selected, :boolean, default: false
  attr :node_state, :atom, default: :initialized
  attr :status, :atom, default: nil, doc: "SECoP status range: :idle, :busy, :warning, :error"
  attr :headed, :boolean, default: false, doc: "a heading names the group"

  def module_card(assigns) do
    module = assigns.module
    value_param = Module.get_parameter(module, "value")
    target_param = Module.get_parameter(module, "target")

    card_commands =
      module.commands
      |> Enum.filter(&(&1.name in @card_commands))
      |> Enum.sort_by(&(&1.name != "stop"))

    other_commands = length(module.commands) - length(card_commands)

    assigns =
      assigns
      |> assign(:node_id_str, node_id_str(assigns.node))
      |> assign(:value_param, value_param)
      |> assign(:target_param, if(target_param && not target_param.readonly, do: target_param))
      |> assign(:card_commands, card_commands)
      |> assign(:other_commands, other_commands)
      |> assign(:has_status, Module.has_status?(module))

    ~H"""
    <.card_shell
      module={@module}
      selected={@selected}
      node_state={@node_state}
      status={@status}
      other_commands={@other_commands}
      headed={@headed}
    >
      <.live_component
        :if={@has_status}
        module={ModuleIndicator}
        id={"module_indicator_mod:" <> @node_id_str <> ":" <> @module.name}
        host={@node.host}
        port={@node.port}
        module_name={@module.name}
        highest_if_class={@module.highest_interface_class}
        status_param={Module.get_parameter(@module, "status")}
        node_state={@node_state}
        indicator_select={:inner}
      />

      <.live_component
        :if={@value_param}
        module={ParameterValueDisplay}
        id={"module_dash:" <> @node_id_str <> ":" <> @module.name <> ":value"}
        class=""
        host={@node.host}
        port={@node.port}
        location="module_dash"
        module_name={@module.name}
        parameter={@value_param}
        variant={:hero}
        id_str={"module_dash:" <> @node_id_str <> ":" <> @module.name <> ":value"}
      />

      <.live_component
        :if={@target_param}
        module={ParameterValueDisplay}
        id={"module_dash:" <> @node_id_str <> ":" <> @module.name <> ":target"}
        class={if(Visibility.advanced?(@target_param), do: "sc-adv", else: "")}
        host={@node.host}
        port={@node.port}
        location="module_dash"
        module_name={@module.name}
        parameter={@target_param}
        variant={:target}
        id_str={"module_dash:" <> @node_id_str <> ":" <> @module.name <> ":target"}
      />

      <.live_component
        :if={@value_param && ValueFormat.numeric?(@value_param.datainfo)}
        module={Sparkline}
        id={sparkline_id(@node, @module.name)}
        value_param={@value_param}
        target_param={plotted_target(@module)}
      />

      <:actions>
        <.live_component
          :for={command <- @card_commands}
          module={CommandDisplay}
          id={"module_dash:" <> @node_id_str <> ":" <> @module.name <> ":" <> command.name}
          class=""
          host={@node.host}
          port={@node.port}
          location="module_dash"
          module_name={@module.name}
          command={command}
          variant={:button}
          id_str={"module_dash:" <> @node_id_str <> ":" <> @module.name <> ":" <> command.name}
        />
      </:actions>
    </.card_shell>
    """
  end

  attr :match, :map, required: true, doc: "the module's system match, whose role gives a card"
  attr :module, :map, required: true
  attr :node, :map, required: true
  attr :selected, :boolean, default: false
  attr :node_state, :atom, default: :initialized
  attr :status, :atom, default: nil
  attr :headed, :boolean, default: false

  # A module matched to a system role with a custom card: the shared chrome
  # around the role's body (see `SecantServiceWeb.SystemRole`). The card
  # chooses which commands it shows, so the parameters button counts all.
  defp system_card(assigns) do
    %{binding: binding} = assigns.match

    assigns =
      assigns
      |> assign(:body, Systems.card(assigns.match).body)
      |> assign(:binding, binding)
      |> assign(:reference, Binding.reference(binding))
      |> assign(:node_id_str, node_id_str(assigns.node))

    ~H"""
    <.card_shell
      module={@module}
      selected={@selected}
      node_state={@node_state}
      status={@status}
      other_commands={length(@module.commands)}
      headed={@headed}
      data-system={@reference}
      data-role={@binding.role}
    >
      <:badge>
        <span
          id={"card-" <> @module.name <> "-system"}
          class="tooltip tooltip-left shrink-0 text-muted before:max-w-[var(--tip-max,20rem)]"
          data-tip={@reference <> " · " <> @binding.role <> " of " <> @binding.local_name}
          aria-label={"Role " <> @binding.role <> " of " <> @binding.local_name <> " (" <> @reference <> ")"}
        >
          <.icon name="hero-squares-2x2-micro" class="size-3.5" />
        </span>
      </:badge>
      <.role_body
        body={@body}
        module={@module}
        node={@node}
        node_id_str={@node_id_str}
        binding={@binding}
        node_state={@node_state}
        status={@status}
        location="module_dash"
      />
    </.card_shell>
    """
  end

  # Renders a role's card body, a function component held in an assign.
  defp role_body(assigns) do
    {body, assigns} = Map.pop(assigns, :body)
    body.(assigns)
  end

  attr :module, :map, required: true
  attr :selected, :boolean, default: false
  attr :node_state, :atom, default: :initialized
  attr :status, :atom, default: nil
  attr :other_commands, :integer, default: 0, doc: "commands not shown on the card"
  attr :headed, :boolean, default: false
  attr :rest, :global
  slot :badge
  slot :inner_block
  slot :actions

  # The chrome every module card shares: selection border, status tint and
  # edge, the stale look, the header and the parameters button.
  defp card_shell(assigns) do
    ~H"""
    <article
      id={"card-" <> @module.name}
      data-card
      class={[
        "@container relative [--tip-max:calc(100cqw-2.5rem)] flex min-w-0 flex-col gap-2 overflow-hidden sc-panel p-3.5 transition-[color,background-color,border-color,opacity]",
        if(@selected, do: "border-primary ring-2 ring-primary/20", else: "hover:border-primary"),
        card_tint(@node_state == :initialized && @status),
        folded?(@module, @status, @selected) && "sc-adv",
        @node_state != :initialized && "border-dashed opacity-75"
      ]}
      data-stale={to_string(@node_state != :initialized)}
      data-status={@status}
      {@rest}
    >
      <span
        :if={@node_state == :initialized && @status in [:busy, :warning, :error]}
        class={["absolute inset-y-0 left-0 w-1", card_edge(@status)]}
        aria-hidden="true"
      ></span>
      <header class="flex items-start gap-2">
        <button
          type="button"
          phx-click="select_module"
          phx-value-module={@module.name}
          data-card-open
          class="min-w-0 flex-1 cursor-pointer text-left"
          title={@module.description}
        >
          <.group_name group={@module.group} headed={@headed} />
          <span class="block truncate text-base leading-snug font-semibold hover:underline">
            {Util.display_name(@module.name)}
          </span>
          <span class="sc-plain block truncate text-xs text-muted">{module_subtitle(@module)}</span>
          <span class="sc-adv block font-mono text-xs text-muted">
            {class_label(@module.highest_interface_class)}
          </span>
        </button>
        <.proxy_badge id={"card-" <> @module.name <> "-proxy"} module={@module} compact />
        {render_slot(@badge)}
      </header>

      {render_slot(@inner_block)}

      <footer class="mt-auto flex flex-wrap items-center gap-1.5 pt-1">
        {render_slot(@actions)}
        <span class="flex-1"></span>
        <button
          type="button"
          phx-click="select_module"
          phx-value-module={@module.name}
          class="cursor-pointer rounded-md px-1.5 py-1 text-xs font-medium text-ink hover:bg-base-200"
        >
          <.more module={@module} other_commands={@other_commands} />
        </button>
      </footer>
    </article>
    """
  end

  attr :module, :map, required: true
  attr :other_commands, :integer, required: true

  # what the button to the module's panel says
  defp more(assigns) do
    ~H"""
    <span class="sc-plain">Details</span>
    <span class="sc-adv">
      {count(length(@module.parameters), "parameter")}<span :if={@other_commands > 0}> · {count(
        @other_commands,
        "command"
      )}</span>
    </span>
    <span aria-hidden="true">›</span>
    """
  end

  defp count(1, what), do: "1 " <> what
  defp count(n, what), do: "#{n} #{what}s"

  # warn and error tint the whole card; busy only gets the edge
  defp card_tint(:error), do: "bg-st-error/8"
  defp card_tint(:warning), do: "bg-st-warn/8"
  defp card_tint(_), do: "bg-base-100"

  defp card_edge(:error), do: "bg-st-error"
  defp card_edge(:warning), do: "bg-st-warn"
  defp card_edge(_), do: "bg-st-busy-fill"
end
