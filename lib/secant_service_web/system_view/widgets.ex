defmodule SecantServiceWeb.SystemView.Widgets do
  @moduledoc """
  Widgets for the bodies of system views (`SecantServiceWeb.SystemView`).

  Every widget takes the body's `sys` assign (a
  `SecantServiceWeb.SystemView.Context`) and addresses what it shows:

    * value, status and writing widgets name a `role` (a role path), a
      `param` the view declares for it and optionally a member `path`
      (`"valves.v3"`, `"composition.2"`);
    * `sv_command` names a `role` and a `command` the view declares;
    * `sv_plot` names only a `role`.

  They read from `sys.values`, so one body renders live and recorded state
  alike. Anything that does not resolve (an absent optional role, a
  parameter the view does not declare, a path that does not fit the value)
  is shown as missing and never fails the view. Text from the node is always
  rendered as text.

  Writing widgets send `sv_write` (and `sv_validate` while typing) and
  `sv_command` to the page, which checks and sends them (see
  `SecantServiceWeb.SystemsLive.Show`). They are disabled in a historical
  view, while the node is disconnected and for read-only parameters.

  A DOM id is built from `sys.location`, the role, the parameter and the
  path; show one target twice by giving the second a `key`.

  A value update changes `sys`, and so re-renders every widget of the body;
  each widget re-sends only what changed for it (see `derive/2`), so an
  update of one value costs a few bytes on the wire however large the view.
  """
  use Phoenix.Component

  import SecantServiceWeb.CoreComponents, only: [icon: 1]

  alias SecantService.PlotDB
  alias SecantService.SecNodes.Module
  alias SecantService.ValuePath
  alias SecantServiceWeb.ValueFormat

  ## Reading

  @doc """
  What a widget shows for `role`, `param` and `path`:

    * `{:ok, value, datainfo}` for a value (the member's, along `path`);
    * `{:error, class, message}` for an error the node reported;
    * `{:none, datainfo}` when the parameter has no value yet;
    * `:missing` when the role, parameter or path does not resolve.
  """
  def lookup(sys, role, param, path \\ nil) do
    with true <- param in Map.get(sys.reads, role, []),
         %{datainfo: datainfo} <- parameter(sys, role, param) do
      case Map.get(sys.values, {role, param}) do
        %{error_report: [cls, msg | _]} ->
          {:error, node_text(cls), node_text(msg)}

        %{data_report: [value, _qualifiers]} ->
          case ValuePath.get(value, datainfo, path) do
            {:ok, member, info} -> {:ok, member, info}
            :error -> :missing
          end

        _none ->
          case ValuePath.info(datainfo, path) do
            {:ok, info} -> {:none, info}
            :error -> :missing
          end
      end
    else
      _ -> :missing
    end
  end

  @doc """
  Whether `role` resolved to a module on this node. An optional role of a
  device that is not there does not resolve; leave its part of a synoptic
  view out with `:if={present?(@sys, "ftir.concentration")}` (an absent
  role's widgets would show it as missing). A role path names a module, so
  for a subsystem name one of its module roles.
  """
  def present?(sys, role), do: Map.has_key?(sys.modules, role)

  @doc "The parameter `param` of the module in `role`, or nil."
  def parameter(sys, role, param) do
    case Map.get(sys.modules, role) do
      nil -> nil
      module -> Module.get_parameter(module, param)
    end
  end

  @doc "The command `name` of the module in `role` when the view declares it, or nil."
  def command(sys, role, name) do
    with true <- name in Map.get(sys.commands, role, []),
         %{commands: commands} when is_list(commands) <- Map.get(sys.modules, role) do
      Enum.find(commands, &(&1.name == name))
    else
      _ -> nil
    end
  end

  @doc "Whether a write of `role`/`param` can be sent from this page now."
  def writable?(sys, role, param) do
    sys.mode == :live and sys.writable? and
      match?(%{readonly: false}, parameter(sys, role, param)) and
      param in Map.get(sys.reads, role, [])
  end

  @doc "The key of a write target in `sys.writes` and `sys.drafts`."
  def target(role, param, path), do: {role, param, path || ""}

  @doc "The key of a command in `sys.writes` and `sys.drafts`."
  def command_target(role, command), do: {:cmd, role, command}

  @doc "A DOM id for a widget, unique per location, target and `key`."
  def dom_id(sys, parts, key \\ nil) do
    encoded = Enum.map_join(parts, "-", &Base.encode16(to_string(&1 || ""), case: :lower))
    suffix = if key, do: "-k" <> Base.encode16(to_string(key), case: :lower), else: ""
    sys.location <> "-" <> encoded <> suffix
  end

  @doc """
  Assigns what `fun` computes from a widget's assigns (a map of assign
  names to values). When only `sys` changed since the last render, `fun` is
  also applied to the previous `sys`, which LiveView keeps in `__changed__`,
  and the values that came out equal are not marked changed, so the widget
  re-sends only what changed. A widget's template must then read `sys` only
  through these values.
  """
  def derive(assigns, fun) do
    new = fun.(assigns)

    old =
      case assigns do
        %{__changed__: %{sys: %{} = old_sys} = changed} when map_size(changed) == 1 ->
          fun.(%{assigns | sys: old_sys})

        _ ->
          %{}
      end

    Enum.reduce(new, assigns, fn {key, value}, acc ->
      case old do
        %{^key => ^value} -> Map.put(acc, key, value)
        _ -> assign(acc, key, value)
      end
    end)
  end

  ## Values

  attr :sys, :map, required: true
  attr :role, :string, required: true
  attr :param, :string, required: true
  attr :path, :string, default: nil
  attr :key, :string, default: nil
  attr :class, :any, default: nil

  @doc "A value with its unit, an error the node reported, or `—` before the first value."
  def sv_value(assigns) do
    assigns =
      derive(assigns, fn a ->
        %{
          shown: lookup(a.sys, a.role, a.param, a.path),
          id: dom_id(a.sys, [:v, a.role, a.param, a.path], a.key)
        }
      end)

    ~H"""
    <span
      id={@id}
      class={["font-mono tabular-nums", state_class(@shown), @class]}
      title={title(@shown)}
    >
      {text(@shown)}
    </span>
    """
  end

  attr :sys, :map, required: true
  attr :role, :string, required: true
  attr :param, :string, default: "status"
  attr :key, :string, default: nil
  attr :class, :any, default: nil

  @doc "A module's status: its state colour and text (`status` must be declared)."
  def sv_status(assigns) do
    assigns =
      derive(assigns, fn a ->
        {color, text} = status_of(a.sys, a.role, a.param)
        %{color: color, text: text, id: dom_id(a.sys, [:s, a.role, a.param], a.key)}
      end)

    ~H"""
    <span id={@id} class={["inline-flex items-center gap-1.5 text-sm", @class]} data-status={@color}>
      <span class={[
        "size-2.5 shrink-0 rounded-full transition-colors",
        SecantServiceWeb.SECoPComponents.status_to_color(@color)
      ]}></span>
      <span class={if(@color == nil, do: "text-muted")}>{@text}</span>
    </span>
    """
  end

  defp status_of(sys, role, param) do
    status = Map.get(sys.values, {role, param})

    cond do
      param not in Map.get(sys.reads, role, []) ->
        {nil, "missing"}

      match?(%{error_report: [_, _ | _]}, status) ->
        [cls, msg | _] = status.error_report
        {:error, node_text(cls) <> ": " <> node_text(msg)}

      match?(%{stat_color: _}, status) ->
        {status.stat_color, node_text(Map.get(status, :stat_string) || "")}

      true ->
        {nil, "—"}
    end
  end

  ## Writing

  attr :sys, :map, required: true
  attr :role, :string, required: true
  attr :param, :string, required: true
  attr :path, :string, default: nil
  attr :key, :string, default: nil
  attr :label, :string, default: "Set"
  attr :class, :any, default: nil

  @doc "A field and Set button that write the parameter or member."
  def sv_input(assigns) do
    assigns =
      derive(assigns, fn a ->
        target = target(a.role, a.param, a.path)

        %{
          shown: lookup(a.sys, a.role, a.param, a.path),
          enabled: writable?(a.sys, a.role, a.param),
          draft: Map.get(a.sys.drafts, target, %{text: nil, error: nil}),
          write: Map.get(a.sys.writes, target),
          id: dom_id(a.sys, [:i, a.role, a.param, a.path], a.key)
        }
      end)

    ~H"""
    <form
      id={@id}
      class={["flex flex-col gap-1", @class]}
      phx-submit="sv_write"
      phx-change="sv_validate"
    >
      <input type="hidden" name="role" value={@role} />
      <input type="hidden" name="param" value={@param} />
      <input type="hidden" name="path" value={@path || ""} />
      <div class="join w-full">
        <input
          type="text"
          name="value"
          id={@id <> "-field"}
          value={@draft.text}
          placeholder={placeholder(@shown)}
          disabled={not @enabled}
          autocomplete="off"
          class={[
            "input input-sm join-item min-w-0 flex-1 font-mono",
            @draft.error && "input-error"
          ]}
        />
        <button
          type="submit"
          id={@id <> "-set"}
          disabled={not @enabled or match?({:pending, _}, @write)}
          class="btn btn-sm btn-primary join-item"
        >
          <span :if={match?({:pending, _}, @write)} class="loading loading-spinner loading-xs"></span>
          {@label}
        </button>
      </div>
      <.feedback id={@id <> "-feedback"} draft={@draft} write={@write} />
    </form>
    """
  end

  attr :sys, :map, required: true
  attr :role, :string, required: true
  attr :param, :string, required: true
  attr :path, :string, default: nil
  attr :key, :string, default: nil
  attr :label, :string, default: nil
  attr :class, :any, default: nil

  @doc "A switch for a bool or a two-member enum; clicking it writes the other state."
  def sv_toggle(assigns) do
    assigns =
      derive(assigns, fn a ->
        shown = lookup(a.sys, a.role, a.param, a.path)
        states = two_states(shown)

        %{
          shown: shown,
          states: states,
          on: on?(shown, states),
          write: Map.get(a.sys.writes, target(a.role, a.param, a.path)),
          enabled:
            states != nil and match?({:ok, _, _}, shown) and writable?(a.sys, a.role, a.param),
          id: dom_id(a.sys, [:t, a.role, a.param, a.path], a.key)
        }
      end)

    # A button, not a checkbox: LiveView sends an element's own value with a
    # click, which for a checkbox is "on" or nothing; this one carries the
    # state to write. It shows the node's state only, never one of its own.
    ~H"""
    <span class={["inline-flex flex-col gap-1", @class]}>
      <span class="inline-flex items-center gap-2">
        <button
          type="button"
          id={@id}
          role="switch"
          aria-checked={to_string(@on)}
          aria-label={@label}
          class="toggle toggle-sm toggle-primary"
          disabled={not @enabled or match?({:pending, _}, @write)}
          phx-click={@enabled && "sv_write"}
          phx-value-role={@role}
          phx-value-param={@param}
          phx-value-path={@path || ""}
          phx-value-value={@states && other_state(@on, @states)}
          value={@states && other_state(@on, @states)}
        ></button>
        <label :if={@label} for={@id} class="cursor-pointer text-sm">{@label}</label>
        <span :if={!@label} class={["text-sm", state_class(@shown)]}>{text(@shown)}</span>
      </span>
      <.feedback id={@id <> "-feedback"} draft={%{error: nil}} write={@write} />
    </span>
    """
  end

  attr :sys, :map, required: true
  attr :role, :string, required: true
  attr :param, :string, required: true
  attr :path, :string, default: nil
  attr :key, :string, default: nil
  attr :class, :any, default: nil

  @doc "A select of an enum's members; choosing one writes it."
  def sv_choice(assigns) do
    assigns =
      derive(assigns, fn a ->
        options = choice_options(a.sys, a.role, a.param, a.path)

        current = current_value(lookup(a.sys, a.role, a.param, a.path))

        %{
          options: options,
          current: current,
          # no member to show as chosen: no value yet, or one the enum lacks
          unknown:
            options != [] and not Enum.any?(options, fn {_name, code} -> code == current end),
          write: Map.get(a.sys.writes, target(a.role, a.param, a.path)),
          enabled: options != [] and writable?(a.sys, a.role, a.param),
          id: dom_id(a.sys, [:c, a.role, a.param, a.path], a.key)
        }
      end)

    ~H"""
    <%!-- its change is the write: never re-sent by LiveView's form recovery
          after a reconnect --%>
    <form
      id={@id}
      class={["flex flex-col gap-1", @class]}
      phx-change="sv_write"
      phx-auto-recover="ignore"
    >
      <input type="hidden" name="role" value={@role} />
      <input type="hidden" name="param" value={@param} />
      <input type="hidden" name="path" value={@path || ""} />
      <select
        name="value"
        id={@id <> "-select"}
        class="select select-sm"
        disabled={not @enabled or match?({:pending, _}, @write)}
      >
        <option :if={@options == []} value="">missing</option>
        <option :if={@unknown} value="" disabled selected>—</option>
        <option :for={{name, code} <- @options} value={code} selected={code == @current}>
          {name}
        </option>
      </select>
      <.feedback id={@id <> "-feedback"} draft={%{error: nil}} write={@write} />
    </form>
    """
  end

  attr :sys, :map, required: true
  attr :role, :string, required: true
  attr :command, :string, required: true
  attr :key, :string, default: nil
  attr :label, :string, default: nil
  attr :class, :any, default: nil

  @doc """
  A button that runs a command the view declares, with a field for its
  argument when it takes one.
  """
  def sv_command(assigns) do
    assigns =
      derive(assigns, fn a ->
        command = command(a.sys, a.role, a.command)
        target = command_target(a.role, a.command)

        %{
          found: command != nil,
          has_arg: command != nil and is_map(command.argument),
          enabled: command != nil and a.sys.mode == :live and a.sys.writable?,
          draft: Map.get(a.sys.drafts, target, %{text: nil, error: nil}),
          write: Map.get(a.sys.writes, target),
          id: dom_id(a.sys, [:x, a.role, a.command], a.key)
        }
      end)

    ~H"""
    <form id={@id} class={["flex flex-col gap-1", @class]} phx-submit="sv_command">
      <input type="hidden" name="role" value={@role} />
      <input type="hidden" name="command" value={@command} />
      <div class="join">
        <input
          :if={@has_arg}
          type="text"
          name="arg"
          id={@id <> "-arg"}
          value={@draft.text}
          placeholder="argument"
          disabled={not @enabled}
          class={["input input-sm join-item min-w-0 font-mono", @draft.error && "input-error"]}
        />
        <button
          type="submit"
          id={@id <> "-run"}
          disabled={not @enabled or (@command != "stop" and match?({:pending, _}, @write))}
          class={[
            "btn btn-sm join-item",
            if(@command == "stop", do: "btn-error btn-outline", else: "btn-neutral btn-outline")
          ]}
        >
          <span :if={match?({:pending, _}, @write)} class="loading loading-spinner loading-xs"></span>
          {@label || if(@found, do: @command, else: "#{@command} (missing)")}
        </button>
      </div>
      <.feedback id={@id <> "-feedback"} draft={@draft} write={@write} />
    </form>
    """
  end

  attr :sys, :map, required: true
  attr :role, :string, required: true
  attr :param, :string, required: true
  attr :path, :string, default: nil, doc: "the member the fields are in; nil: the whole value"
  attr :key, :string, default: nil
  attr :label, :string, default: "Set"
  attr :class, :any, default: nil
  slot :inner_block, required: true, doc: "the layout with the form's `sv_field`s"

  @doc """
  A form that writes several members of one parameter in one change, with
  one Set button: its `sv_field`s, anywhere in its content, are sent
  together. A field left empty keeps the member's current value; the
  members are validated each while typing and, unless they can be sent as
  branches alone, together in the whole value before it is sent (see
  `SecantService.NodeControl.members_payload/3`). For a struct whose
  members are only valid together: a gas composition and its total flow.
  Edits not yet sent do not survive a reconnect: the form shows the node's
  values again.
  """
  def sv_form(assigns) do
    assigns =
      derive(assigns, fn a ->
        target = form_target(a.role, a.param, a.path)

        %{
          enabled: writable?(a.sys, a.role, a.param),
          draft: Map.get(a.sys.drafts, target, %{text: nil, error: nil}),
          write: Map.get(a.sys.writes, target),
          id: dom_id(a.sys, [:f, a.role, a.param, a.path], a.key)
        }
      end)

    ~H"""
    <%!-- not replayed after a reconnect: a replayed select would look like an
          edit of the user's --%>
    <form
      id={@id}
      class={["flex flex-col gap-2", @class]}
      phx-submit="sv_write"
      phx-change="sv_validate"
      phx-auto-recover="ignore"
    >
      <input type="hidden" name="role" value={@role} />
      <input type="hidden" name="param" value={@param} />
      <input type="hidden" name="path" value={@path || ""} />
      {render_slot(@inner_block)}
      <span class="flex flex-col items-end gap-1">
        <button
          type="submit"
          id={@id <> "-set"}
          disabled={not @enabled or match?({:pending, _}, @write)}
          class="btn btn-sm btn-primary"
        >
          <span :if={match?({:pending, _}, @write)} class="loading loading-spinner loading-xs"></span>
          {@label}
        </button>
        <.feedback id={@id <> "-feedback"} draft={@draft} write={@write} />
      </span>
    </form>
    """
  end

  attr :sys, :map, required: true
  attr :role, :string, required: true
  attr :param, :string, required: true
  attr :path, :string, required: true, doc: "the member, from the parameter (as for `sv_input`)"
  attr :key, :string, default: nil
  attr :class, :any, default: nil

  @doc """
  One member of an `sv_form`, inside it: a select for an enum or a bool, a
  text field otherwise, showing the current value until something is chosen
  or typed. `role` and `param` must be the form's, and `path` a member under
  the form's `path`.
  """
  def sv_field(assigns) do
    assigns =
      derive(assigns, fn a ->
        shown = lookup(a.sys, a.role, a.param, a.path)
        options = field_options(a.sys, a.role, a.param, a.path, shown)

        draft =
          Map.get(a.sys.drafts, field_target(a.role, a.param, a.path), %{text: nil, error: nil})

        # the select's choice: the one made, else the member's current value
        chosen =
          if draft.text not in [nil, ""],
            do: draft.text,
            else: encoded(current_value(shown))

        %{
          shown: shown,
          options: options,
          chosen: chosen,
          # no option to show as chosen: a select must not fall back to its first
          unknown: options != nil and not Enum.any?(options, &(elem(&1, 1) == chosen)),
          resolves: declared_info(a.sys, a.role, a.param, a.path) != nil,
          enabled:
            declared_info(a.sys, a.role, a.param, a.path) != nil and
              writable?(a.sys, a.role, a.param),
          draft: draft,
          id: dom_id(a.sys, [:ff, a.role, a.param, a.path], a.key)
        }
      end)

    ~H"""
    <span class={["flex flex-col gap-1", @class]}>
      <select
        :if={@options != nil}
        name={"members[#{@path}]"}
        id={@id}
        disabled={not @enabled}
        class={["select select-sm", @draft.error && "select-error"]}
      >
        <option :if={@unknown} value="" selected>—</option>
        <option :for={{name, code} <- @options} value={code} selected={code == @chosen}>
          {name}
        </option>
      </select>
      <%!-- a member that does not resolve is disabled, so never submitted --%>
      <input
        :if={@options == nil}
        type="text"
        name={"members[#{@path}]"}
        id={@id}
        value={@draft.text}
        placeholder={if @resolves, do: placeholder(@shown), else: "missing"}
        title={if not @resolves, do: "Not available on this node"}
        disabled={not @enabled}
        autocomplete="off"
        class={["input input-sm min-w-0 font-mono", @draft.error && "input-error"]}
      />
      <span :if={@draft.error} id={@id <> "-feedback-draft"} class="text-xs text-error">
        {@draft.error}
      </span>
    </span>
    """
  end

  @doc "The key of a form's draft and write state in `sys.drafts` and `sys.writes`."
  def form_target(role, param, path), do: {:form, role, param, path || ""}

  @doc "The key of a form field's draft in `sys.drafts`."
  def field_target(role, param, path), do: {:field, role, param, path || ""}

  # the choices of a form field: an enum's members or a bool's states, nil
  # for a text field
  defp field_options(sys, role, param, path, shown) do
    info =
      case shown do
        {:ok, _value, info} -> info
        {:none, info} -> info
        _ -> declared_info(sys, role, param, path)
      end

    case info do
      %{"type" => "enum", "members" => members} when is_map(members) ->
        members
        |> Enum.sort_by(&elem(&1, 1))
        |> Enum.map(fn {name, code} -> {name, encoded(code)} end)

      %{"type" => "bool"} ->
        [{"false", "false"}, {"true", "true"}]

      _ ->
        nil
    end
  end

  defp encoded(nil), do: nil
  defp encoded(value), do: Jason.encode!(value)

  defp declared_info(sys, role, param, path) do
    with %{datainfo: datainfo} <- parameter(sys, role, param),
         {:ok, info} <- ValuePath.info(datainfo, path) do
      info
    else
      _ -> nil
    end
  end

  attr :id, :string, required: true
  attr :draft, :map, required: true
  attr :write, :any, required: true

  defp feedback(assigns) do
    ~H"""
    <span :if={@draft.error} id={@id <> "-draft"} class="text-xs text-error">{@draft.error}</span>
    <span
      :if={match?({tag, _} when tag in [:ok, :error], @write)}
      id={@id}
      class={["text-xs", if(match?({:error, _}, @write), do: "text-error", else: "text-st-idle")]}
    >
      {elem(@write, 1)}
    </span>
    """
  end

  ## Plots

  attr :sys, :map, required: true
  attr :role, :string, required: true
  attr :height, :integer, default: 260
  attr :class, :string, default: ""

  @doc """
  The module plot of the module in `role`: the role definition's plot when
  it gives one, the generic one otherwise. Live in a live view, the
  session's history in a historical view. One per role.

  In a historical view the plot marks the chosen time and follows it: its
  time window is centred on the cursor, 20 minutes wide until it is zoomed
  to another width, which it then keeps. The page tells the plots each new
  time with the `"sv-cursor"` event; `data-sv-cursor` holds the time a plot
  starts from, and `data-sv-start`/`data-sv-end` the session, to which its
  time axes are fixed, so the cursor stays in view where the plot's own
  readings end earlier.
  """
  def sv_plot(assigns) do
    assigns =
      derive(assigns, fn a ->
        module = Map.get(a.sys.modules, a.role)

        %{
          module: module,
          plottable: plottable?(module, Map.get(a.sys.plots, a.role)),
          plot_spec: Map.get(a.sys.plots, a.role),
          plot_mode: a.sys.mode,
          cursor: if(a.sys.mode == :historical, do: a.sys.at),
          span: if(a.sys.mode == :historical, do: a.sys.span),
          id: plot_id(a.sys.node.uuid, a.role)
        }
      end)

    ~H"""
    <div
      :if={@plottable}
      class="contents"
      data-sv-cursor={@cursor}
      data-sv-start={@span && elem(@span, 0)}
      data-sv-end={@span && elem(@span, 1)}
    >
      <.live_component
        module={SecantServiceWeb.Components.HistoryDB}
        id={@id}
        secop_obj={@module}
        plot_spec={@plot_spec}
        plot_mode={@plot_mode}
        height={@height}
        class={@class}
      />
    </div>
    <div
      :if={!@plottable}
      id={@id}
      class="rounded-box border border-dashed border-line px-3 py-6 text-center text-sm text-muted"
    >
      <.icon name="hero-chart-bar-micro" class="size-4" /> No plot for {@role}
    </div>
    """
  end

  # as HistoryDB decides: a module with a value, or one the role's plot can draw
  defp plottable?(nil, _spec), do: false

  defp plottable?(module, spec),
    do: PlotDB.plottable?(module) or (spec != nil and PlotDB.drawable?(module, spec))

  @doc "The DOM and component id of the plot of `role` in the session `uuid`."
  def plot_id(uuid, role), do: "svplot-#{uuid}-" <> Base.encode16(role, case: :lower)

  ## SVG

  attr :sys, :map, required: true
  attr :role, :string, required: true
  attr :param, :string, required: true
  attr :path, :string, default: nil
  attr :key, :string, default: nil
  attr :rest, :global, include: ~w(x y dx dy text-anchor dominant-baseline font-size)

  @doc "An SVG `<text>` showing what `sv_value` shows."
  def sv_svg_text(assigns) do
    assigns =
      derive(assigns, fn a ->
        %{
          shown: lookup(a.sys, a.role, a.param, a.path),
          id: dom_id(a.sys, [:vt, a.role, a.param, a.path], a.key)
        }
      end)

    ~H"""
    <text id={@id} class={["fill-current font-mono", state_class(@shown)]} {@rest}>
      {text(@shown)}
    </text>
    """
  end

  attr :sys, :map, required: true
  attr :role, :string, required: true
  attr :param, :string, required: true
  attr :path, :string, default: nil
  attr :key, :string, default: nil
  attr :class, :any, default: nil
  attr :rest, :global, include: ~w(transform)
  slot :inner_block, required: true

  @doc """
  An SVG group whose state follows a value: `data-state` is `on`/`off` for a
  bool, the member name for an enum, the status colour for a status, and
  `none`/`missing`/`error` otherwise. A bool or two-member enum also gets
  `data-on` (`true` for `true` or the enum's higher member, e.g. `open` of
  `closed: 0, open: 1`). Shapes with the class `sv-shape` are filled by the
  state (`on`, `data-on="true"` and `idle` green, `busy`, `warning`, `error`
  in their status colours, `missing`/`none` dashed); bodies built into the app
  can also style by state with Tailwind, e.g. `group-data-[state=on]:...`.
  When it names a writable bool or two-member enum in a live view, clicking
  it toggles that value.
  """
  def sv_svg_state(assigns) do
    assigns =
      derive(assigns, fn a ->
        shown = lookup(a.sys, a.role, a.param, a.path)
        states = two_states(shown)
        on = on?(shown, states)

        %{
          state: svg_state(shown, a.sys, a.role, a.param),
          enabled:
            states != nil and match?({:ok, _, _}, shown) and writable?(a.sys, a.role, a.param),
          on: states && match?({:ok, _, _}, shown) && to_string(on),
          next: states && other_state(on, states),
          id: dom_id(a.sys, [:g, a.role, a.param, a.path], a.key)
        }
      end)

    ~H"""
    <g
      id={@id}
      data-state={@state}
      data-on={@on}
      role={@enabled && "button"}
      class={["sv-svg-state group transition-colors", @enabled && "cursor-pointer", @class]}
      phx-click={@enabled && "sv_write"}
      phx-value-role={@role}
      phx-value-param={@param}
      phx-value-path={@path || ""}
      phx-value-value={@next}
      {@rest}
    >
      {render_slot(@inner_block)}
    </g>
    """
  end

  ## Helpers

  @doc """
  A value as short text for its datainfo, never raising: a value that does
  not fit its datainfo (a node can send one, and a recording keeps it) is
  shown as such.
  """
  def format(value, info) do
    ValueFormat.short(value, info)
  rescue
    _ -> "invalid: " <> node_text(value)
  end

  @doc "Text the node sent where a string belongs, as text whatever it is."
  def node_text(text) when is_binary(text), do: text
  def node_text(other), do: inspect(other, limit: 10, printable_limit: 200)

  defp format_enum(value, info) do
    ValueFormat.enum_name(value, info)
  rescue
    _ -> "invalid"
  end

  defp text({:ok, value, info}), do: format(value, info)
  defp text({:error, cls, msg}), do: "#{cls}: #{msg}"
  defp text({:none, _info}), do: "—"
  defp text(:missing), do: "missing"

  defp title({:error, cls, msg}), do: "#{cls}: #{msg}"
  defp title(:missing), do: "Not available on this node"
  defp title(_shown), do: nil

  defp state_class({:error, _, _}), do: "text-error"
  defp state_class({:none, _}), do: "text-muted"
  defp state_class(:missing), do: "text-muted italic"
  defp state_class(_shown), do: nil

  defp placeholder({:ok, value, info}), do: format(value, info)
  defp placeholder({:none, info}), do: "new value (#{ValueFormat.type_label(info)})"
  defp placeholder(_shown), do: ""

  defp current_value({:ok, value, _info}), do: value
  defp current_value(_shown), do: nil

  # the two states of a bool or a two-member enum, `{off, on}` as sent
  defp two_states({kind, _value, info}) when kind == :ok, do: states_of(info)
  defp two_states({:none, info}), do: states_of(info)
  defp two_states(_shown), do: nil

  defp states_of(%{"type" => "bool"}), do: {false, true}

  defp states_of(%{"type" => "enum", "members" => members}) when map_size(members) == 2 do
    [off, on] = members |> Map.values() |> Enum.sort()
    {off, on}
  end

  defp states_of(_info), do: nil

  defp on?({:ok, value, _info}, {_off, on}), do: value == on
  defp on?(_shown, _states), do: false

  defp other_state(true, {off, _on}), do: Jason.encode!(off)
  defp other_state(_on, {_off, on}), do: Jason.encode!(on)

  # the members to choose from: from the declared datainfo when the node
  # reported an error, since choosing needs no current value
  defp choice_options(sys, role, param, path) do
    case lookup(sys, role, param, path) do
      {:error, _cls, _msg} ->
        with %{datainfo: datainfo} <- parameter(sys, role, param),
             {:ok, info} <- ValuePath.info(datainfo, path) do
          enum_options({:none, info})
        else
          _ -> []
        end

      shown ->
        enum_options(shown)
    end
  end

  defp enum_options({kind, _value, %{"type" => "enum", "members" => members}})
       when kind == :ok and is_map(members),
       do: Enum.sort_by(members, &elem(&1, 1))

  defp enum_options({:none, %{"type" => "enum", "members" => members}}) when is_map(members),
    do: Enum.sort_by(members, &elem(&1, 1))

  defp enum_options(_shown), do: []

  defp svg_state({:ok, value, %{"type" => "bool"}}, _sys, _role, _param),
    do: if(value, do: "on", else: "off")

  defp svg_state({:ok, value, %{"type" => "enum"} = info}, _sys, _role, _param),
    do: format_enum(value, info)

  defp svg_state({:ok, _value, _info}, sys, role, param) do
    case Map.get(sys.values, {role, param}) do
      %{stat_color: color} when is_atom(color) -> Atom.to_string(color)
      _ -> "value"
    end
  end

  defp svg_state({:error, _, _}, _sys, _role, _param), do: "error"
  defp svg_state({:none, _}, _sys, _role, _param), do: "none"
  defp svg_state(:missing, _sys, _role, _param), do: "missing"
end
