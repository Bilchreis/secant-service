defmodule SecantServiceWeb.DashboardComponents.NodeHeader do
  @moduledoc """
  Header of a node: name, description, connection state (live and
  historical), and the banner shown while its values are not live.
  """
  use Phoenix.Component
  use SecantServiceWeb, :verified_routes

  alias SecantService.Util

  import SecantServiceWeb.CoreComponents
  import SecantServiceWeb.SECoPComponents
  import SecantServiceWeb.DashboardComponents
  import SecantServiceWeb.DashboardComponents.SystemLinks
  import SecantServiceWeb.Components.LocalTime

  attr :node, :map, required: true
  attr :systems_tree, :list, default: [], doc: "`SecantService.Systems.tree/1` of the node"
  attr :view_paths, :map, default: %{}, doc: "local system name → path of its system view"

  attr :view_nodes, :map,
    default: %{},
    doc: "local system name → number of nodes, for a path to a distributed system"

  attr :distributed, :list,
    default: [],
    doc:
      "the distributed systems the node contributes to, `[%{root:, path:}]`, path nil without a view"

  attr :schemata, :map, default: nil, doc: "the node's resolved schemata, nil while loading"
  attr :state_map, :map, default: nil, doc: "live connection state; nil in the data browser"
  attr :status_counts, :list, default: []
  attr :heading, :string, default: "h2", doc: "h1 on a page without another title"
  slot :extra, doc: "beside the name"
  slot :actions

  def node_header(assigns) do
    assigns = assign(assigns, :cfg_links, source_links(assigns.node, :_cfg_url))

    ~H"""
    <section id="node-header" class="flex flex-col gap-3">
      <div class="flex flex-wrap items-start justify-between gap-x-8 gap-y-3">
        <%!-- a fixed basis, not the text's width: a long description wraps inside
             this block instead of pushing the buttons onto a row of their own --%>
        <div class="min-w-0 max-w-[48rem] flex-[1_1_20rem]">
          <div class="flex flex-wrap items-center gap-x-3 gap-y-1.5">
            <.dynamic_tag tag_name={@heading} class="sc-title">
              {Util.display_name(@node.equipment_id)}
            </.dynamic_tag>
            <span class="sc-adv"><.check_badge check_result={@node.check_result} /></span>
            {render_slot(@extra)}
          </div>
          <p
            :if={@node.description}
            class="mt-1 whitespace-pre-line break-words text-muted"
            phx-no-format
          >{compact_text(@node.description)}</p>
          <div
            :if={@status_counts != []}
            class="mt-2 flex flex-wrap gap-x-4 gap-y-1 text-sm font-medium"
            id="status-summary"
          >
            <span :for={{label, class} <- @status_counts} class="inline-flex items-center gap-1.5">
              <span class={["size-2 rounded-full", class]}></span>{label}
            </span>
          </div>
        </div>
        <div class="flex flex-wrap items-center gap-2">
          <.system_views_button
            tree={@systems_tree}
            view_paths={@view_paths}
            distributed={@distributed}
          />
          <button
            :if={@state_map}
            type="button"
            id="live-updates-toggle"
            phx-click="toggle-conn-state"
            disabled={@state_map.state != :initialized}
            data-confirm={
              @state_map.active &&
                "Pause this node? Live updates and recording stop for every viewer until someone resumes."
            }
            aria-pressed={to_string(@state_map.active)}
            class="btn btn-sm gap-2 sc-btn"
            title={
              if @state_map.active,
                do: "Pause live updates and recording of this node, for every viewer",
                else: "Resume live updates and recording of this node"
            }
          >
            <span class={[
              "relative inline-block h-3.5 w-6 rounded-full transition-colors",
              if(@state_map.active, do: "bg-st-idle-fill", else: "bg-st-off")
            ]}>
              <span class={[
                "absolute top-0.5 size-2.5 rounded-full bg-base-100 transition-all",
                if(@state_map.active, do: "right-0.5", else: "left-0.5")
              ]}></span>
            </span>
            {if @state_map.active, do: "Live & recording", else: "Paused, not recording"}
          </button>
          {render_slot(@actions)}
          <a
            id="nexus-export"
            href={~p"/export/node/#{@node.uuid}"}
            download
            class="btn btn-sm sc-btn"
            title="Download everything recorded for this node as a NeXus (HDF5) file"
          >
            <.icon name="hero-arrow-down-tray-micro" class="size-4" />
            <%!-- the purple of the NeXus logo; lightened on dark for contrast --%>
            <span class="font-semibold text-[#7a1192] dark:text-[#cf9be3]">NeXus</span>
          </a>
          <a
            :if={@node.ophyd_class || @node.describe_message_raw || @node.describe_message}
            id="ophyd-class"
            href={~p"/export/node/#{@node.uuid}/ophyd"}
            download
            class="btn btn-sm sc-btn sc-adv"
            title="Download an ophyd-async device class for this node as a Python file. Takes a moment."
          >
            <.icon name="hero-arrow-down-tray-micro" class="size-4" /> ophyd class
          </a>
        </div>
      </div>

      <%!-- what only developers and sample environment staff need of it --%>
      <div class="sc-adv">
        <div class="sc-panel flex flex-wrap gap-x-10 gap-y-3 px-4 py-3" id="node-facts">
          <dl class="grid grid-cols-[auto_auto] gap-x-3 gap-y-0.5 text-xs">
            <dt class="text-muted">Address</dt>
            <dd class="font-mono">{node_id_str(@node)}</dd>
            <dt class="text-muted">UUID</dt>
            <dd>
              <button
                type="button"
                class="tooltip cursor-pointer font-mono hover:underline"
                id={"uuid-" <> to_string(@node.uuid)}
                phx-hook="CopyToClipboard"
                data-copy={@node.uuid}
                data-tip={@node.uuid}
                title="Click to copy"
                aria-label={"Copy UUID #{@node.uuid}"}
              >
                {String.slice(to_string(@node.uuid), 0, 8)}…
              </button>
            </dd>
            <dt :if={@cfg_links != []} class="text-muted">Config files</dt>
            <dd :if={@cfg_links != []} id="cfg-urls" class="flex max-w-[18rem] flex-col font-mono">
              <span
                :for={{link, i} <- Enum.with_index(@cfg_links)}
                class="flex min-w-0 items-center gap-1.5"
              >
                <.external_link
                  id={"cfg-url-#{i}"}
                  href={link.url}
                  title={"A cfg file the node was started with: " <> link.url}
                  class="min-w-0 [&>span]:truncate"
                >
                  {url_file_name(link.url)}
                </.external_link>
                <.source_state state={link.state} />
              </span>
            </dd>
          </dl>
          <dl class="grid grid-cols-[auto_auto] gap-x-3 gap-y-0.5 text-xs">
            <dt :if={@node.firmware} class="text-muted">Firmware</dt>
            <dd :if={@node.firmware}>{@node.firmware}</dd>
            <dt :if={@node.implementor} class="text-muted">Implementor</dt>
            <dd :if={@node.implementor} id="node-implementor">{@node.implementor}</dd>
            <dt :if={@node.secop_version} class="text-muted">SECoP</dt>
            <dd :if={@node.secop_version}>{@node.secop_version}</dd>
            <dt class="text-muted">{if @state_map, do: "Connected", else: "Started"}</dt>
            <dd class="tabular-nums">
              <.local_time id="node-started" at={@node.inserted_at} />
            </dd>
          </dl>
          <.node_systems
            tree={@systems_tree}
            schemata={@schemata}
            view_paths={@view_paths}
            view_nodes={@view_nodes}
            repositories={SecantService.Schemata.urls(@node)}
          />
        </div>
      </div>
    </section>
    """
  end

  attr :conn_state, :atom, required: true
  attr :error, :string, default: nil, doc: "what a node that does not answer properly said"
  slot :action

  @doc "Warns that the values on screen are not live."
  def stale_banner(assigns) do
    ~H"""
    <div
      :if={@conn_state != :initialized}
      id="stale-banner"
      role="alert"
      class={[
        "flex items-center gap-2.5 rounded-box border px-4 py-2.5 text-sm",
        if(@conn_state == :paused,
          do: "border-st-busy/50 bg-st-busy/10",
          else: "border-st-error/50 bg-st-error/10"
        )
      ]}
    >
      <.icon
        name={if(@conn_state == :paused, do: "hero-pause-circle", else: "hero-signal-slash")}
        class={
          if(@conn_state == :paused,
            do: "size-5 shrink-0 text-st-busy",
            else: "size-5 shrink-0 text-st-error"
          )
        }
      />
      <%= if @conn_state == :paused do %>
        <span>
          <strong>Paused: not updating, not recording.</strong>
          Values below are the last received. Nothing is recorded until someone resumes the node.
        </span>
      <% else %>
        <span>
          <strong>{stale_reason(@conn_state)}</strong>
          <span :if={@conn_state == :could_not_initialize} id="handshake-error">
            {if @error,
              do: "It sent an error: #{@error}.",
              else: "It accepts the connection, but sends no description."} It is asked again until it answers. Nothing is recorded until then.
          </span>
          Values below are the last received before the connection was lost and may be stale.
        </span>
      <% end %>
      <span :if={@action != []} class="ml-auto shrink-0">{render_slot(@action)}</span>
    </div>
    """
  end

  defp stale_reason(state) when state in [:connecting, :connected],
    do: "Reconnecting to the node."

  defp stale_reason(:could_not_initialize), do: "The node does not answer properly."
  defp stale_reason(_state), do: "Node disconnected."

  # descriptions often contain blank lines; keep line breaks, drop the gaps
  defp compact_text(text) do
    text
    |> String.trim()
    |> String.replace(~r/\n\s*\n+/, "\n")
  end
end
