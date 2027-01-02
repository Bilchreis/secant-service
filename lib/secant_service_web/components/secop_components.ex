defmodule SecantServiceWeb.SECoPComponents do
  @moduledoc """
  Small building blocks shared by the live dashboard and the data browser:
  status colours, the SECoP conformance badge, property lists and the
  connect-node form.
  """
  use Phoenix.Component

  alias SecantService.Util
  import SecantServiceWeb.CoreComponents
  alias Phoenix.LiveView.JS

  @doc "Background class for a SECoP status range (see `SecantService.StatusCode.range/1`)."
  def status_to_color(status) do
    case status do
      :disabled -> "bg-st-off"
      :idle -> "bg-st-idle-fill"
      :warning -> "bg-st-warn"
      :busy -> "bg-st-busy-fill"
      :error -> "bg-st-error"
      _ -> "bg-st-off"
    end
  end

  @doc "Text class for a SECoP status range."
  def status_to_text(status) do
    case status do
      :disabled -> "text-st-off"
      :idle -> "text-st-idle"
      :warning -> "text-st-warn"
      :busy -> "text-st-busy"
      :error -> "text-st-error"
      _ -> "text-st-off"
    end
  end

  @doc "Dot class for a node connection state."
  def node_state_dot(state, active) do
    case {state, active} do
      {:initialized, true} -> "bg-st-idle-fill"
      {:initialized, _} -> "bg-st-busy-fill"
      {:connected, _} -> "bg-st-busy-fill"
      {:disconnected, _} -> "bg-st-error"
      _ -> "bg-st-off"
    end
  end

  def node_state_label(state, active) do
    case {state, active} do
      {:initialized, true} -> "connected, live updates on"
      {:initialized, _} -> "connected, live updates paused"
      {:connected, _} -> "connecting, waiting for description"
      {:disconnected, _} -> "disconnected"
      _ -> to_string(state)
    end
  end

  @doc "The connection state of a node in a word or two."
  def node_state_word(:initialized, true), do: "Live"
  def node_state_word(:initialized, _), do: "Paused, not recording"
  def node_state_word(:disconnected, _), do: "Offline"
  def node_state_word(:could_not_initialize, _), do: "Not answering"
  def node_state_word(_state, _), do: "Connecting…"

  defp severity_rank(severity) do
    case severity do
      "FATAL" -> 5
      "CATASTROPHIC" -> 4
      "ERROR" -> 3
      "WARNING" -> 2
      "HINT" -> 1
      "PASS" -> 0
      _ -> 5
    end
  end

  defp severity_class(severity) when severity in ["FATAL", "CATASTROPHIC", "ERROR"],
    do: "border-st-error text-st-error"

  defp severity_class("WARNING"), do: "border-st-warn text-st-warn"
  defp severity_class("HINT"), do: "border-line text-muted"
  defp severity_class(_), do: "border-st-idle text-st-idle"

  attr :check_result, :map, required: true
  attr :id, :string, default: "secop-check"

  @doc "SECoP conformance-check badge with the full result list in a dropdown."
  # A node stored moments ago: its check runs in the background
  def check_badge(%{check_result: nil} = assigns) do
    ~H"""
    <span
      id={@id}
      title="The node's self-description is being checked against the SECoP standard"
      class="inline-flex h-6 items-center gap-1.5 rounded-full border border-line px-2.5 text-xs font-medium text-muted"
    >
      <span class="loading loading-spinner size-2.5"></span> Checking SECoP conformance…
    </span>
    """
  end

  def check_badge(assigns) do
    result_list = Map.get(assigns.check_result || %{}, "result", [])

    severity_counts =
      result_list
      |> Enum.frequencies_by(& &1["severity"])
      |> Enum.sort_by(fn {severity, _count} -> severity_rank(severity) end, :desc)

    worst =
      case severity_counts do
        [] -> "PASS"
        [{severity, _} | _] -> severity
      end

    summary =
      case severity_counts do
        [] ->
          "SECoP check passed"

        counts ->
          "SECoP check: " <>
            Enum.map_join(counts, " · ", fn {s, c} -> "#{c} #{String.downcase(s)}" end)
      end

    assigns =
      assigns
      |> assign(:result_list, result_list)
      |> assign(:worst, worst)
      |> assign(:summary, summary)

    ~H"""
    <div class="dropdown">
      <button
        id={@id}
        type="button"
        tabindex="0"
        title="Conformance of the node's self-description to the SECoP standard (not a hardware status)"
        class="inline-flex h-6 items-center gap-1.5 rounded-full border border-line px-2.5 text-xs font-medium text-muted transition-colors hover:bg-base-300"
      >
        <span class={["size-1.5 rounded-full border-2", severity_class(@worst)]}></span>
        {@summary}
      </button>
      <div
        tabindex="0"
        class="dropdown-content z-40 mt-2 max-h-96 w-[44rem] max-w-[85vw] overflow-y-auto sc-panel p-3 shadow-xl"
      >
        <div class="mb-2 text-xs text-muted">
          Checked against SECoP v{@check_result["version"]}
        </div>
        <ul :if={@result_list != []} class="flex flex-col gap-1 text-sm">
          <li
            :for={diag <- @result_list}
            class={["rounded-md border-l-4 bg-base-200 px-2 py-1", severity_class(diag["severity"])]}
          >
            <span class="mr-1 font-mono text-xs">{diag["severity"]}</span>
            <span class="text-base-content">{diag["text"]}</span>
          </li>
        </ul>
        <div :if={@result_list == []} class="text-sm">No issues found.</div>
      </div>
    </div>
    """
  end

  attr :prop_key, :string, required: true
  attr :class, :any, default: nil
  attr :key_class, :any, default: nil
  attr :value_class, :any, default: nil
  slot :inner_block, required: true

  @doc "One key/value row of a property list (`<dl>`)."
  def property(assigns) do
    ~H"""
    <div class={["flex justify-between gap-4 border-t border-line py-1.5 first:border-t-0", @class]}>
      <dt class={["shrink-0 text-muted", @key_class]}>{@prop_key}</dt>
      <dd class={["min-w-0 text-right break-words", @value_class]}>{render_slot(@inner_block)}</dd>
    </div>
    """
  end

  @doc """
  Renders custom (`_`-prefixed) properties as property rows; an http(s) URL
  is a link. `except` names properties shown elsewhere.
  """
  attr :properties, :map, default: %{}
  attr :except, :list, default: [], doc: "property names (atoms) to leave out"

  def custom_properties(assigns) do
    assigns =
      assign(
        assigns,
        :properties,
        Map.drop(
          assigns.properties || %{},
          assigns.except ++ Enum.map(assigns.except, &to_string/1)
        )
      )

    ~H"""
    <.property
      :for={{name, value} <- @properties}
      prop_key={String.replace_prefix(to_string(name), "_", "")}
      value_class="font-mono text-xs"
    >
      <.external_link :if={Util.http_url?(value)} href={value} class="break-all">
        {Util.short_inspect(value)}
      </.external_link>
      <span :if={!Util.http_url?(value)}>{Util.short_inspect(value)}</span>
    </.property>
    """
  end

  @doc """
  The source links in the custom property `name` of a node or module, as
  nodebook declares them (`_cfg_url`, `_implementation_url`): a
  `{"url": _, "state": _}` object, a list of them (a node started with
  several cfg files), or, from nodebook before the state, a bare URL. Each
  becomes `%{url: _, state: _}` with the state `"clean"`, `"dirty"`,
  `"unpushed"` or nil when unknown. Only http(s) URLs are kept. Stored
  properties have string keys, live ones atom keys.
  """
  @spec source_links(map(), atom()) :: [%{url: String.t(), state: String.t() | nil}]
  def source_links(%{custom_properties: %{} = properties}, name) when is_atom(name) do
    (Map.get(properties, name) || Map.get(properties, Atom.to_string(name)))
    |> List.wrap()
    |> Enum.map(&source_link/1)
    |> Enum.filter(&Util.http_url?(&1.url))
  end

  def source_links(_, _name), do: []

  @source_states ["clean", "dirty", "unpushed"]

  defp source_link(%{} = link) do
    state = link["state"] || link[:state]
    %{url: link["url"] || link[:url], state: if(state in @source_states, do: state)}
  end

  defp source_link(url), do: %{url: url, state: nil}

  attr :state, :string, default: nil

  @doc "Marks a source link whose file is not the one the node runs, or not on the remote yet."
  def source_state(%{state: "dirty"} = assigns) do
    ~H"""
    <span
      class="badge badge-warning badge-soft badge-xs shrink-0 font-sans"
      title="The running file has uncommitted changes: the link shows its last commit"
    >
      dirty
    </span>
    """
  end

  def source_state(%{state: "unpushed"} = assigns) do
    ~H"""
    <span
      class="badge badge-info badge-soft badge-xs shrink-0 font-sans"
      title="The file's last commit is not pushed yet: the link opens once it is"
    >
      unpushed
    </span>
    """
  end

  def source_state(assigns), do: ~H""

  @doc "The file a source URL points at, e.g. `sim_gas_dosing_cfg.py` (without `#L39`)."
  @spec url_file_name(String.t()) :: String.t()
  def url_file_name(url) when is_binary(url) do
    case URI.parse(url).path do
      path when is_binary(path) and path != "" -> path |> Path.basename() |> URI.decode()
      _ -> url
    end
  end

  attr :href, :string, required: true
  attr :id, :string, default: nil
  attr :class, :any, default: nil
  attr :title, :string, default: nil
  slot :inner_block, required: true

  @doc """
  A link that opens a page outside the app in a new tab: led by the GitHub or
  GitLab logo for a file there, else followed by an arrow.
  """
  def external_link(assigns) do
    assigns = assign(assigns, :forge, forge(assigns.href))

    ~H"""
    <a
      id={@id}
      href={@href}
      target="_blank"
      rel="noopener noreferrer"
      title={@title || @href}
      class={["link link-hover inline-flex items-baseline gap-1", @class]}
    >
      <.forge_logo :if={@forge} forge={@forge} />
      <span class="min-w-0">{render_slot(@inner_block)}</span>
      <.icon
        :if={!@forge}
        name="hero-arrow-top-right-on-square-micro"
        class="size-3 shrink-0 self-center opacity-60"
      />
    </a>
    """
  end

  # GitLab instances have their own hosts, but all their pages are under `/-/`
  defp forge(url) do
    case URI.parse(url) do
      %URI{host: "github.com"} -> :github
      %URI{path: "/" <> _ = path} -> if String.contains?(path, "/-/"), do: :gitlab
      _ -> nil
    end
  end

  attr :forge, :atom, required: true

  # the marks of simple-icons (CC0); GitLab's in its orange, GitHub's in the text colour
  defp forge_logo(%{forge: :github} = assigns) do
    ~H"""
    <svg
      viewBox="0 0 24 24"
      class="size-3.5 shrink-0 self-center fill-current"
      role="img"
      aria-label="GitHub"
    >
      <path d="M12 .297c-6.63 0-12 5.373-12 12 0 5.303 3.438 9.8 8.205 11.385.6.113.82-.258.82-.577 0-.285-.01-1.04-.015-2.04-3.338.724-4.042-1.61-4.042-1.61C4.422 18.07 3.633 17.7 3.633 17.7c-1.087-.744.084-.729.084-.729 1.205.084 1.838 1.236 1.838 1.236 1.07 1.835 2.809 1.305 3.495.998.108-.776.417-1.305.76-1.605-2.665-.3-5.466-1.332-5.466-5.93 0-1.31.465-2.38 1.235-3.22-.135-.303-.54-1.523.105-3.176 0 0 1.005-.322 3.3 1.23.96-.267 1.98-.399 3-.405 1.02.006 2.04.138 3 .405 2.28-1.552 3.285-1.23 3.285-1.23.645 1.653.24 2.873.12 3.176.765.84 1.23 1.91 1.23 3.22 0 4.61-2.805 5.625-5.475 5.92.42.36.81 1.096.81 2.22 0 1.606-.015 2.896-.015 3.286 0 .315.21.69.825.57C20.565 22.092 24 17.592 24 12.297c0-6.627-5.373-12-12-12" />
    </svg>
    """
  end

  defp forge_logo(%{forge: :gitlab} = assigns) do
    ~H"""
    <svg
      viewBox="0 0 24 24"
      class="size-3.5 shrink-0 self-center fill-[#fc6d26]"
      role="img"
      aria-label="GitLab"
    >
      <path d="m23.6004 9.5927-.0337-.0862L20.3.9814a.851.851 0 0 0-.3362-.405.8748.8748 0 0 0-.9997.0539.8748.8748 0 0 0-.29.4399l-2.2055 6.748H7.5375l-2.2057-6.748a.8573.8573 0 0 0-.29-.4412.8748.8748 0 0 0-.9997-.0537.8585.8585 0 0 0-.3362.4049L.4332 9.5015l-.0325.0862a6.0657 6.0657 0 0 0 2.0119 7.0105l.0113.0087.03.0213 4.976 3.7264 2.462 1.8633 1.4995 1.1321a1.0085 1.0085 0 0 0 1.2197 0l1.4995-1.1321 2.4619-1.8633 5.006-3.7489.0125-.01a6.0682 6.0682 0 0 0 2.0094-7.003z" />
    </svg>
    """
  end

  attr :id, :string, required: true
  attr :module, :map, required: true
  attr :compact, :boolean, default: false, doc: "an icon with a tooltip instead of the word"

  @doc """
  Marks a proxy module (one with `SecantService.SecNodes.Module.origin/1`);
  renders nothing for others. `compact` shows an icon with the origin in a
  tooltip, for card headers where the module name needs the room. The
  tooltip wraps at `--tip-max` (default 20rem), which a card that clips its
  overflow sets to the room it has.
  """
  def proxy_badge(assigns) do
    assigns =
      assigns
      |> assign(:origin, SecantService.SecNodes.Module.origin(assigns.module))
      |> then(&assign(&1, :tip, &1.origin && proxy_tip(&1.origin)))

    ~H"""
    <span
      :if={@origin && @compact}
      id={@id}
      class="tooltip tooltip-left shrink-0 text-muted before:max-w-[var(--tip-max,20rem)]"
      data-tip={@tip}
      aria-label={@tip}
    >
      <.icon name="hero-arrows-right-left-micro" class="size-3.5" />
    </span>
    <span
      :if={@origin && !@compact}
      id={@id}
      class="badge badge-outline badge-xs shrink-0 font-mono text-muted"
      title={@tip}
    >
      proxy
    </span>
    """
  end

  defp proxy_tip(origin), do: "Proxy of " <> origin.module <> " on " <> origin.equipment_id

  attr :id, :string, default: "connect-node", doc: "prefix for the ids, unique per instance"
  attr :in_modal, :boolean, default: false, doc: "whether rendered inside a modal dialog"
  attr :on_cancel, JS, default: %JS{}
  attr :error, :string, default: nil, doc: "why the last attempt failed"
  attr :connecting, :string, default: nil, doc: "the address being connected to"
  attr :input, :map, default: %{}, doc: "the host and port last submitted, kept after an error"

  def connect_node(assigns) do
    ~H"""
    <div class={if(@in_modal, do: "", else: "sc-panel p-5")}>
      <h3 :if={not @in_modal} class="text-base font-semibold">Connect to a SEC node</h3>
      <p class={["text-muted", if(@in_modal, do: "text-sm", else: "mt-1")]}>
        Nodes on the local network are found automatically. Enter host and port to connect to any other node.
      </p>

      <form
        phx-submit="connect-node"
        id={@id <> "-form"}
        class="mt-4 flex flex-wrap items-end gap-3"
      >
        <label class="flex flex-col gap-1">
          <span class="text-xs text-muted">Host</span>
          <input
            type="text"
            id={@id <> "-host"}
            name="host"
            value={@input["host"]}
            placeholder="localhost"
            required
            class="input input-sm w-56 font-mono"
          />
        </label>
        <label class="flex flex-col gap-1">
          <span class="text-xs text-muted">Port</span>
          <input
            type="number"
            id={@id <> "-port"}
            name="port"
            value={@input["port"]}
            placeholder="10767"
            required
            min="1"
            max="65535"
            class="input input-sm w-28 font-mono"
          />
        </label>
        <button
          :if={@in_modal}
          type="button"
          phx-click={@on_cancel |> JS.dispatch("myapp:close-modal")}
          class="btn btn-sm btn-ghost"
        >
          Cancel
        </button>
        <button type="submit" class="btn btn-sm btn-primary" disabled={@connecting != nil}>
          <%= if @connecting do %>
            <span class="loading loading-spinner loading-xs"></span> Connecting…
          <% else %>
            <.icon name="hero-link-micro" class="size-4" /> Connect
          <% end %>
        </button>
      </form>
      <p :if={@connecting} id={@id <> "-pending"} class="mt-3 text-sm text-muted">
        Connecting to <span class="font-mono">{@connecting}</span>…
      </p>
      <p
        :if={@error}
        id={@id <> "-error"}
        role="alert"
        class="mt-3 flex items-center gap-2 text-sm text-st-error"
      >
        <.icon name="hero-exclamation-triangle-micro" class="size-4 shrink-0" /> {@error}
      </p>
    </div>
    """
  end
end
