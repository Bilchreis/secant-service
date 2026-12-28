defmodule SecantServiceWeb.DashboardComponents.SystemLinks do
  @moduledoc """
  The SECoP systems of a node (RFC-104): a system reference linked to its
  schema definition (`SecantService.Schemata`), and the node's systems and
  schema repositories for the node header.
  """
  use Phoenix.Component

  alias Phoenix.LiveView.JS
  alias SecantService.Schemata

  import SecantServiceWeb.CoreComponents

  attr :system, :string, required: true
  attr :version, :integer, required: true
  attr :schemata, :map, default: nil, doc: "the node's resolved schemata, nil while loading"
  attr :link, :boolean, default: true, doc: "false for a plain badge, e.g. inside a `<summary>`"

  @doc "A system reference `Name:version`, linked to its definition when it is known."
  def system_ref(assigns) do
    assigns =
      assign(
        assigns,
        :definition,
        Schemata.definition(assigns.schemata, assigns.system, assigns.version)
      )

    ~H"""
    <%= if @link and @definition do %>
      <a
        href={@definition.url}
        target="_blank"
        rel="noopener noreferrer"
        class="inline-flex items-center gap-0.5 rounded bg-base-300 px-1.5 py-px font-mono text-[11px] text-base-content transition-colors hover:bg-primary/15 hover:text-primary"
        title={"Schema of " <> @system <> " in " <> @definition.repository}
      >
        {@system}:{@version}<.icon
          name="hero-arrow-top-right-on-square-micro"
          class="size-3 opacity-60"
        /><span class="sr-only"> (schema, opens in a new tab)</span>
      </a>
    <% else %>
      <span
        class={[
          "rounded bg-base-300 px-1.5 py-px font-mono text-[11px]",
          if(@definition, do: "text-base-content", else: "text-muted")
        ]}
        title={unlinked_title(@link, @definition, @schemata)}
      >
        {@system}:{@version}
      </span>
    <% end %>
    """
  end

  attr :tree, :list, required: true, doc: "`SecantService.Systems.tree/1` of the node"
  attr :schemata, :map, default: nil
  attr :repositories, :list, default: [], doc: "the node's `schemata` URLs"

  attr :view_paths, :map,
    default: %{},
    doc: "local system name → path of its system view, for the systems that have one"

  attr :view_nodes, :map,
    default: %{},
    doc: "local system name → number of nodes, for a path to a distributed system"

  @doc """
  The node's systems: the top level ones in a line, opening to the whole
  structure with roles, subsystems and modules; then its schema repositories.
  """
  def node_systems(assigns) do
    assigns =
      assigns
      |> assign(:count, count(assigns.tree))
      |> assign(:repository_list, repositories(assigns.schemata, assigns.repositories))

    ~H"""
    <div
      :if={@tree != [] or @repository_list != []}
      id="node-systems"
      class="sc-advanced flex basis-full flex-col gap-1.5 border-t border-line pt-2.5 text-xs"
    >
      <%!-- `open` is the viewer's: patches (schemata arriving, a check
           result) must not close it --%>
      <details
        :if={@tree != []}
        id="node-systems-tree"
        class="group"
        phx-mounted={JS.ignore_attributes(["open"])}
      >
        <summary class="flex cursor-pointer list-none flex-wrap items-center gap-x-2 gap-y-1 [&::-webkit-details-marker]:hidden">
          <span class="inline-flex w-[5.5rem] shrink-0 items-center gap-1 text-[11px] font-semibold tracking-wider text-muted uppercase">
            <.icon
              name="hero-chevron-right-micro"
              class="size-3.5 transition-transform group-open:rotate-90"
            /> Systems
          </span>
          <%!-- a click on the summary toggles, so no links here: the tree
               below has the schema and view links, and
               `system_views_button/1` opens the top level views --%>
          <span
            :for={system <- @tree}
            id={"system-top-" <> system.local_name}
            class="inline-flex items-center gap-1.5"
            title={system.description}
          >
            <span class="font-semibold">{system.local_name}</span>
            <.system_ref
              system={system.system}
              version={system.version}
              schemata={@schemata}
              link={false}
            />
          </span>
          <span :if={@count > length(@tree)} class="text-muted">
            + {@count - length(@tree)} {if @count - length(@tree) == 1,
              do: "subsystem",
              else: "subsystems"}
          </span>
        </summary>
        <ul class="mt-2 ml-[6rem] flex flex-col gap-1.5">
          <.system_node
            :for={system <- @tree}
            system={system}
            schemata={@schemata}
            view_paths={@view_paths}
            view_nodes={@view_nodes}
          />
        </ul>
      </details>

      <div
        :if={@repository_list != []}
        id="node-schemata"
        class="flex flex-wrap items-center gap-x-2 gap-y-1"
      >
        <span class="w-[5.5rem] shrink-0 pl-[1.125rem] text-[11px] font-semibold tracking-wider text-muted uppercase">
          Schemata
        </span>
        <%= for {repository, index} <- Enum.with_index(@repository_list) do %>
          <span :if={index > 0} class="text-muted">·</span>
          <a
            href={repository.link}
            target="_blank"
            rel="noopener noreferrer"
            class={[
              "inline-flex items-center gap-0.5 hover:underline",
              repository.ok? == false && "text-muted line-through decoration-st-error/60"
            ]}
            title={repository_title(repository)}
          >
            {repository.label}<.icon
              name="hero-arrow-top-right-on-square-micro"
              class="size-3 opacity-60"
            /><span class="sr-only"> (opens in a new tab)</span>
          </a>
          <span :if={repository.ok? == false} class="text-st-error/80">(not loaded)</span>
        <% end %>
        <%!-- the background job has not stored them yet --%>
        <span
          :if={@schemata == nil}
          id="schemata-loading"
          class="inline-flex items-center gap-1 text-muted"
        >
          <.icon name="hero-arrow-path-micro" class="size-3 animate-spin" /> looking up schemas…
        </span>
      </div>
    </div>
    """
  end

  attr :tree, :list, required: true, doc: "`SecantService.Systems.tree/1` of the node"

  attr :view_paths, :map,
    default: %{},
    doc: "local system name → path of its system view, for the systems that have one"

  attr :distributed, :list,
    default: [],
    doc:
      "the distributed systems the node contributes to, `[%{root:, nodes:, path:}]`, path nil without a view"

  @doc """
  The way from the node to its system views, in parts. For the systems of its
  own a button to the view of the one top level system that has one, or a
  menu of the top level systems when several do; and a button for each
  system the node shares with others, named after its root, to the whole of
  it. Nothing when none has a view; the views of subsystems are linked in
  the tree of `node_systems/1`.
  """
  def system_views_button(assigns) do
    shared = Enum.map(assigns.distributed, & &1.root)
    own = Enum.reject(assigns.tree, &(&1.local_name in shared))

    assigns =
      assigns
      |> assign(:tree, own)
      |> assign(:viewable, Enum.filter(own, &is_map_key(assigns.view_paths, &1.local_name)))

    ~H"""
    <.views_button tree={@tree} viewable={@viewable} view_paths={@view_paths} />
    <.link
      :for={system <- @distributed}
      :if={system.path}
      id={"open-distributed-system-" <> system.root}
      navigate={system.path}
      class="btn btn-sm btn-primary btn-outline max-w-full"
      title={"Open #{system.root} with all its nodes"}
      data-distributed={system.root}
    >
      <.system_icon nodes={system.nodes} />
      <span class="truncate font-mono">{system.root}</span>
    </.link>
    """
  end

  attr :tree, :list, required: true
  attr :viewable, :list, required: true
  attr :view_paths, :map, required: true

  defp views_button(%{viewable: []} = assigns), do: ~H""

  defp views_button(%{viewable: [system]} = assigns) do
    assigns = assign(assigns, :system, system)

    ~H"""
    <.link
      id="open-system-view"
      navigate={@view_paths[@system.local_name]}
      class="btn btn-sm btn-primary"
      title={"Open the system view of " <> @system.local_name}
    >
      <.icon name="hero-squares-2x2-micro" class="size-4" /> System view
    </.link>
    """
  end

  defp views_button(assigns) do
    ~H"""
    <div id="system-views-menu" class="dropdown">
      <div tabindex="0" role="button" aria-haspopup="menu" class="btn btn-sm btn-primary">
        <.icon name="hero-squares-2x2-micro" class="size-4" /> System views
        <span class="font-normal opacity-75">{length(@viewable)}</span>
        <.icon name="hero-chevron-down-micro" class="size-4" />
      </div>
      <ul
        tabindex="-1"
        role="menu"
        class="menu dropdown-content menu-sm z-40 mt-2 max-h-[60vh] w-max max-w-[min(18rem,calc(100vw-4rem))] min-w-[min(16rem,calc(100vw-4rem))] flex-nowrap overflow-y-auto rounded-box border border-line bg-base-100 p-2 shadow-xl"
      >
        <%!-- the menu opens to the right of the button, and the button is at
             least the width of the action row from the header's edge: capped
             to that, so it stays on screen; a long entry wraps instead --%>
        <li role="none" class="menu-title text-[11px] tracking-wider uppercase">
          Open system view
        </li>
        <li :for={system <- @tree} role="none">
          <%= if is_map_key(@view_paths, system.local_name) do %>
            <.link
              id={"open-system-view-" <> system.local_name}
              role="menuitem"
              navigate={@view_paths[system.local_name]}
              class="flex flex-wrap justify-between gap-x-6 gap-y-0.5"
              title={system.description}
            >
              <span class="min-w-0 font-mono font-semibold break-all">{system.local_name}</span>
              <span class="min-w-0 rounded bg-base-300 px-1.5 py-px font-mono text-[11px] break-all">
                {system.system}:{system.version}
              </span>
            </.link>
          <% else %>
            <span
              id={"open-system-view-" <> system.local_name}
              role="menuitem"
              aria-disabled="true"
              class="menu-disabled flex flex-wrap justify-between gap-x-6 gap-y-0.5 text-muted"
            >
              <span class="min-w-0 font-mono break-all">{system.local_name}</span>
              <span class="text-[11px]">no view</span>
            </span>
          <% end %>
        </li>
      </ul>
    </div>
    """
  end

  attr :system, :map, required: true
  attr :role, :string, default: nil
  attr :schemata, :map, default: nil
  attr :view_paths, :map, default: %{}
  attr :view_nodes, :map, default: %{}

  defp system_node(assigns) do
    ~H"""
    <%!-- each system is expanded once (`Systems.tree/1`), so the id of
         an expanded one is unique; a repeat has none --%>
    <li id={if(!@system.repeat?, do: "system-tree-" <> @system.local_name)}>
      <div class="flex flex-wrap items-center gap-x-1.5 gap-y-0.5">
        <span :if={@role} class="font-mono text-muted">{@role}</span>
        <span :if={@role} class="text-muted" aria-hidden="true">→</span>
        <span class="font-semibold">{@system.local_name}</span>
        <.system_ref system={@system.system} version={@system.version} schemata={@schemata} />
        <.view_link
          :if={!@system.repeat? and Map.has_key?(@view_paths, @system.local_name)}
          id={"system-view-link-" <> @system.local_name}
          path={@view_paths[@system.local_name]}
          nodes={@view_nodes[@system.local_name]}
        />
        <span :if={@system.repeat?} class="text-muted italic">(shown above)</span>
        <span :if={@system.description && !@system.repeat?} class="truncate text-muted">
          {@system.description}
        </span>
      </div>
      <ul
        :if={@system.modules != [] or @system.subsystems != []}
        class="mt-1 ml-1.5 flex flex-col gap-1 border-l border-line pl-3"
      >
        <li :for={{role, module} <- @system.modules} class="flex items-center gap-1.5">
          <span class="font-mono text-muted">{role}</span>
          <span class="text-muted" aria-hidden="true">→</span>
          <button
            type="button"
            phx-click="select_module"
            phx-value-module={module}
            class="font-mono hover:text-primary hover:underline"
            title="Show the module"
          >
            {module}
          </button>
        </li>
        <.system_node
          :for={{role, subsystem} <- @system.subsystems}
          system={subsystem}
          role={role}
          schemata={@schemata}
          view_paths={@view_paths}
          view_nodes={@view_nodes}
        />
      </ul>
    </li>
    """
  end

  attr :id, :string, required: true
  attr :path, :string, required: true
  attr :nodes, :integer, default: nil

  defp view_link(assigns) do
    ~H"""
    <.link
      navigate={@path}
      id={@id}
      class="inline-flex items-center gap-0.5 rounded border border-primary/40 px-1.5 py-px text-[11px] text-primary transition-colors hover:bg-primary/10"
      title="Open the system view"
    >
      <.system_icon nodes={@nodes} class="size-3" /> view
    </.link>
    """
  end

  defp unlinked_title(false, _definition, _schemata), do: nil
  defp unlinked_title(true, _definition, nil), do: nil
  defp unlinked_title(true, _definition, %{repositories: []}), do: nil
  defp unlinked_title(true, _definition, _schemata), do: "Not found in the node's schemata"

  # the systems in the tree, each once (repeats are not counted)
  defp count(tree) do
    Enum.reduce(tree, 0, fn
      %{repeat?: true}, acc -> acc
      system, acc -> acc + 1 + count(Enum.map(system.subsystems, &elem(&1, 1)))
    end)
  end

  # resolved repositories once loaded, else the bare URLs
  defp repositories(%{repositories: [_ | _] = repositories}, _urls) do
    Enum.map(repositories, &Map.put(&1, :label, &1.name || file_name(&1.url)))
  end

  defp repositories(_schemata, urls) do
    Enum.map(urls, &%{url: &1, link: &1, ok?: nil, label: file_name(&1)})
  end

  defp repository_title(%{ok?: false, url: url}), do: url <> " (could not be loaded)"
  defp repository_title(%{url: url}), do: url

  defp file_name(url) do
    uri = URI.parse(url)

    case uri.path && Path.basename(uri.path) do
      name when name in [nil, "", "/"] -> uri.host || url
      name -> name
    end
  end
end
