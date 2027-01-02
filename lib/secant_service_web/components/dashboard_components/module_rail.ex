defmodule SecantServiceWeb.DashboardComponents.ModuleRail do
  @moduledoc "List of a node's modules, grouped, with their status (live and historical)."
  use Phoenix.Component

  alias SecantService.Acquisition
  alias SecantService.SecNodes.Module
  alias SecantService.Util
  alias SecantServiceWeb.Components.ModuleIndicator

  import SecantServiceWeb.CoreComponents, only: [icon: 1]
  import SecantServiceWeb.DashboardComponents

  attr :node, :map, required: true
  attr :selected, :string, default: nil
  attr :mode, :atom, default: :live
  attr :node_state, :atom, default: :initialized

  attr :status_map, :map, default: %{}, doc: "module name → status, live"
  attr :card_statuses, :map, default: %{}, doc: "module name → processed status report, live"
  attr :layout, :map, default: nil, doc: "precomputed per-node rail layout, optional"
  attr :class, :any, default: nil

  def module_rail(assigns) do
    node = assigns.node
    {acquisition, groups} = rail_layout(node, assigns.layout)
    ctx = rail_context(assigns, node, acquisition)
    {group_rows, folded} = build_rail_groups(groups, ctx)

    assigns =
      assigns
      |> assign(:group_rows, group_rows)
      |> assign(:folded, Enum.reverse(folded))
      |> assign(:folded_count, length(folded))

    ~H"""
    <aside
      id="module-rail"
      class={[
        "w-full sc-panel p-2 max-lg:columns-2 max-lg:gap-x-4 sm:max-lg:columns-3 lg:sticky lg:top-[calc(var(--app-bar-h,3.25rem)+1rem)] lg:z-[1] lg:max-h-[calc(100vh-5.5rem)] lg:w-60 lg:shrink-0 lg:overflow-y-auto",
        @class
      ]}
      aria-label="Modules"
    >
      <div class="px-1.5 pt-1 pb-1 sc-label [column-span:all]">
        Modules · {length(@node.modules)}
      </div>
      <%!-- finds by name and group; in the browser alone, and kept over updates --%>
      <div
        :if={length(@node.modules) > 5}
        id={"module-filter-#{@node.uuid}"}
        phx-hook=".ModuleFilter"
        phx-update="ignore"
        data-folded={Enum.join(@folded, " ")}
        class="px-0.5 [column-span:all]"
      >
        <label class="input input-sm w-full border-line">
          <.icon name="hero-magnifying-glass-micro" class="size-4 text-muted" />
          <input
            type="search"
            id="module-search"
            placeholder="Find a module"
            aria-label="Find a module"
            autocomplete="off"
          />
        </label>
        <p hidden role="status" class="px-1.5 pt-2 text-sm text-muted">No module of that name</p>
      </div>
      <script :type={Phoenix.LiveView.ColocatedHook} name=".ModuleFilter">
        export default {
          mounted() {
            const rail = this.el.closest("aside");
            const input = this.el.querySelector("input");
            const none = this.el.querySelector("[role=status]");
            const advanced = () => document.documentElement.dataset.advanced === "on";
            // through LiveView, so that an update of the list keeps it
            const show = (el, shown) => {
              if (shown !== el.hidden) return;
              if (shown) this.js().removeAttribute(el, "hidden");
              else this.js().setAttribute(el, "hidden", "");
            };
            input.addEventListener("input", () => {
              this.filter();
            });
            this.filter = () => {
              const words = input.value.toLowerCase().replaceAll("_", " ").trim();
              // what is folded is up to the styles alone then
              if (!words) {
                this.clear();
                none.hidden = true;
                return;
              }
              let found = false;
              for (const group of rail.querySelectorAll("[data-module-group]")) {
                let any = false;
                for (const module of group.querySelectorAll("[data-module-label]")) {
                  const shown = module.dataset.moduleLabel.includes(words);
                  show(module, shown);
                  // folded ones are found with the advanced details only
                  any ||= shown && (advanced() || !module.classList.contains("sc-adv"));
                }
                show(group, any);
                found ||= any;
              }
              none.hidden = found;
            };
            // the rows of the next node can be the same elements
            this.clear = () =>
              rail
                .querySelectorAll("[data-module-group], [data-module-label]")
                .forEach((el) => show(el, true));
            window.addEventListener("secant:view-choice", this.filter);
          },
          // `data-folded` changed: a module that has an alarm now is shown
          updated() {
            this.filter();
          },
          destroyed() {
            window.removeEventListener("secant:view-choice", this.filter);
            this.clear();
          }
        }
      </script>
      <div
        :for={{group_key, label, all_folded?, rows} <- @group_rows}
        :key={group_key}
        data-module-group
        class={[
          "mt-2 [&[hidden]]:hidden",
          all_folded? && "sc-adv"
        ]}
      >
        <div :if={label} class="break-after-avoid px-1.5 pb-1 text-xs text-muted">{label}</div>
        <button
          :for={row <- rows}
          :key={row.key}
          type="button"
          id={"rail-" <> row.module_name}
          data-module-label={row.search_label}
          phx-click="select_module"
          phx-value-module={row.module_name}
          aria-current={if(row.selected, do: "true")}
          class={[
            "flex min-h-8 w-full [&[hidden]]:hidden cursor-pointer break-inside-avoid items-center gap-2 rounded-md px-2 py-1 text-left transition-colors",
            row.folded && "sc-adv",
            if(row.selected,
              do: "bg-primary/10 font-semibold",
              else: "hover:bg-base-200"
            )
          ]}
        >
          <%= if row.mode == :live do %>
            <ModuleIndicator.rail_indicator
              id={"module_indicator:" <> row.node_id_str <> ":" <> row.module_name}
              status_value={row.status_value}
              node_state={row.node_state}
              module_name={row.module_name}
              has_status={row.has_status}
            />
          <% else %>
            <span class="min-w-0 flex-1 truncate">{row.display_name}</span>
            <span class="sc-adv shrink-0 font-mono text-xs text-muted">
              {class_label(row.highest_if_class)}
            </span>
          <% end %>
        </button>
      </div>
      <.folded_note id="rail-folded" count={@folded_count} what="module" />
    </aside>
    """
  end

  defp rail_layout(_node, %{rail_acquisition: acquisition, rail_groups: groups}),
    do: {acquisition, groups}

  defp rail_layout(node, _layout) do
    acquisition =
      for module <- node.modules,
          Acquisition.controller?(module),
          into: Acquisition.channel_names(node.modules),
          do: module.name

    groups =
      for {label, modules} <- group_modules(node.modules) do
        {label, Enum.map(modules, &rail_entry(label, &1))}
      end

    {acquisition, groups}
  end

  defp rail_entry(label, module) do
    %{
      module: module,
      has_status: Module.has_status?(module),
      search_label: "#{label} #{module.name}" |> String.replace("_", " ") |> String.downcase()
    }
  end

  defp rail_context(assigns, node, acquisition) do
    %{
      acquisition: acquisition,
      node_id_str: node_id_str(node),
      uuid: node.uuid,
      status_map: assigns.status_map,
      card_statuses: assigns.card_statuses,
      selected: assigns.selected,
      mode: assigns.mode,
      node_state: assigns.node_state
    }
  end

  defp build_rail_groups(groups, ctx) do
    Enum.map_reduce(groups, [], fn {label, entries}, folded_acc ->
      {rows, folded_acc} = Enum.map_reduce(entries, folded_acc, &build_rail_row(&1, &2, ctx))
      all_folded? = Enum.all?(rows, & &1.folded)
      {{ctx.uuid <> ":" <> (label || ""), label, all_folded?, rows}, folded_acc}
    end)
  end

  defp build_rail_row(entry, acc, ctx) do
    name = entry.module.name

    is_folded =
      not MapSet.member?(ctx.acquisition, name) and
        folded?(entry.module, ctx.status_map[name], name == ctx.selected)

    row = %{
      key: "#{ctx.uuid}:#{name}",
      module_name: name,
      display_name: Util.display_name(name),
      highest_if_class: entry.module.highest_interface_class,
      has_status: entry.has_status,
      search_label: entry.search_label,
      folded: is_folded,
      selected: name == ctx.selected,
      mode: ctx.mode,
      node_state: ctx.node_state,
      node_id_str: ctx.node_id_str,
      status_value: if(ctx.mode == :live, do: Map.get(ctx.card_statuses, name))
    }

    {row, if(is_folded, do: [name | acc], else: acc)}
  end
end
