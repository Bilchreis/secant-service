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
  @acquisition_commands ["prepare", "go", "hold", "stop"]

  attr :node, :map, required: true
  attr :selected, :string, default: nil
  attr :status_map, :map, default: %{}, doc: "module name → status, for the card tint"

  attr :card_statuses, :map, default: %{}, doc: "module name → processed status report"
  attr :card_values, :map, default: %{}, doc: "module name → processed value report"
  attr :card_pollintervals, :map, default: %{}, doc: "module name → pollinterval ms"
  attr :layout, :map, default: nil, doc: "precomputed per-node card layout, optional"

  attr :node_state, :atom,
    default: :initialized,
    doc: ":initialized, :paused or a disconnected state"

  attr :matches, :map,
    default: %{},
    doc: "module name → system match (`SecantServiceWeb.Systems.matches/2`)"

  def module_grid(assigns) do
    ctx = grid_context(assigns)
    {section_rows, folded_count} = Enum.map_reduce(ctx.groups, 0, &build_section(&1, &2, ctx))
    assigns = assign(assigns, sections: section_rows, folded_count: folded_count)

    ~H"""
    <div
      id="module-grid"
      class="grid min-w-0 grid-cols-[repeat(auto-fill,minmax(min(100%,228px),1fr))] gap-3"
    >
      <section
        :for={sec <- @sections}
        :key={sec.key}
        class="contents"
        aria-label={sec.label || "Modules"}
      >
        <.group_heading
          :if={sec.headed}
          label={sec.label}
          count={sec.count}
          folded={sec.folded}
        />
        <div :if={sec.controllers != []} class="col-span-full flex flex-col gap-3">
          <.acquisition_card
            :for={ctrl <- sec.controllers}
            :key={ctrl.key}
            ctrl={ctrl}
          />
        </div>
        <.grid_card :for={item <- sec.cards} :key={item.key} item={item} />
      </section>
      <div :if={@folded_count > 0} class="sc-plain col-span-full">
        <.folded_note id="grid-folded" count={@folded_count} what="module" />
      </div>
    </div>
    """
  end

  defp grid_context(assigns) do
    node = assigns.node
    layout = assigns.layout
    groups = if layout, do: layout.card_groups, else: group_cards(node.modules)

    %{
      node: node,
      uuid: node.uuid,
      node_id_str: node_id_str(node),
      groups: groups,
      headed: if(layout, do: layout.headed, else: length(groups) > 1),
      card_meta: if(layout, do: layout.card_meta, else: %{}),
      acq_meta: if(layout, do: layout.acq_meta, else: %{}),
      status_map: assigns.status_map,
      card_statuses: assigns.card_statuses,
      card_values: assigns.card_values,
      card_pollintervals: assigns.card_pollintervals,
      selected: assigns.selected,
      node_state: assigns.node_state,
      matches: assigns.matches
    }
  end

  defp build_section({label, controllers, modules}, total_folded, ctx) do
    {cards, group_folded} = Enum.map_reduce(modules, 0, &build_card_item(&1, &2, ctx))
    ctrl_items = Enum.map(controllers, &build_ctrl_item(&1, ctx))

    section = %{
      key: "#{ctx.uuid}:sec:#{label || ""}",
      label: label,
      headed: ctx.headed,
      count: length(controllers) + length(modules),
      folded: group_folded,
      controllers: ctrl_items,
      cards: cards
    }

    {section, total_folded + group_folded}
  end

  defp build_card_item(module, acc, ctx) do
    name = module.name
    status = Map.get(ctx.status_map, name)
    sel? = name == ctx.selected
    is_folded = folded?(module, status, sel?)
    match = Map.get(ctx.matches, name)

    item =
      if Systems.card(match) != nil do
        %{
          key: "#{ctx.uuid}:sys:#{name}",
          kind: :system,
          module: module,
          match: match,
          node: ctx.node,
          headed: ctx.headed,
          selected: sel?,
          node_state: ctx.node_state,
          status: status
        }
      else
        meta = Map.get(ctx.card_meta, name) || module_card_meta(ctx.node, module)

        %{
          key: "#{ctx.uuid}:mod:#{name}",
          kind: :module,
          module: module,
          meta: meta,
          node_host: ctx.node.host,
          node_port: ctx.node.port,
          node_id_str: ctx.node_id_str,
          headed: ctx.headed,
          selected: sel?,
          node_state: ctx.node_state,
          status: status,
          status_value: Map.get(ctx.card_statuses, name),
          value_report: Map.get(ctx.card_values, name),
          pollinterval_ms: Map.get(ctx.card_pollintervals, name)
        }
      end

    {item, if(is_folded, do: acc + 1, else: acc)}
  end

  defp build_ctrl_item(controller, ctx) do
    c_name = controller.name
    c_meta = Map.get(ctx.acq_meta, c_name) || acquisition_card_meta(ctx.node, controller)
    channels = Enum.map(c_meta.channels, &build_channel_item(&1, c_name, ctx))

    %{
      key: "#{ctx.uuid}:acq:#{c_name}",
      module: controller,
      meta: c_meta,
      node_host: ctx.node.host,
      node_port: ctx.node.port,
      node_id_str: ctx.node_id_str,
      headed: ctx.headed,
      selected: c_name == ctx.selected,
      node_state: ctx.node_state,
      status: ctx.node_state == :initialized && Map.get(ctx.status_map, c_name),
      status_value: Map.get(ctx.card_statuses, c_name),
      channels: channels
    }
  end

  defp build_channel_item(%{missing: true, role: role, name: name}, c_name, ctx) do
    %{
      key: "#{ctx.uuid}:acqm:#{c_name}:#{role}:#{name}",
      missing: true,
      role: role,
      name: name
    }
  end

  defp build_channel_item(%{module: ch_mod} = cm, _c_name, ctx) do
    ch_name = ch_mod.name

    %{
      key: "#{ctx.uuid}:acqc:#{ch_name}",
      missing: false,
      role: cm.role,
      module: ch_mod,
      meta: cm,
      node_host: ctx.node.host,
      node_port: ctx.node.port,
      node_id_str: ctx.node_id_str,
      selected: ch_name == ctx.selected,
      node_state: ctx.node_state,
      status: ctx.node_state == :initialized && Map.get(ctx.status_map, ch_name),
      status_value: Map.get(ctx.card_statuses, ch_name),
      value_report: Map.get(ctx.card_values, ch_name),
      pollinterval_ms: Map.get(ctx.card_pollintervals, ch_name)
    }
  end

  defp grid_card(%{item: %{kind: :system} = item} = assigns) do
    assigns = assign(assigns, :item, item)

    ~H"""
    <.system_card
      match={@item.match}
      module={@item.module}
      node={@item.node}
      headed={@item.headed}
      selected={@item.selected}
      node_state={@item.node_state}
      status={@item.status}
    />
    """
  end

  defp grid_card(%{item: %{kind: :module} = item} = assigns) do
    assigns = assign(assigns, :item, item)

    ~H"""
    <.fast_module_card item={@item} />
    """
  end

  @doc false
  def module_card_meta(node, module) do
    value_param = Module.get_parameter(module, "value")
    target_param = Module.get_parameter(module, "target")

    card_commands =
      module.commands
      |> Enum.filter(&(&1.name in @card_commands))
      |> Enum.sort_by(&(&1.name != "stop"))

    %{
      value_param: value_param,
      target_param: if(target_param && not target_param.readonly, do: target_param),
      card_commands: card_commands,
      other_commands: length(module.commands) - length(card_commands),
      has_status: Module.has_status?(module),
      numeric_value: value_param != nil and ValueFormat.numeric?(value_param.datainfo),
      plotted_target: plotted_target(module),
      spark_id: sparkline_id(node, module.name)
    }
  end

  @doc false
  def acquisition_card_meta(node, controller) do
    commands =
      @acquisition_commands
      |> Enum.map(fn name -> Enum.find(controller.commands, &(&1.name == name)) end)
      |> Enum.reject(&is_nil/1)

    channels =
      for {role, name, channel} <- Acquisition.channels(controller, node.modules) do
        if channel do
          value_param = Module.get_parameter(channel, "value")

          %{
            missing: false,
            role: role,
            module: channel,
            value_param: value_param,
            has_status: Module.has_status?(channel),
            has_goal: Module.get_parameter(channel, "goal") != nil,
            numeric_value: value_param != nil and ValueFormat.numeric?(value_param.datainfo),
            spark_id: sparkline_id(node, channel.name)
          }
        else
          %{missing: true, role: role, name: name}
        end
      end

    %{
      commands: commands,
      other_commands: length(controller.commands) - length(commands),
      has_status: Module.has_status?(controller),
      channel_count: length(channels),
      channels: channels
    }
  end

  @doc """
  Chooses between a heading for each group of module cards and one compact grid.
  Kept per browser and applied in CSS alone, like the Advanced switch. Nothing
  for a node whose cards are all in one group.
  """
  attr :node, :map, required: true
  attr :multiple_groups, :boolean, default: nil

  def group_switch(assigns) do
    show? =
      if is_boolean(assigns.multiple_groups),
        do: assigns.multiple_groups,
        else: match?([_, _ | _], group_cards(assigns.node.modules))

    assigns = assign(assigns, :show?, show?)

    ~H"""
    <div
      :if={@show?}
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

  attr :ctrl, :map, required: true

  # An AcquisitionController with its channels (its `acquisition_channels`
  # property) as tiles. The channel tiles reuse the component ids of a plain
  # module card, so the dashboard's value routing reaches them unchanged.
  defp acquisition_card(assigns) do
    ~H"""
    <article
      id={"acq-" <> @ctrl.module.name}
      data-card
      class={[
        "@container relative [--tip-max:calc(100cqw-2.5rem)] flex min-w-0 flex-col gap-3 overflow-hidden sc-panel p-3.5 transition-[color,background-color,border-color,opacity]",
        if(@ctrl.selected,
          do: "border-primary ring-2 ring-primary/20",
          else: "hover:border-primary"
        ),
        card_tint(@ctrl.status),
        @ctrl.node_state != :initialized && "border-dashed opacity-75"
      ]}
      data-stale={to_string(@ctrl.node_state != :initialized)}
      data-status={@ctrl.status}
    >
      <span
        :if={@ctrl.status in [:busy, :warning, :error]}
        class={["absolute inset-y-0 left-0 w-1", card_edge(@ctrl.status)]}
        aria-hidden="true"
      ></span>
      <header class="flex flex-wrap items-start gap-x-4 gap-y-2">
        <button
          type="button"
          phx-click="select_module"
          phx-value-module={@ctrl.module.name}
          data-card-open
          class="min-w-0 cursor-pointer text-left"
          title={@ctrl.module.description}
        >
          <.group_name group={@ctrl.module.group} headed={@ctrl.headed} />
          <span class="block truncate text-base leading-snug font-semibold hover:underline">
            {Util.display_name(@ctrl.module.name)}
          </span>
          <span class="block text-xs text-muted">
            <span class="sc-adv font-mono">
              {class_label(@ctrl.module.highest_interface_class)} ·
            </span>
            {@ctrl.meta.channel_count} {if @ctrl.meta.channel_count == 1,
              do: "channel",
              else: "channels"}
          </span>
        </button>
        <.proxy_badge id={"acq-" <> @ctrl.module.name <> "-proxy"} module={@ctrl.module} compact />
        <div :if={@ctrl.meta.has_status} class="min-w-0 flex-1 basis-40">
          <ModuleIndicator.status_indicator
            id={"module_indicator_mod:" <> @ctrl.node_id_str <> ":" <> @ctrl.module.name}
            status_value={@ctrl.status_value}
            node_state={@ctrl.node_state}
            layout={:stacked}
            has_status={true}
          />
        </div>
        <div class="ml-auto flex flex-wrap items-center gap-1.5">
          <.live_component
            :for={command <- @ctrl.meta.commands}
            module={CommandDisplay}
            id={"module_dash:" <> @ctrl.node_id_str <> ":" <> @ctrl.module.name <> ":" <> command.name}
            class=""
            host={@ctrl.node_host}
            port={@ctrl.node_port}
            location="module_dash"
            module_name={@ctrl.module.name}
            command={command}
            variant={:button}
            id_str={"module_dash:" <> @ctrl.node_id_str <> ":" <> @ctrl.module.name <> ":" <> command.name}
          />
          <button
            type="button"
            phx-click="select_module"
            phx-value-module={@ctrl.module.name}
            class="cursor-pointer rounded-md px-1.5 py-1 text-xs font-medium text-ink hover:bg-base-200"
          >
            <.more module={@ctrl.module} other_commands={@ctrl.meta.other_commands} />
          </button>
        </div>
      </header>

      <div
        :if={@ctrl.channels != []}
        class="grid grid-cols-[repeat(auto-fill,minmax(200px,1fr))] gap-2"
      >
        <.acquisition_channel_tile :for={ch <- @ctrl.channels} :key={ch.key} ch={ch} />
      </div>
      <p :if={@ctrl.channels == []} class="text-xs text-muted">
        No channels listed in <span class="font-mono">acquisition_channels</span>.
      </p>
    </article>
    """
  end

  defp acquisition_channel_tile(%{ch: %{missing: true}} = assigns) do
    ~H"""
    <div
      id={"acq-channel-missing-" <> @ch.name}
      class="rounded-box border border-dashed border-line p-2.5 text-xs text-muted"
    >
      <span class="font-mono font-semibold">{@ch.role}</span>
      → <span class="font-mono">{@ch.name}</span> is not a module of this node
    </div>
    """
  end

  # One channel: role, own status (channels can be busy on their own, e.g. a
  # detector still counting), value, progress towards its goal and trend.
  defp acquisition_channel_tile(assigns) do
    ~H"""
    <div
      id={"acq-channel-" <> @ch.module.name}
      data-card
      class={[
        "@container relative [--tip-max:calc(100cqw-2.5rem)] flex min-w-0 flex-col gap-1.5 overflow-hidden rounded-box border bg-base-100 p-2.5 transition-colors",
        if(@ch.selected, do: "border-primary ring-2 ring-primary/20", else: "hover:border-primary"),
        card_tint(@ch.status)
      ]}
      data-status={@ch.status}
    >
      <span
        :if={@ch.status in [:busy, :warning, :error]}
        class={["absolute inset-y-0 left-0 w-1", card_edge(@ch.status)]}
        aria-hidden="true"
      ></span>
      <div class="flex items-start gap-2">
        <button
          type="button"
          phx-click="select_module"
          phx-value-module={@ch.module.name}
          data-card-open
          class="min-w-0 flex-1 cursor-pointer text-left"
          title={@ch.module.description}
        >
          <span class="block truncate font-mono text-sm font-semibold hover:underline">
            {@ch.role}
          </span>
          <span class="block truncate text-xs text-muted">
            {Util.display_name(@ch.module.name)}
          </span>
        </button>
        <.proxy_badge id={"acq-channel-" <> @ch.module.name <> "-proxy"} module={@ch.module} compact />
        <ModuleIndicator.status_indicator
          :if={@ch.meta.has_status}
          id={"module_indicator_mod:" <> @ch.node_id_str <> ":" <> @ch.module.name}
          status_value={@ch.status_value}
          node_state={@ch.node_state}
          layout={:inline}
          has_status={true}
        />
      </div>

      <ParameterValueDisplay.hero_display
        :if={@ch.meta.value_param}
        id_str={"module_dash:" <> @ch.node_id_str <> ":" <> @ch.module.name <> ":value"}
        parameter={@ch.meta.value_param}
        value_map={@ch.value_report}
        pollinterval_ms={@ch.pollinterval_ms}
      />

      <.live_component
        :if={@ch.meta.has_goal}
        module={AcquisitionGoal}
        id={AcquisitionGoal.id(@ch.node_id_str, @ch.module.name)}
        host={@ch.node_host}
        port={@ch.node_port}
        channel={@ch.module}
      />

      <.live_component
        :if={@ch.meta.numeric_value}
        module={Sparkline}
        id={@ch.meta.spark_id}
        value_param={@ch.meta.value_param}
        target_param={nil}
      />
    </div>
    """
  end

  defp fast_module_card(assigns) do
    ~H"""
    <.card_shell
      module={@item.module}
      selected={@item.selected}
      node_state={@item.node_state}
      status={@item.status}
      other_commands={@item.meta.other_commands}
      headed={@item.headed}
    >
      <ModuleIndicator.status_indicator
        :if={@item.meta.has_status}
        id={"module_indicator_mod:" <> @item.node_id_str <> ":" <> @item.module.name}
        status_value={@item.status_value}
        node_state={@item.node_state}
        layout={:stacked}
        has_status={true}
      />

      <ParameterValueDisplay.hero_display
        :if={@item.meta.value_param}
        id_str={"module_dash:" <> @item.node_id_str <> ":" <> @item.module.name <> ":value"}
        parameter={@item.meta.value_param}
        value_map={@item.value_report}
        pollinterval_ms={@item.pollinterval_ms}
      />

      <.live_component
        :if={@item.meta.target_param}
        module={ParameterValueDisplay}
        id={"module_dash:" <> @item.node_id_str <> ":" <> @item.module.name <> ":target"}
        class={if(Visibility.advanced?(@item.meta.target_param), do: "sc-adv", else: "")}
        host={@item.node_host}
        port={@item.node_port}
        location="module_dash"
        module_name={@item.module.name}
        parameter={@item.meta.target_param}
        variant={:target}
        id_str={"module_dash:" <> @item.node_id_str <> ":" <> @item.module.name <> ":target"}
      />

      <.live_component
        :if={@item.meta.numeric_value}
        module={Sparkline}
        id={@item.meta.spark_id}
        value_param={@item.meta.value_param}
        target_param={@item.meta.plotted_target}
      />

      <:actions>
        <.live_component
          :for={command <- @item.meta.card_commands}
          module={CommandDisplay}
          id={"module_dash:" <> @item.node_id_str <> ":" <> @item.module.name <> ":" <> command.name}
          class=""
          host={@item.node_host}
          port={@item.node_port}
          location="module_dash"
          module_name={@item.module.name}
          command={command}
          variant={:button}
          id_str={"module_dash:" <> @item.node_id_str <> ":" <> @item.module.name <> ":" <> command.name}
        />
      </:actions>
    </.card_shell>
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
