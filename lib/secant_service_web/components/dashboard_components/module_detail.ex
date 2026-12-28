defmodule SecantServiceWeb.DashboardComponents.ModuleDetail do
  @moduledoc """
  Detail of one module: the live inspector and the data browser's main
  panel, and the resizable side panel around it.
  """
  use Phoenix.Component
  use SecantServiceWeb, :verified_routes

  alias Phoenix.LiveView.JS
  alias SecantService.Acquisition
  alias SecantService.SecNodes.Module
  alias SecantService.Util
  alias SecantServiceWeb.Components.CommandDisplay
  alias SecantServiceWeb.Components.DashParameter
  alias SecantServiceWeb.Components.HistoryDB
  alias SecantServiceWeb.Components.ModuleIndicator
  alias SecantServiceWeb.Systems
  alias SecantServiceWeb.ValueFormat

  import SecantServiceWeb.CoreComponents
  import SecantServiceWeb.SECoPComponents
  import SecantServiceWeb.DashboardComponents
  import SecantServiceWeb.DashboardComponents.SystemLinks

  attr :module, :map, required: true
  attr :node, :map, required: true
  attr :mode, :atom, default: :live
  attr :plot_param, :string, default: nil
  attr :plot_id, :string, required: true
  attr :chart_height, :integer, default: 260
  attr :node_state, :atom, default: :initialized
  attr :bindings, :map, default: %{}, doc: "module name → SECoP system bindings"
  attr :matches, :map, default: %{}, doc: "module name → system match"
  attr :schemata, :map, default: nil, doc: "the node's resolved schemata, nil while loading"
  attr :range_slider, :boolean, default: true, doc: "false hides the plot's ⇄ time range slider"

  attr :nodes, :map,
    default: nil,
    doc: "connected nodes (node id → summary), to link a proxy module's origin; nil for none"

  def module_detail(assigns) do
    module = assigns.module
    plot_parameter = assigns.plot_param && Module.get_parameter(module, assigns.plot_param)

    module_json =
      case Map.get(assigns.node, :describe_message) do
        %{"modules" => modules} when is_map(modules) -> Map.get(modules, module.name)
        _ -> nil
      end

    plot_spec = plot_spec(module, plot_parameter, assigns.matches)

    acquisition_source =
      if plot_spec == nil and (plot_parameter == nil or plot_parameter.name == "value") do
        Acquisition.channel_source(module, assigns.node.modules)
      end

    # the controller's acquiring time, on the plot of the channel's value
    activity_source =
      if plot_parameter == nil or plot_parameter.name == "value" do
        Acquisition.activity_source(module, assigns.node.modules)
      end

    assigns =
      assigns
      |> assign(:node_id_str, node_id_str(assigns.node))
      |> assign(:plot_parameter, plot_parameter)
      |> assign(:plot_obj, plot_parameter || module)
      |> assign(:has_value, Module.get_parameter(module, "value") != nil)
      |> assign(:param_groups, group_accessibles(sort_parameters(module.parameters)))
      |> assign(
        :quick_commands,
        if(assigns.mode == :live, do: sort_commands(module.commands), else: [])
      )
      |> assign(:command_groups, group_accessibles(module.commands))
      |> assign(:module_json, module_json && Jason.encode!(module_json, pretty: true))
      |> assign(:acq_channels, acq_channels(module, assigns.node.modules))
      |> assign(:acq_controller, Acquisition.controller_of(module, assigns.node.modules))
      |> assign(:acquisition_source, acquisition_source)
      |> assign(:activity_source, activity_source)
      |> assign(:module_bindings, Map.get(assigns.bindings, module.name, []))
      |> assign(:plot_spec, plot_spec)
      |> assign(:origin, Module.origin(module))
      |> assign(:origin_node, origin_node(Module.origin(module), assigns.nodes))
      |> assign(:implementation_link, List.first(source_links(module, :_implementation_url)))
      |> assign(:advanced_param_count, Enum.count(module.parameters, &advanced_parameter?/1))

    ~H"""
    <div class="flex flex-col gap-4" id={"module-detail-" <> @module.name}>
      <header class="border-b border-line/70 pb-3">
        <div class="flex flex-wrap items-center gap-x-2.5 gap-y-1">
          <h2 class="text-lg font-bold tracking-tight text-base-content">
            {Util.display_name(@module.name)}
          </h2>
          <span class="sc-dev-inline rounded-field border border-line bg-base-200 px-1.5 py-0.5 font-mono text-[10px] text-muted">
            {class_label(@module.highest_interface_class)}
          </span>
          <span class="sc-dev-inline-flex">
            <.proxy_badge id="proxy-badge" module={@module} />
          </span>
          <span class="flex-1"></span>
          <.live_component
            :if={@mode == :live and Module.has_status?(@module)}
            module={ModuleIndicator}
            id={"module_indicator_insp:" <> @node_id_str <> ":" <> @module.name}
            host={@node.host}
            port={@node.port}
            module_name={@module.name}
            highest_if_class={@module.highest_interface_class}
            status_param={Module.get_parameter(@module, "status")}
            node_state={@node_state}
            indicator_select={:compact}
          />
        </div>
        <div class="sc-dev-block mt-0.5 font-mono text-[11px] text-muted">
          {@node_id_str} · {@module.name}
        </div>
        <div
          :if={@module.implementation || @implementation_link}
          id="module-implementation"
          class="sc-dev-block mt-0.5 font-mono text-[11px] break-all text-muted"
          title="The class that implements the module (SECoP implementation)"
        >
          <.external_link
            :if={@implementation_link}
            id="implementation-url"
            href={@implementation_link.url}
            title={"Source of the module class: " <> @implementation_link.url}
            class="text-base-content"
          >
            {@module.implementation || url_file_name(@implementation_link.url)}
          </.external_link>
          <span :if={!@implementation_link}>{@module.implementation}</span>
          <.source_state :if={@implementation_link} state={@implementation_link.state} />
        </div>
        <p
          :if={@module.description}
          class="mt-1.5 whitespace-pre-line text-[13px] leading-relaxed text-muted"
        >
          {String.trim(@module.description)}
        </p>
        <p :if={@acq_controller} id="acq-controller-link" class="mt-1.5 text-xs text-muted">
          Channel
          <span class="font-mono font-semibold text-base-content">{elem(@acq_controller, 1)}</span>
          of acquisition
          <button
            type="button"
            phx-click="select_module"
            phx-value-module={elem(@acq_controller, 0).name}
            class="cursor-pointer font-semibold text-ink hover:underline"
          >
            {Util.display_name(elem(@acq_controller, 0).name)}
          </button>
        </p>
        <%!-- the module's roles in SECoP systems, each followed by the
             systems containing that one, outermost last, to any depth:
             "flow of x_system [X:0]" / "↳ which is flow_x of setup [Setup:0]" --%>
        <section
          :if={@module_bindings != []}
          id="system-membership"
          class="sc-dev-block sc-well mt-2.5 rounded-field border px-3 py-2 text-xs text-muted"
          aria-labelledby="system-membership-title"
        >
          <h3
            id="system-membership-title"
            class="mb-1 flex items-center gap-1 text-[11px] font-semibold tracking-wider uppercase"
          >
            <.icon name="hero-squares-2x2-micro" class="size-3.5" />
            {if length(@module_bindings) == 1, do: "System role", else: "System roles"}
          </h3>
          <ul class="flex flex-col gap-1.5">
            <li
              :for={binding <- @module_bindings}
              id={"system-membership-" <> binding.local_name}
              class="flex flex-col gap-0.5"
              title={binding.description}
            >
              <div class="flex flex-wrap items-center gap-x-1.5 gap-y-0.5">
                <span class="font-mono font-semibold text-base-content">{binding.role}</span>
                of <span class="font-semibold text-base-content">{binding.local_name}</span>
                <.system_ref
                  system={binding.system}
                  version={binding.version}
                  schemata={@schemata}
                />
              </div>
              <div
                :for={{parent, depth} <- Enum.with_index(binding.parents, 1)}
                class="flex flex-wrap items-center gap-x-1.5 gap-y-0.5"
                style={"padding-left: #{min(depth, 6) * 0.75}rem"}
              >
                <span aria-hidden="true">↳</span>
                which is <span class="font-mono font-semibold text-base-content">{parent.role}</span>
                of <span class="font-semibold text-base-content">{parent.local_name}</span>
                <.system_ref system={parent.system} version={parent.version} schemata={@schemata} />
              </div>
            </li>
          </ul>
        </section>
      </header>

      <section :if={@acq_channels != []} id="acq-channel-links" aria-label="Acquisition channels">
        <h3 class="mb-1 text-[11px] font-semibold tracking-wider text-muted uppercase">
          Channels <span class="font-normal">· {length(@acq_channels)}</span>
        </h3>
        <div class="flex flex-wrap gap-1.5">
          <%= for {role, name, channel} <- @acq_channels do %>
            <button
              :if={channel}
              type="button"
              phx-click="select_module"
              phx-value-module={name}
              class="inline-flex items-baseline gap-1.5 rounded border border-line px-2 py-0.5 text-xs transition-colors hover:bg-base-200"
            >
              <span class="font-mono font-semibold">{role}</span>
              <span class="text-muted">{Util.display_name(name)}</span>
            </button>
            <span
              :if={!channel}
              class="inline-flex items-baseline gap-1.5 rounded border border-dashed border-line px-2 py-0.5 text-xs text-muted"
              title="Not a module of this node"
            >
              <span class="font-mono font-semibold">{role}</span>
              <span class="line-through">{name}</span>
            </span>
          <% end %>
        </div>
      </section>

      <section aria-label="Plot">
        <div class="mb-1.5 flex items-center gap-2 text-[11px] text-muted">
          <span class="font-semibold tracking-wider uppercase">Plot</span>
          <span class="font-mono">
            {if @plot_parameter, do: @plot_parameter.name, else: "main value"}
          </span>
          <button
            :if={@plot_parameter}
            type="button"
            phx-click="plot_parameter"
            phx-value-param=""
            class="inline-flex items-center gap-0.5 rounded px-1 hover:bg-base-300"
            title="Back to the module's main value"
          >
            <.icon name="hero-x-mark-micro" class="size-3.5" /> main value
          </button>
        </div>
        <%= if @plot_parameter || @has_value || @acquisition_source do %>
          <.live_component
            module={HistoryDB}
            id={@plot_id}
            secop_obj={@plot_obj}
            plot_spec={@plot_spec}
            plot_mode={@mode}
            acquisition_source={@acquisition_source}
            activity_source={@activity_source}
            range_slider={@range_slider}
            height={@chart_height}
            class=""
          />
        <% else %>
          <div class="rounded-box border border-dashed border-line px-3 py-6 text-center text-muted">
            No main value to plot for this module. Pick a parameter below and use its
            <.icon name="hero-chart-bar-micro" class="size-4" /> button to plot it.
          </div>
        <% end %>
      </section>

      <section
        :if={@quick_commands != []}
        id="quick-commands"
        aria-label="Quick commands"
      >
        <h3 class="mb-1.5 text-[11px] font-semibold tracking-wider text-muted uppercase">
          Commands <span class="font-normal">· {length(@quick_commands)}</span>
        </h3>
        <div class="flex flex-wrap items-center gap-1.5">
          <.live_component
            :for={command <- @quick_commands}
            module={CommandDisplay}
            id={"inspector_bar:" <> @node_id_str <> ":" <> @module.name <> ":" <> command.name}
            class=""
            host={@node.host}
            port={@node.port}
            location="inspector_bar"
            module_name={@module.name}
            command={command}
            variant={:button}
            id_str={"inspector_bar:" <> @node_id_str <> ":" <> @module.name <> ":" <> command.name}
          />
        </div>
      </section>

      <section :for={{group, params} <- @param_groups} aria-label="Parameters" class="sc-param-group">
        <h3 class="mb-1.5 text-[11px] font-semibold tracking-wider text-muted uppercase">
          {if group, do: Util.display_name(group), else: "Parameters"}
          <span class="sc-dev-inline font-normal">· {length(params)}</span>
        </h3>
        <%= if @mode == :live do %>
          <.live_component
            :for={parameter <- params}
            module={DashParameter}
            id={"dash_parameter:" <> @node_id_str <> ":" <> @module.name <> ":" <> parameter.name}
            host={@node.host}
            port={@node.port}
            node_id_str={@node_id_str}
            module_name={@module.name}
            parameter={parameter}
            plotted={@plot_param == parameter.name}
            advanced={advanced_parameter?(parameter)}
          />
        <% else %>
          <.history_parameter
            :for={parameter <- params}
            parameter={parameter}
            plotted={@plot_param == parameter.name}
            advanced={advanced_parameter?(parameter)}
          />
        <% end %>
      </section>

      <div :if={@advanced_param_count > 0} class="sc-std-only">
        <button
          type="button"
          phx-click={JS.dispatch("phx:toggle-dev")}
          class="inline-flex w-full cursor-pointer items-center justify-center gap-1.5 rounded-field border border-dashed border-line bg-base-200/50 px-3 py-1.5 text-xs text-muted transition-colors hover:border-primary/50 hover:bg-base-200 hover:text-base-content"
        >
          <.icon name="hero-adjustments-horizontal-micro" class="size-3.5" />
          <span>
            {@advanced_param_count} {if @advanced_param_count == 1,
              do: "advanced parameter",
              else: "advanced parameters"} hidden · Show in Advanced mode
          </span>
        </button>
      </div>

      <section :for={{group, commands} <- @command_groups} aria-label="Commands">
        <h3 class="mb-1 text-[11px] font-semibold tracking-wider text-muted uppercase">
          {if group, do: "Commands · " <> Util.display_name(group), else: "Commands"}
          <span class="font-normal">· {length(commands)}</span>
        </h3>
        <%= if @mode == :live do %>
          <.live_component
            :for={command <- commands}
            module={CommandDisplay}
            id={"inspector:" <> @node_id_str <> ":" <> @module.name <> ":" <> command.name}
            class=""
            host={@node.host}
            port={@node.port}
            location="inspector"
            module_name={@module.name}
            command={command}
            variant={:row}
            id_str={"inspector:" <> @node_id_str <> ":" <> @module.name <> ":" <> command.name}
          />
        <% else %>
          <div :for={command <- commands} class="border-t border-line py-2 first:border-t-0">
            <div class="font-mono text-[13px] font-semibold">{command.name}</div>
            <div :if={command.description} class="text-xs text-muted">
              {command.description}
            </div>
            <div :if={command.datainfo["argument"]} class="font-mono text-xs text-muted">
              argument: {ValueFormat.type_label(command.datainfo["argument"])}
            </div>
          </div>
        <% end %>
      </section>

      <section aria-label="Module properties" class="sc-dev-block border-t border-line/70 pt-3">
        <h3 class="mb-1.5 text-[11px] font-semibold tracking-wider text-muted uppercase">
          Module properties
        </h3>
        <dl class="text-xs">
          <.property prop_key="interface classes" value_class="font-mono text-xs">
            {Enum.join(@module.interface_classes || [], ", ")}
          </.property>
          <.property :if={@origin} prop_key="proxy of">
            <span id="proxy-origin">
              <.link
                :if={is_map(@origin_node)}
                id="proxy-origin-link"
                patch={~p"/dashboard?#{[node: node_id_str(@origin_node), module: @origin.module]}"}
                class="link font-semibold"
              >
                {@origin.module} on {@origin.equipment_id}
              </.link>
              <span :if={!is_map(@origin_node)}>
                <span class="font-semibold">{@origin.module}</span> on {@origin.equipment_id}
              </span>
              <span :if={@origin_node == :none} id="proxy-origin-disconnected" class="text-muted">
                · not connected
              </span>
            </span>
          </.property>
          <.property :if={@module.group} prop_key="group">{@module.group}</.property>
          <.property :if={@module.visibility} prop_key="visibility">{@module.visibility}</.property>
          <.property :if={@module.meaning} prop_key="meaning" value_class="font-mono text-xs">
            {Util.short_inspect(@module.meaning)}
          </.property>
          <.custom_properties properties={@module.custom_properties} except={[:_implementation_url]} />
        </dl>
        <details :if={@module_json} class="mt-2 rounded border border-line">
          <summary class="cursor-pointer px-2 py-1 text-xs text-muted hover:bg-base-200">
            Description JSON
          </summary>
          <pre class="max-h-96 overflow-auto border-t border-line bg-base-200 p-2 font-mono text-xs">{@module_json}</pre>
        </details>
      </section>
    </div>
    """
  end

  attr :parameter, :map, required: true
  attr :plotted, :boolean, default: false
  attr :advanced, :boolean, default: false

  # Parameter row in the data browser: metadata only, no live value.
  defp history_parameter(assigns) do
    datainfo = assigns.parameter.datainfo

    enum_members =
      case datainfo do
        %{"type" => "enum", "members" => members} -> Enum.sort_by(members, &elem(&1, 1))
        _ -> []
      end

    assigns =
      assigns
      |> assign(:type_label, ValueFormat.type_label(datainfo))
      |> assign(:limits, ValueFormat.limits(datainfo))
      |> assign(:unit, ValueFormat.unit(datainfo))
      |> assign(:enum_members, enum_members)

    ~H"""
    <div
      class={[
        "border-t border-line/70 py-2.5 first:border-t-0",
        @advanced && "sc-dev-block"
      ]}
      id={"param-row-" <> @parameter.name}
    >
      <div class="flex items-baseline gap-2">
        <span class="min-w-0 flex-1 font-mono text-[13px] font-semibold break-all">
          {@parameter.name}
        </span>
        <span class="sc-dev-inline font-mono text-xs text-muted">{@type_label}</span>
        <span :if={@unit != ""} class="font-mono text-xs text-muted">[{@unit}]</span>
        <span
          class="sc-dev-inline rounded border border-line px-1 font-mono text-[10px] text-muted"
          title={if @parameter.readonly, do: "Read only", else: "Can be read and set"}
        >
          {if @parameter.readonly, do: "r", else: "r/w"}
        </span>
        <button
          type="button"
          phx-click="plot_parameter"
          phx-value-param={@parameter.name}
          class={[
            "cursor-pointer rounded p-0.5 transition-colors hover:bg-base-300",
            if(@plotted, do: "text-ink", else: "text-muted")
          ]}
          aria-label={"Plot history of #{@parameter.name}"}
          title="Plot history"
        >
          <.icon name="hero-chart-bar-micro" class="size-4" />
        </button>
      </div>
      <div :if={@parameter.description} class="mt-0.5 text-xs text-muted">
        {@parameter.description}
      </div>
      <div :if={@limits} class="font-mono text-xs text-muted">allowed {@limits}</div>
      <div :if={@enum_members != []} class="mt-1 flex flex-wrap gap-1">
        <span
          :for={{name, code} <- @enum_members}
          class={["rounded border px-1.5 font-mono text-[11px]", ValueFormat.enum_class(code)]}
        >
          {name} <span class="opacity-70">{code}</span>
        </span>
      </div>
    </div>
    """
  end

  # ---------------------------------------------------------------------------
  # Resizable side panel
  # ---------------------------------------------------------------------------

  attr :id, :string, required: true
  slot :inner_block, required: true

  @doc """
  Sticky panel on the right that scrolls on its own. Its width lives in the
  CSS variable `--inspector-w`, set by the ResizablePanel hook on the drag
  handle and remembered in the browser.
  """
  def inspector_panel(assigns) do
    ~H"""
    <aside
      id={@id}
      class="sc-panel-elevated flex max-h-[calc(100vh-5.5rem)] w-full shrink-0 scroll-mt-[calc(var(--app-bar-h,3.25rem)+1rem)] overflow-hidden rounded-box border lg:sticky lg:top-[calc(var(--app-bar-h,3.25rem)+1rem)] lg:w-(--inspector-w) lg:max-w-[calc(100vw-18rem)] xl:max-w-[calc(100vw-34rem)]"
      aria-label="Selected module"
    >
      <div
        id={@id <> "-handle"}
        phx-hook="ResizablePanel"
        phx-update="ignore"
        role="separator"
        aria-orientation="vertical"
        aria-label="Drag to resize the module panel, double-click to reset"
        tabindex="0"
        class="hidden w-2.5 shrink-0 cursor-col-resize touch-none items-center justify-center border-r border-line bg-base-200/80 transition-colors hover:bg-base-300 xl:flex"
      >
        <span class="h-10 w-0.5 rounded-full bg-muted/50"></span>
      </div>
      <div class="min-w-0 flex-1 overflow-y-auto p-4">
        {render_slot(@inner_block)}
      </div>
    </aside>
    """
  end

  # value, target and status first, then the rest in description order
  defp sort_parameters(parameters) do
    order = %{"value" => 0, "target" => 1, "status" => 2}
    Enum.sort_by(parameters, fn p -> Map.get(order, p.name, 3) end)
  end

  # stop and go first, then the rest in description order
  defp sort_commands(commands) do
    order = %{"stop" => 0, "go" => 1}
    Enum.sort_by(commands, fn c -> Map.get(order, c.name, 2) end)
  end

  # a matched system role's custom plot replaces the module plot (never a
  # parameter's own plot), for a module with a `value`: the plot's table and
  # export use `value`
  defp plot_spec(module, nil, matches) do
    if Module.get_parameter(module, "value"),
      do: Systems.plot(Map.get(matches, module.name))
  end

  defp plot_spec(_module, _plot_parameter, _matches), do: nil

  # The connected node a proxy's origin names: its summary when exactly one
  # has the equipment id, `:none` when none has, `nil` when several have (the
  # origin can't be told apart) or no node list was given. The list keeps
  # nodes that lost their connection, which don't count.
  defp origin_node(%{equipment_id: equipment_id}, %{} = nodes) do
    connected =
      Enum.filter(Map.values(nodes), fn node ->
        node[:equipment_id] == equipment_id and node[:state] == :initialized
      end)

    case connected do
      [node] -> node
      [] -> :none
      _ -> nil
    end
  end

  defp origin_node(_origin, _nodes), do: nil

  defp acq_channels(module, modules) do
    if Acquisition.controller?(module), do: Acquisition.channels(module, modules), else: []
  end
end
