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
  attr :class, :any, default: nil

  def module_rail(assigns) do
    # these are always on screen, as an acquisition's card and its tiles
    acquisition =
      for module <- assigns.node.modules,
          Acquisition.controller?(module),
          into: Acquisition.channel_names(assigns.node.modules),
          do: module.name

    assigns =
      assigns
      |> assign(:groups, group_modules(assigns.node.modules))
      |> assign(
        :folded,
        for(
          module <- assigns.node.modules,
          not MapSet.member?(acquisition, module.name),
          folded?(module, assigns.status_map[module.name], module.name == assigns.selected),
          into: MapSet.new(),
          do: module.name
        )
      )
      |> assign(:node_id_str, node_id_str(assigns.node))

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
        :for={{label, modules} <- @groups}
        data-module-group
        class={[
          "mt-2 [&[hidden]]:hidden",
          Enum.all?(modules, &MapSet.member?(@folded, &1.name)) && "sc-adv"
        ]}
      >
        <div :if={label} class="break-after-avoid px-1.5 pb-1 text-xs text-muted">{label}</div>
        <button
          :for={module <- modules}
          type="button"
          id={"rail-" <> module.name}
          data-module-label={
            "#{label} #{module.name}" |> String.replace("_", " ") |> String.downcase()
          }
          phx-click="select_module"
          phx-value-module={module.name}
          aria-current={if(module.name == @selected, do: "true")}
          class={[
            "flex min-h-8 w-full [&[hidden]]:hidden cursor-pointer break-inside-avoid items-center gap-2 rounded-md px-2 py-1 text-left transition-colors",
            MapSet.member?(@folded, module.name) && "sc-adv",
            if(module.name == @selected,
              do: "bg-primary/10 font-semibold",
              else: "hover:bg-base-200"
            )
          ]}
        >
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
            <span class="sc-adv shrink-0 font-mono text-xs text-muted">
              {class_label(module.highest_interface_class)}
            </span>
          <% end %>
        </button>
      </div>
      <.folded_note id="rail-folded" count={MapSet.size(@folded)} what="module" />
    </aside>
    """
  end
end
