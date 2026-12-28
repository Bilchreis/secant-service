defmodule SecantServiceWeb.DashboardComponents.ModuleRail do
  @moduledoc "List of a node's modules, grouped, with their status (live and historical)."
  use Phoenix.Component

  alias SecantService.SecNodes.Module
  alias SecantService.Util
  alias SecantServiceWeb.Components.ModuleIndicator

  import SecantServiceWeb.DashboardComponents

  attr :node, :map, required: true
  attr :selected, :string, default: nil
  attr :mode, :atom, default: :live
  attr :node_state, :atom, default: :initialized

  attr :class, :any, default: nil

  def module_rail(assigns) do
    assigns =
      assigns
      |> assign(:groups, group_modules(assigns.node.modules))
      |> assign(:node_id_str, node_id_str(assigns.node))

    ~H"""
    <aside
      id="module-rail"
      class={[
        "sc-surface w-full rounded-box border p-2.5 max-lg:columns-2 max-lg:gap-x-4 sm:max-lg:columns-3 lg:sticky lg:top-[calc(var(--app-bar-h,3.25rem)+1rem)] lg:z-[1] lg:max-h-[calc(100vh-5.5rem)] lg:w-60 lg:shrink-0 lg:overflow-y-auto",
        @class
      ]}
      aria-label="Modules"
    >
      <div class="flex items-center justify-between border-b border-line/70 px-1.5 pb-2 text-[11px] font-semibold tracking-wider text-muted uppercase [column-span:all]">
        <span>Modules</span>
        <span class="rounded-full bg-base-200 px-1.5 py-px font-mono text-[10px] font-medium tabular-nums">
          {length(@node.modules)}
        </span>
      </div>
      <div :for={{label, modules} <- @groups} class="mt-2.5">
        <div
          :if={label}
          class="break-after-avoid px-1.5 pb-1 text-[11px] font-semibold tracking-wide text-muted/85"
        >
          {label}
        </div>
        <button
          :for={module <- modules}
          type="button"
          id={"rail-" <> module.name}
          phx-click="select_module"
          phx-value-module={module.name}
          aria-current={if(module.name == @selected, do: "true")}
          class={[
            "relative flex min-h-8 w-full cursor-pointer break-inside-avoid items-center gap-2 rounded-field px-2 py-1 text-left transition-all",
            if(module.name == @selected,
              do: "bg-primary/10 font-semibold text-base-content ring-1 ring-primary/25",
              else: "text-base-content/85 hover:bg-base-200/80 hover:text-base-content"
            )
          ]}
        >
          <span
            :if={module.name == @selected}
            aria-hidden="true"
            class="absolute inset-y-1.5 left-0 w-0.5 rounded-r-full bg-primary"
          ></span>
          <%= if @mode == :live do %>
            <.live_component
              module={ModuleIndicator}
              id={"module_indicator:" <> @node_id_str <> ":" <> module.name}
              host={@node.host}
              port={@node.port}
              module_name={module.name}
              highest_if_class={module.highest_interface_class}
              status_param={Module.get_parameter(module, "status")}
              node_state={@node_state}
              indicator_select={:outer}
            />
          <% else %>
            <span class="min-w-0 flex-1 truncate">{Util.display_name(module.name)}</span>
            <span class="sc-dev-inline shrink-0 font-mono text-[10px] text-muted">
              {class_label(module.highest_interface_class)}
            </span>
          <% end %>
        </button>
      </div>
    </aside>
    """
  end
end
