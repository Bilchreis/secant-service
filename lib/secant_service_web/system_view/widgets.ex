defmodule SecantServiceWeb.SystemView.Widgets do
  @moduledoc """
  Widgets for the bodies of system views (`SecantServiceWeb.SystemView`).

  Every widget takes the body's `sys` assign (a
  `SecantServiceWeb.SystemView.Context`) and addresses what it shows:

    * value, status and writing widgets name a `role` (a role path), a
      `param` the view declares for it and optionally a member `path`
      (`"valves.v3"`, `"composition.2"`);
    * `sv_command` names a `role` and a `command` the view declares;
    * `sv_plot` names only a `role`; `sv_sparkline` a `role` and optionally
      a `param` (the `value` unless given), which the view need not declare;
    * `sv_xy_plot` names two quantities `x` and `y` (and optionally a
      `series` and a `segment`), each a role, `{role, param}` or `{role,
      param, path}`; the roles must be declared, their parameters need not.

  They read from `sys.values`, so one body renders live and recorded state
  alike. Anything that does not resolve (an absent role, a parameter the
  view does not declare, a path that does not fit the value) never fails the
  view. Text from the node is always
  rendered as text.

  Writing widgets send `sv_write` (and `sv_validate` while typing) and
  `sv_command` to the page, which checks and sends them (see
  `SecantServiceWeb.SystemsLive.Show`). They are disabled in a historical
  view, while the node is disconnected, for read-only parameters and, but for
  `stop`, while a system spread over several nodes is in conflict.

  While the node of a role is disconnected (in a system spread over several
  nodes, others may not be), its widgets keep the last values but mark them:
  they are dimmed and hatched, with an icon and `data-offline`, and the
  tooltip says so. A status loses its colour. The history of such a system
  marks the roles of a node that was not recorded at the time shown.

  The widgets of an absent role keep their place without a value. They carry
  `data-part`: `absent`, drawn faintly, for an optional role, and `missing`,
  with an icon and a dashed outline, for an expected one and for one whose
  node has left (`part_state/2`). `sv_part` gives a whole piece of a layout or
  drawing that look.

  A DOM id is built from `sys.location`, the role, the parameter and the
  path; show one target twice by giving the second a `key`.

  A value update changes `sys`, and so re-renders every widget of the body;
  each widget re-sends only what changed for it (see `derive/2`), so an
  update of one value costs a few bytes on the wire however large the view.
  """
  use Phoenix.Component

  import SecantServiceWeb.CoreComponents, only: [icon: 1]
  import SecantServiceWeb.SystemView, only: [role_path: 2]

  alias SecantService.Acquisition
  alias SecantService.PlotDB
  alias SecantService.PlotDB.XY.Quantity
  alias SecantService.SecNodes.Module
  alias SecantService.Systems
  alias SecantService.ValuePath
  alias SecantServiceWeb.Components.ValueFreshness, as: ValueFreshnessComponent
  alias SecantServiceWeb.DashboardComponents
  alias SecantServiceWeb.SystemView.Context
  alias SecantServiceWeb.SystemView.History
  alias SecantServiceWeb.ValueFormat
  alias SecantServiceWeb.ValueFreshness

  @offline_title "Node disconnected, last value"
  @unrecorded_title "Node not recorded at this time, last value before it"
  @locked_title "Locked: nodes of the system are in conflict"

  @typedoc """
  The state of a part of the system (`part_state/2`): there, there with the
  last values of a disconnected node, missing, or not there.
  """
  @type part_state :: :present | :offline | :missing | :absent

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
  Whether `role` resolved to a module. An optional role of a device that is
  not there does not resolve; to leave its part out rather than have it drawn
  faintly, use `:if={present?(@sys, "ftir.concentration")}`. A role path names
  a module, so for a subsystem name one of its module roles, or ask
  `part_state/2`.
  """
  def present?(sys, role), do: Map.has_key?(sys.modules, role)

  @doc """
  The state of the part of the system in `role`, a role or the role path of
  a subsystem, as the widgets and `sv_part` show it:

    * `:present`: a role the view declares there resolves;
    * `:offline`: as `:present`, but no such role has a connected node, so all
      its values are the last ones (in a historical view: no such role has a
      node recorded at the time shown);
    * `:missing`: none resolves, and one of them is expected or was provided
      by a node that has left;
    * `:absent`: none resolves, and nothing says that one should.
  """
  @spec part_state(Context.t(), String.t()) :: part_state()
  def part_state(sys, role) do
    case Enum.filter(Map.keys(sys.modules), &under?(&1, role)) do
      [] ->
        if missing_under(sys, role) == [], do: :absent, else: :missing

      roles ->
        if Enum.all?(roles, &offline?(sys, &1)), do: :offline, else: :present
    end
  end

  @doc "The absent roles that are shown as missing, in natural order."
  def missing_roles(sys) do
    for({role, why} when why != :optional <- absent(sys), do: role)
    |> Enum.sort_by(&Systems.natural_key/1)
  end

  defp missing_under(sys, role),
    do: for({path, why} when why != :optional <- absent(sys), under?(path, role), do: why)

  defp under?(path, role), do: path == role or String.starts_with?(path, role <> ".")

  # contexts built by hand need not have it
  defp absent(sys), do: Map.get(sys, :absent, %{})

  # What a widget of `role` shows of its part when that is not there: `part`
  # for `data-part`, nil for a role that is there or that the view does not
  # declare, and the tooltip.
  defp part(sys, role) do
    if not present?(sys, role) and is_map_key(absent(sys), role),
      do: describe_part(sys, role),
      else: %{part: nil, part_title: nil}
  end

  defp describe_part(sys, role) do
    case part_state(sys, role) do
      :absent -> %{part: "absent", part_title: "Optional part “#{role}” is not there"}
      :missing -> %{part: "missing", part_title: missing_title(sys, role)}
      _there -> %{part: nil, part_title: nil}
    end
  end

  defp missing_title(sys, role) do
    left = for {:left, node} <- missing_under(sys, role), uniq: true, do: node

    cond do
      left != [] ->
        "“#{role}” is missing: its node #{left |> Enum.sort() |> Enum.join(", ")} has left"

      sys.mode == :historical and distributed?(sys) ->
        "“#{role}” is missing: no node recorded by this time provides it"

      sys.mode == :historical ->
        "“#{role}” is missing from this recording"

      true ->
        "“#{role}” is missing: no connected node provides it"
    end
  end

  defp distributed?(sys),
    do: Map.get(sys.node, :uuid) == SecantServiceWeb.DistributedSystems.address()

  @doc """
  The address of the view of the subsystem in the role path `role`, or nil
  when `role` leads to no subsystem or to one without a view: the live view in
  a live view, and in a historical view that of the same recording, at the
  time shown.

      <.link :if={path = subsystem_path(@sys, "slot1")} navigate={path}>Slot 1</.link>
  """
  def subsystem_path(sys, role) do
    path = sys |> Map.get(:subsystems, %{}) |> Map.get(role)

    if path != nil and sys.mode == :historical and is_integer(sys.at),
      do: path <> "?" <> URI.encode_query(at: History.iso(sys.at)),
      else: path
  end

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

  @doc """
  Whether anything can be written to `role` now: the view is live, and the
  role is there, its node connected and the system not locked by a conflict.
  For a body's or component's own controls: `sys.writable?` says no more than
  that some node of the system is connected. For a command use `runnable?/3`.
  """
  def writable?(sys, role), do: reachable?(sys, role) and not Context.locked?(sys)

  @doc "Whether `command` of `role` can be run now: `stop` also during a conflict."
  def runnable?(sys, role, "stop"), do: reachable?(sys, role)
  def runnable?(sys, role, _command), do: writable?(sys, role)

  defp reachable?(sys, role),
    do: sys.mode == :live and present?(sys, role) and Context.online?(sys, role)

  # why a control does nothing now, for its tooltip
  defp blocked(sys, role, command \\ nil) do
    cond do
      offline?(sys, role) -> offline_title(sys)
      command != "stop" and sys.mode == :live and Context.locked?(sys) -> @locked_title
      true -> nil
    end
  end

  @doc "Whether a write of `role`/`param` can be sent from this page now."
  def writable?(sys, role, param) do
    writable?(sys, role) and
      match?(%{readonly: false}, parameter(sys, role, param)) and
      param in Map.get(sys.reads, role, [])
  end

  @doc """
  Whether what is shown for `role` is only its last value: the node of its
  module is not connected or, in the history of a system spread over several
  nodes, was not recorded at the time shown.
  """
  def offline?(%{mode: :historical} = sys, role),
    do: present?(sys, role) and MapSet.member?(Map.get(sys, :offline, MapSet.new()), role)

  def offline?(sys, role), do: present?(sys, role) and not Context.online?(sys, role)

  @doc """
  The session of the node of `role`, which every control of a view's own that
  sends `sv_write` or `sv_command` gives as `phx-value-session`. An event for
  another session than the one shown by then is refused, so that nothing meant
  for a node goes to one that took its place. In a system spread over several
  nodes an event without it is refused too, except a `stop`.
  """
  def session(sys, role), do: Context.session(sys, role)

  @doc "The key of a write target in `sys.writes` and `sys.drafts`."
  def target(role, param, path), do: {role, param, path || ""}

  @doc "The key of a command in `sys.writes` and `sys.drafts`."
  def command_target(role, command), do: {:cmd, role, command}

  @doc """
  A DOM id for a widget, unique per location, target and `key`. In a system
  spread over several nodes it also has the session of the role that is the
  first text in `parts`: with another node in that role the widget starts anew, and
  the browser keeps nothing typed for the one before.
  """
  def dom_id(sys, parts, key \\ nil) do
    encoded = Enum.map_join(parts, "-", &Base.encode16(to_string(&1 || ""), case: :lower))
    suffix = if key, do: "-k" <> Base.encode16(to_string(key), case: :lower), else: ""
    session = role_session(sys, Enum.find(parts, &is_binary/1))

    sys.location <> "-" <> session <> encoded <> suffix
  end

  defp role_session(sys, role) do
    case Map.get(sys, :nodes, %{}) do
      %{^role => %{uuid: uuid}} -> uuid <> "-"
      _ -> ""
    end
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
    old =
      case assigns do
        %{__changed__: %{sys: %{} = old_sys} = changed} when map_size(changed) == 1 ->
          fun.(%{assigns | sys: old_sys})

        _ ->
          %{}
      end

    put_derived(assigns, fun.(assigns), old)
  end

  @doc """
  As `derive/2`, for a `fun` that reads only `sys` and the assigns `keys`:
  other assigns changing (a label, a class, slot content) then no longer
  mark the derived values changed, and when neither `sys` nor any of `keys`
  changed nothing derived is re-sent. Name every assign `fun` reads besides
  `sys`, or a change of it is missed.

      assigns =
        derive(assigns, [:at, :role], fn a ->
          %{shown: lookup(a.sys, SystemView.role_path(a.at, a.role), "value")}
        end)
  """
  def derive(assigns, keys, fun) when is_list(keys) do
    new = fun.(assigns)

    old =
      case assigns do
        %{__changed__: changed} when is_map(changed) ->
          cond do
            Enum.any?(keys, &is_map_key(changed, &1)) -> %{}
            not is_map_key(changed, :sys) -> new
            is_map(changed.sys) -> fun.(%{assigns | sys: changed.sys})
            true -> %{}
          end

        _ ->
          %{}
      end

    put_derived(assigns, new, old)
  end

  defp put_derived(assigns, new, old) do
    Enum.reduce(new, assigns, fn {key, value}, acc ->
      case old do
        %{^key => ^value} -> Map.put(acc, key, value)
        _ -> assign(acc, key, value)
      end
    end)
  end

  ## Values

  attr :sys, :map, required: true
  attr :at, :string, default: nil, doc: "the subsystem role path `role` is under"
  attr :role, :string, required: true
  attr :param, :string, required: true
  attr :path, :string, default: nil
  attr :key, :string, default: nil

  attr :digits, :integer,
    default: nil,
    doc: "decimals of a number, always this many; nil: those of use (`ValueFormat.reading/2`)"

  attr :unit, :boolean, default: true, doc: "show the unit after a number"

  attr :width, :integer,
    default: nil,
    doc: "the least width in characters, so a changing value moves nothing around it"

  attr :align, :atom, default: :right, values: [:left, :right], doc: "within `width`"
  attr :blank, :string, default: nil, doc: "shown for an empty string"

  attr :freshness, :boolean,
    default: false,
    doc: "show inline relative reading age next to the value in live views"

  attr :now_ms, :integer, default: nil
  attr :class, :any, default: nil

  @doc """
  A value with its unit, an error the node reported, or `—` before the
  first value. With `digits`, a number shows that many decimals (exponent
  notation outside 0.001…100000); with `width`, it keeps a least width, so
  a live value does not shift the layout around it as it changes, and an
  error shows only its class (the whole error is the tooltip). A `double`
  the node sends as an integer larger than 2^53 is shown as sent, whole.
  """
  def sv_value(assigns) do
    assigns =
      derive(
        assigns,
        [:at, :role, :param, :path, :key, :digits, :unit, :blank, :width, :freshness, :now_ms],
        fn a ->
          role = role_path(a.at, a.role)
          shown = lookup(a.sys, role, a.param, a.path)
          meta = widget_freshness(a.sys, role, a.param, shown)
          offline = offline?(a.sys, role)
          part = part(a.sys, role)
          text = value_text(part.part, shown, a)
          base_title = part.part_title || value_title(shown, text, offline, a.sys)

          prepared =
            ValueFreshnessComponent.prepare(%{
              freshness: meta.freshness,
              datainfo: meta.info,
              readonly: meta.readonly,
              threshold_ms: meta.threshold_ms,
              mode: a.sys.mode,
              base_title: base_title,
              now_ms: a.now_ms
            })

          %{
            shown: shown,
            offline: offline,
            part: part.part,
            text: text,
            state: value_class(part.part, shown, a.blank),
            base_title: base_title,
            tooltip: prepared.tooltip,
            ts_ms: prepared.ts_ms,
            ts_source: prepared.ts_source,
            threshold_ms: prepared.live? && meta.threshold_ms,
            readonly_attr: prepared.live? && to_string(meta.readonly),
            e_text: prepared.e_text,
            stale_attr: prepared.stale_attr,
            age_text: if(prepared.live? and a.freshness, do: prepared.age_text),
            age_visible?: prepared.live? and a.freshness and prepared.age_visible?,
            abs_text: if(a.freshness, do: prepared.abs_text),
            mode: a.sys.mode,
            id: dom_id(a.sys, [:v, role, a.param, a.path], a.key)
          }
        end
      )

    ~H"""
    <span
      id={@id}
      phx-hook={ValueFreshnessComponent.hook_name()}
      tabindex={@tooltip && "0"}
      title={@tooltip}
      data-mode={@mode}
      data-ts-ms={@ts_ms}
      data-ts-source={@ts_source}
      data-threshold-ms={@threshold_ms}
      data-readonly={@readonly_attr}
      data-e={@e_text}
      data-base-title={@base_title}
      data-value-stale={@stale_attr}
      data-offline={@offline}
      data-part={@part}
      class={[
        "font-mono tabular-nums",
        @tooltip && "sc-freshness-focusable",
        @width && "inline-block whitespace-nowrap",
        @width && @align == :right && "text-right",
        @state,
        @class
      ]}
      style={@width && "min-width: #{@width}ch"}
    >
      <.offline_icon :if={@offline} /><.part_text part={@part} />{@text}<span
        :if={@age_text != nil}
        data-freshness-age
        class={[
          "ml-1.5 font-sans text-xs font-normal text-muted tabular-nums whitespace-nowrap",
          not @age_visible? && "hidden"
        ]}
      >{@age_text}</span><span
        :if={@freshness and (@abs_text != nil or @e_text != nil)}
        class="sc-adv inline-flex ml-1.5 items-center gap-1.5 font-mono text-xs font-normal text-muted"
      ><span :if={@abs_text} data-freshness-abs>{@abs_text}</span><span
        :if={@e_text}
        data-freshness-e
      >{@e_text}</span></span>
    </span>
    """
  end

  # an absent role shows its mark, see `part_text/1`
  defp value_text(nil, shown, a), do: value_text(shown, a.digits, a.unit, a.blank, a.width)
  defp value_text(_absent, _shown, _assigns), do: nil

  defp value_class(nil, shown, blank), do: value_class(shown, blank)
  defp value_class(_absent, _shown, _blank), do: nil

  defp value_text({:ok, "", _info}, _digits, _unit?, blank, _width) when is_binary(blank),
    do: blank

  # in a fixed width only the error's class: the whole error is the tooltip
  defp value_text({:error, cls, _msg}, _digits, _unit?, _blank, width) when width != nil,
    do: cls

  defp value_text({:ok, value, %{"type" => type} = info}, digits, unit?, _blank, _width)
       when is_number(value) and type in ~w(double int scaled) do
    number =
      cond do
        not is_integer(digits) ->
          ValueFormat.reading(value, info)

        # a double the node sent without a fraction still shows its decimals,
        # where a float holds it exactly
        type == "double" and abs(value) <= 9_007_199_254_740_992 ->
          format_number(value * 1.0, digits)

        true ->
          format_number(value, digits)
      end

    case info do
      %{"unit" => unit} when unit? and is_binary(unit) and unit != "" -> number <> " " <> unit
      _ -> number
    end
  end

  defp value_text(shown, _digits, _unit?, _blank, _width), do: text(shown)

  defp clamp_digits(digits), do: digits |> max(0) |> min(15)

  # the blank text of an empty string is muted, as no value is
  defp value_class({:ok, "", _info}, blank) when is_binary(blank), do: "text-muted"
  defp value_class(shown, _blank), do: state_class(shown)

  @doc """
  A number with `digits` decimals (taken as 0 to 15), in exponent notation
  outside 0.001…100000; an integer as it is.
  """
  def format_number(value, digits) when is_float(value) and is_integer(digits) do
    digits = clamp_digits(digits)
    magnitude = abs(value)

    if magnitude != 0.0 and (magnitude >= 100_000 or magnitude < 0.001),
      do: :io_lib.format(~c"~.*e", [max(digits, 1) + 1, value]) |> to_string(),
      else: :erlang.float_to_binary(value, decimals: digits)
  end

  def format_number(value, _digits) when is_integer(value), do: Integer.to_string(value)

  # digits that are not a count of decimals: the number as the node sent it
  def format_number(value, _digits) when is_number(value), do: ValueFormat.number(value)

  attr :sys, :map, required: true
  attr :at, :string, default: nil, doc: "the subsystem role path `role` is under"
  attr :role, :string, required: true
  attr :param, :string, default: "status"
  attr :key, :string, default: nil

  attr :width, :integer,
    default: nil,
    doc: "a fixed width in characters, the text cut off to fit (its whole text is the tooltip)"

  attr :now_ms, :integer, default: nil
  attr :class, :any, default: nil

  @doc """
  A module's status: its state colour and text (`status` must be declared).
  The whole text is also its tooltip; with `width` the status keeps that
  width, so a text that changes length moves nothing around it.
  """
  def sv_status(assigns) do
    assigns =
      derive(assigns, [:at, :role, :param, :key, :now_ms], fn a ->
        role = role_path(a.at, a.role)
        {color, text} = status_of(a.sys, role, a.param)
        offline = offline?(a.sys, role)
        part = part(a.sys, role)

        base_title =
          part.part_title || if(offline, do: offline_title(a.sys) <> ": " <> text, else: text)

        meta = widget_freshness(a.sys, role, a.param, nil)

        prepared =
          ValueFreshnessComponent.prepare(%{
            freshness: meta.freshness,
            readonly: false,
            mode: a.sys.mode,
            base_title: base_title,
            now_ms: a.now_ms
          })

        %{
          color: if(not offline, do: color),
          text: text,
          offline: offline,
          part: part.part,
          base_title: base_title,
          tooltip: prepared.tooltip,
          ts_ms: prepared.ts_ms,
          ts_source: prepared.ts_source,
          e_text: prepared.e_text,
          mode: a.sys.mode,
          id: dom_id(a.sys, [:s, role, a.param], a.key)
        }
      end)

    ~H"""
    <span
      id={@id}
      phx-hook={ValueFreshnessComponent.hook_name()}
      tabindex={@tooltip && "0"}
      title={@tooltip}
      data-mode={@mode}
      data-ts-ms={@ts_ms}
      data-ts-source={@ts_source}
      data-readonly={@mode == :live && "false"}
      data-e={@e_text}
      data-base-title={@base_title}
      data-status={@color}
      data-offline={@offline}
      data-part={@part}
      class={[
        "inline-flex items-center gap-1.5 text-sm",
        @tooltip && "sc-freshness-focusable",
        @width && "justify-end align-middle",
        @class
      ]}
      style={@width && "width: #{@width}ch"}
    >
      <.offline_icon :if={@offline} />
      <.part_text part={@part} />
      <span
        :if={!@offline and !@part}
        class={[
          "size-2.5 shrink-0 rounded-full transition-colors",
          SecantServiceWeb.SECoPComponents.status_to_color(@color)
        ]}
      ></span>
      <span :if={!@part} class={["min-w-0 truncate", @color == nil && "text-muted"]}>{@text}</span>
    </span>
    """
  end

  defp offline_icon(assigns) do
    ~H"""
    <.icon name="hero-signal-slash-micro" class="sv-offline-icon mr-0.5 size-3 shrink-0" />
    """
  end

  attr :part, :string, required: true

  # What a display shows in place of the value of an absent role. The word and
  # its icon give way to a dash inside a part that is marked as a whole.
  defp part_text(assigns) do
    ~H"""
    <span :if={@part == "missing"} class="sv-part-mark"><.icon
      name="hero-exclamation-triangle-micro"
      class="mr-0.5 size-3 shrink-0"
    />missing</span><span :if={@part} class={@part == "missing" && "sv-part-dash"}>—</span>
    """
  end

  attr :part, :string, required: true

  # The mark on the corner of a control or part that is missing: it takes no
  # place, so nothing moves when the part turns up.
  defp part_corner(assigns) do
    ~H"""
    <span :if={@part == "missing"} class="sv-part-mark sv-part-corner">
      <.icon name="hero-exclamation-triangle-micro" class="size-3.5" /><span class="sr-only">missing</span>
    </span>
    """
  end

  attr :id, :string, required: true
  attr :part, :string, required: true

  # The same for a drawing: the script puts it on the corner of its group,
  # whose extent only the browser knows.
  defp svg_part_corner(assigns) do
    ~H"""
    <g :if={@part == "missing"} id={@id} class="sv-part-mark" phx-hook=".PartMark" phx-update="ignore">
      <path d="M6.701 2.25c.577-1 2.02-1 2.598 0l5.196 9a1.5 1.5 0 0 1-1.299 2.25H2.804a1.5 1.5 0 0 1-1.3-2.25l5.197-9ZM8 4a.75.75 0 0 1 .75.75v3a.75.75 0 1 1-1.5 0v-3A.75.75 0 0 1 8 4Zm0 8a1 1 0 1 0 0-2 1 1 0 0 0 0 2Z" />
    </g>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".PartMark">
      // 16 screen pixels large at the top left corner of the group it is in
      export default {
        mounted() {
          this.place = () => {
            const mark = this.el, group = mark.parentNode;
            mark.style.display = "none";
            let box = null;
            // Firefox throws for a drawing that is not displayed
            try { box = group.getBBox(); } catch (_) {}
            mark.style.display = "";
            if (!box) return;
            const m = group.getScreenCTM();
            const scale = 1 / ((m && Math.hypot(m.a, m.b)) || 1);
            const shift = 8 * scale;
            mark.setAttribute(
              "transform",
              `translate(${box.x - shift} ${box.y - shift}) scale(${scale})`
            );
          };
          this.place();
          this.observer = new ResizeObserver(this.place);
          this.observer.observe(this.el.ownerSVGElement);
        },
        destroyed() {
          this.observer?.disconnect();
        }
      };
    </script>
    """
  end

  @doc """
  The state of the module in `role`, as `sv_status` colours it: `:idle`,
  `:busy`, `:warning`, `:error` (also for a status that cannot be read) or
  `:disabled`; nil without a status, or while the node is not connected.
  """
  def status_state(sys, role) do
    {state, _text} = status_of(sys, role, "status")
    if state != nil and not offline?(sys, role), do: state
  end

  # a status without a text has its code in words: never only a colour
  defp status_text(status) do
    case node_text(Map.get(status, :stat_string) || "") do
      "" -> DashboardComponents.status_word(Map.get(status, :stat_code)) || ""
      text -> text
    end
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
        {status.stat_color, status_text(status)}

      true ->
        {nil, "—"}
    end
  end

  ## Writing

  attr :sys, :map, required: true
  attr :at, :string, default: nil, doc: "the subsystem role path `role` is under"
  attr :role, :string, required: true
  attr :param, :string, required: true
  attr :path, :string, default: nil
  attr :key, :string, default: nil
  attr :label, :string, default: "Set", doc: "the Set button's text"

  attr :field_label, :string,
    default: nil,
    doc: "what the field is, for screen readers; default: its role path, parameter and member"

  attr :class, :any, default: nil

  @doc "A field and Set button that write the parameter or member."
  def sv_input(assigns) do
    assigns =
      derive(assigns, [:at, :role, :param, :path, :key], fn a ->
        role = role_path(a.at, a.role)

        target = target(role, a.param, a.path)

        %{
          role_path: role,
          shown: lookup(a.sys, role, a.param, a.path),
          offline: offline?(a.sys, role),
          blocked: blocked(a.sys, role),
          part: part(a.sys, role),
          enabled: writable?(a.sys, role, a.param),
          draft: Map.get(a.sys.drafts, target, %{text: nil, error: nil}),
          write: Map.get(a.sys.writes, target),
          session: Context.session(a.sys, role),
          id: dom_id(a.sys, [:i, role, a.param, a.path], a.key)
        }
      end)

    ~H"""
    <form
      id={@id}
      class={["flex flex-col gap-1", @class]}
      phx-submit="sv_write"
      phx-change="sv_validate"
      title={@part.part_title}
      data-part={@part.part}
    >
      <.part_corner part={@part.part} />
      <input type="hidden" name="role" value={@role_path} />
      <input type="hidden" name="session" value={@session} />
      <input type="hidden" name="param" value={@param} />
      <input type="hidden" name="path" value={@path || ""} />
      <div class="join w-full">
        <input
          type="text"
          name="value"
          id={@id <> "-field"}
          aria-label={name(@field_label, @role_path, @path, @param)}
          value={@draft.text}
          placeholder={if @part.part, do: part_word(@part.part), else: placeholder(@shown)}
          title={@blocked}
          data-offline={@offline}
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
          title={@blocked}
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
  attr :at, :string, default: nil, doc: "the subsystem role path `role` is under"
  attr :role, :string, required: true
  attr :param, :string, required: true
  attr :path, :string, default: nil
  attr :key, :string, default: nil
  attr :label, :string, default: nil
  attr :class, :any, default: nil

  @doc "A switch for a bool or a two-member enum; clicking it writes the other state."
  def sv_toggle(assigns) do
    assigns =
      derive(assigns, [:at, :role, :param, :path, :key], fn a ->
        role = role_path(a.at, a.role)

        shown = lookup(a.sys, role, a.param, a.path)
        states = two_states(shown)

        %{
          role_path: role,
          shown: shown,
          states: states,
          offline: offline?(a.sys, role),
          blocked: blocked(a.sys, role),
          part: part(a.sys, role),
          on: on?(shown, states),
          write: Map.get(a.sys.writes, target(role, a.param, a.path)),
          enabled:
            states != nil and match?({:ok, _, _}, shown) and writable?(a.sys, role, a.param),
          session: Context.session(a.sys, role),
          id: dom_id(a.sys, [:t, role, a.param, a.path], a.key)
        }
      end)

    # A button, not a checkbox: LiveView sends an element's own value with a
    # click, which for a checkbox is "on" or nothing; this one carries the
    # state to write. It shows the node's state only, never one of its own.
    ~H"""
    <span
      class={["inline-flex flex-col gap-1", @class]}
      title={@part.part_title}
      data-part={@part.part}
    >
      <.part_corner part={@part.part} />
      <span class="inline-flex items-center gap-2">
        <button
          type="button"
          id={@id}
          role="switch"
          aria-checked={to_string(@on)}
          aria-label={name(@label, @role_path, @path, @param)}
          aria-describedby={@label in [nil, ""] && @id <> "-state"}
          class="toggle toggle-sm toggle-primary"
          title={@blocked}
          data-offline={@offline}
          disabled={not @enabled or match?({:pending, _}, @write)}
          phx-click={@enabled && "sv_write"}
          phx-value-role={@role_path}
          phx-value-session={@session}
          phx-value-param={@param}
          phx-value-path={@path || ""}
          phx-value-value={@states && other_state(@on, @states)}
          value={@states && other_state(@on, @states)}
        ></button>
        <label :if={@label not in [nil, ""]} for={@id} class="cursor-pointer text-sm">{@label}</label>
        <span
          :if={@label in [nil, ""]}
          id={@id <> "-state"}
          data-offline={@offline}
          class={["text-sm", !@part.part && state_class(@shown)]}
        >
          {if @part.part, do: part_word(@part.part), else: text(@shown)}
        </span>
      </span>
      <.feedback id={@id <> "-feedback"} draft={%{error: nil}} write={@write} />
    </span>
    """
  end

  attr :sys, :map, required: true
  attr :at, :string, default: nil, doc: "the subsystem role path `role` is under"
  attr :role, :string, required: true
  attr :param, :string, required: true
  attr :path, :string, default: nil
  attr :key, :string, default: nil

  attr :label, :string,
    default: nil,
    doc: "what the field is, for screen readers; default: its role path, parameter and member"

  attr :options, :list,
    default: nil,
    doc:
      "the members to offer, in this order, each a name or `{name, label}`; default: all, by number"

  attr :coloured, :boolean,
    default: false,
    doc: "in the colour the member has on cards and in plots, and so each option"

  attr :confirm, :string,
    default: nil,
    doc: "a question to ask before writing; `%{option}` in it is what was chosen"

  attr :class, :any, default: nil

  @doc """
  A select of an enum's members; choosing one writes it.

  `options` offers only some members, or names them otherwise: a list of
  member names, or of `{name, label}` to show `label` for the member. Names
  the enum lacks are left out. A current value that is not offered shows as
  chosen, by its name, but cannot be chosen again.

  With `confirm`, for example `confirm="Set the gas to %{option}?"`, the browser
  asks first. Without a yes nothing is written, and the choice goes back.
  """
  def sv_choice(assigns) do
    assigns =
      derive(assigns, [:at, :role, :param, :path, :key, :options], fn a ->
        role = role_path(a.at, a.role)

        members = choice_options(a.sys, role, a.param, a.path)
        options = offered(members, a.options)

        current = current_value(lookup(a.sys, role, a.param, a.path))

        %{
          role_path: role,
          missing: members == [],
          offline: offline?(a.sys, role),
          blocked: blocked(a.sys, role),
          part: part(a.sys, role),
          options: options,
          current: current,
          # nothing for a code that the enum lacks
          colour: List.keymember?(members, current, 1) && ValueFormat.enum_class(current),
          # shown as chosen when no option is: a member that is not offered
          # by its name, else (no value yet, one the enum lacks) a dash
          other:
            if members != [] and not Enum.any?(options, fn {_label, code} -> code == current end) do
              case List.keyfind(members, current, 1) do
                {name, _code} -> name
                nil -> "—"
              end
            end,
          write: Map.get(a.sys.writes, target(role, a.param, a.path)),
          enabled: options != [] and writable?(a.sys, role, a.param),
          session: Context.session(a.sys, role),
          id: dom_id(a.sys, [:c, role, a.param, a.path], a.key)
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
      title={@part.part_title}
      data-part={@part.part}
    >
      <.part_corner part={@part.part} />
      <input type="hidden" name="role" value={@role_path} />
      <input type="hidden" name="session" value={@session} />
      <input type="hidden" name="param" value={@param} />
      <input type="hidden" name="path" value={@path || ""} />
      <span class={["flex", @coloured && ["sv-coloured rounded-field", @colour]]}>
        <select
          name="value"
          id={@id <> "-select"}
          aria-label={name(@label, @role_path, @path, @param)}
          class={["select select-sm", @coloured && "font-mono font-medium"]}
          phx-hook={@confirm && "ConfirmChoice"}
          data-question={@confirm}
          title={@blocked}
          data-offline={@offline}
          disabled={not @enabled or match?({:pending, _}, @write)}
        >
          <option :if={@missing} value="">{part_word(@part.part)}</option>
          <option :if={@other} value="" disabled selected>{@other}</option>
          <option
            :for={{label, code} <- @options}
            value={code}
            selected={code == @current}
            class={@coloured && ValueFormat.enum_class(code)}
          >
            {label}
          </option>
        </select>
      </span>
      <.feedback id={@id <> "-feedback"} draft={%{error: nil}} write={@write} />
    </form>
    """
  end

  attr :sys, :map, required: true
  attr :at, :string, default: nil, doc: "the subsystem role path `role` is under"
  attr :role, :string, required: true
  attr :command, :string, required: true
  attr :key, :string, default: nil
  attr :label, :string, default: nil

  attr :confirm, :string,
    default: nil,
    doc: "a question to ask before running the command; nil runs it at once"

  attr :class, :any, default: nil

  @doc """
  A button that runs a command the view declares, with a field for its
  argument when it takes one. `stop` is red and `go` green, as on the
  dashboard; every other command has the primary colour.

  With `confirm`, for example `confirm="Reset the controller?"`, the browser
  asks first, and without a yes nothing is run.
  """
  def sv_command(assigns) do
    assigns =
      derive(assigns, [:at, :role, :command, :key], fn a ->
        role = role_path(a.at, a.role)

        command = command(a.sys, role, a.command)
        target = command_target(role, a.command)

        %{
          role_path: role,
          found: command != nil,
          has_arg: command != nil and is_map(command.argument),
          offline: offline?(a.sys, role),
          blocked: blocked(a.sys, role, a.command),
          part: part(a.sys, role),
          enabled: command != nil and runnable?(a.sys, role, a.command),
          draft: Map.get(a.sys.drafts, target, %{text: nil, error: nil}),
          write: Map.get(a.sys.writes, target),
          session: Context.session(a.sys, role),
          id: dom_id(a.sys, [:x, role, a.command], a.key)
        }
      end)

    ~H"""
    <form
      id={@id}
      class={["flex flex-col gap-1", @class]}
      phx-submit="sv_command"
      phx-change={@has_arg && "sv_validate"}
      title={@part.part_title}
      data-part={@part.part}
    >
      <.part_corner part={@part.part} />
      <input type="hidden" name="role" value={@role_path} />
      <input type="hidden" name="session" value={@session} />
      <input type="hidden" name="command" value={@command} />
      <div class="join">
        <input
          :if={@has_arg}
          type="text"
          name="arg"
          id={@id <> "-arg"}
          value={@draft.text}
          placeholder="argument"
          aria-label={"Argument of " <> (@label || command_label(@command))}
          title={@blocked}
          data-offline={@offline}
          disabled={not @enabled}
          class={["input input-sm join-item min-w-0 font-mono", @draft.error && "input-error"]}
        />
        <button
          type="submit"
          id={@id <> "-run"}
          title={@blocked}
          data-offline={@offline}
          data-confirm={@confirm}
          disabled={not @enabled or (@command != "stop" and match?({:pending, _}, @write))}
          class={["btn btn-sm btn-outline join-item", command_tone(@command)]}
        >
          <span :if={match?({:pending, _}, @write)} class="loading loading-spinner loading-xs"></span>
          {@label || command_label(@command)}{if !(@found or @part.part), do: " (missing)"}
        </button>
      </div>
      <.feedback id={@id <> "-feedback"} draft={@draft} write={@write} />
    </form>
    """
  end

  defp command_label(command), do: SecantService.Util.display_name(command)

  defp command_tone("stop"), do: "btn-error"
  defp command_tone("go"), do: "btn-success"
  defp command_tone(_), do: "btn-primary not-hover:text-ink"

  attr :sys, :map, required: true
  attr :at, :string, default: nil, doc: "the subsystem role path `role` is under"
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
  values again. Put only `sv_field`s and layout in it, no other writing
  widget: those are forms themselves, and HTML drops a form inside a form.
  """
  def sv_form(assigns) do
    assigns =
      derive(assigns, [:at, :role, :param, :path, :key], fn a ->
        role = role_path(a.at, a.role)

        target = form_target(role, a.param, a.path)

        %{
          role_path: role,
          offline: offline?(a.sys, role),
          blocked: blocked(a.sys, role),
          part: part(a.sys, role),
          enabled: writable?(a.sys, role, a.param),
          draft: Map.get(a.sys.drafts, target, %{text: nil, error: nil}),
          write: Map.get(a.sys.writes, target),
          session: Context.session(a.sys, role),
          id: dom_id(a.sys, [:f, role, a.param, a.path], a.key)
        }
      end)

    ~H"""
    <%!-- not replayed after a reconnect: a replayed select would look like an
          edit of the user's --%>
    <form
      id={@id}
      class={["flex flex-col gap-2", @part.part && "sv-part", @class]}
      phx-submit="sv_write"
      phx-change="sv_validate"
      phx-auto-recover="ignore"
      title={@part.part_title}
      data-part={@part.part}
    >
      <.part_corner part={@part.part} />
      <input type="hidden" name="role" value={@role_path} />
      <input type="hidden" name="session" value={@session} />
      <input type="hidden" name="param" value={@param} />
      <input type="hidden" name="path" value={@path || ""} />
      {render_slot(@inner_block)}
      <span class="flex flex-col items-end gap-1">
        <button
          type="submit"
          id={@id <> "-set"}
          title={@blocked}
          data-offline={@offline}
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
  attr :at, :string, default: nil, doc: "the subsystem role path `role` is under"
  attr :role, :string, required: true
  attr :param, :string, required: true
  attr :path, :string, required: true, doc: "the member, from the parameter (as for `sv_input`)"
  attr :key, :string, default: nil

  attr :label, :string,
    default: nil,
    doc: "what the field is, for screen readers; default: its role path, parameter and member"

  attr :class, :any, default: nil

  @doc """
  One member of an `sv_form`, inside it: a select for an enum or a bool, a
  text field otherwise, showing the current value until something is chosen
  or typed. `at`, `role` and `param` must be the form's, and `path` a member under
  the form's `path`.
  """
  def sv_field(assigns) do
    assigns =
      derive(assigns, [:at, :role, :param, :path, :key], fn a ->
        role = role_path(a.at, a.role)

        shown = lookup(a.sys, role, a.param, a.path)
        options = field_options(a.sys, role, a.param, a.path, shown)

        draft =
          Map.get(a.sys.drafts, field_target(role, a.param, a.path), %{text: nil, error: nil})

        # the select's choice: the one made, else the member's current value
        chosen =
          if draft.text in [nil, ""],
            do: encoded(current_value(shown)),
            else: draft.text

        %{
          role_path: role,
          shown: shown,
          options: options,
          offline: offline?(a.sys, role),
          blocked: blocked(a.sys, role),
          part: part(a.sys, role),
          chosen: chosen,
          # no option to show as chosen: a select must not fall back to its first
          unknown: options != nil and not Enum.any?(options, &(elem(&1, 1) == chosen)),
          resolves: declared_info(a.sys, role, a.param, a.path) != nil,
          enabled:
            declared_info(a.sys, role, a.param, a.path) != nil and
              writable?(a.sys, role, a.param),
          draft: draft,
          id: dom_id(a.sys, [:ff, role, a.param, a.path], a.key)
        }
      end)

    ~H"""
    <span class={["flex flex-col gap-1", @class]} title={@part.part_title} data-part={@part.part}>
      <.part_corner part={@part.part} />
      <select
        :if={@options != nil}
        name={"members[#{@path}]"}
        aria-label={name(@label, @role_path, @path, @param)}
        id={@id}
        title={@blocked}
        data-offline={@offline}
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
        aria-label={name(@label, @role_path, @path, @param)}
        id={@id}
        value={@draft.text}
        placeholder={if @resolves, do: placeholder(@shown), else: part_word(@part.part)}
        title={
          cond do
            @part.part != nil -> nil
            not @resolves -> "Not available on this node"
            true -> @blocked
          end
        }
        data-offline={@offline}
        disabled={not @enabled}
        autocomplete="off"
        class={["input input-sm min-w-0 font-mono", @draft.error && "input-error"]}
      />
      <span
        :if={@draft.error}
        id={@id <> "-feedback-draft"}
        class="sv-feedback text-xs text-error"
        title={@draft.error}
      >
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
    # The first two are always there, as a screen reader only announces what
    # changes in an element it knows, and two, so that a write's outcome is heard
    # while an invalid edit waits; the others are what is seen.
    ~H"""
    <span id={@id <> "-draft-status"} role="status" class="sr-only">{@draft.error}</span>
    <span id={@id <> "-status"} role="status" class="sr-only">{outcome(@write)}</span>
    <span
      :if={@draft.error}
      id={@id <> "-draft"}
      aria-hidden="true"
      class="sv-feedback text-xs text-error"
      title={@draft.error}
    >
      {@draft.error}
    </span>
    <span
      :if={match?({tag, _} when tag in [:ok, :error], @write)}
      id={@id}
      aria-hidden="true"
      title={elem(@write, 1)}
      class={[
        "sv-feedback text-xs",
        if(match?({:error, _}, @write), do: "text-error", else: "sv-accepted text-st-idle")
      ]}
    >
      {elem(@write, 1)}
    </span>
    """
  end

  # There is no room for a text beside what is drawn: it goes into the name, as
  # it is. After a write without an answer nobody knows whether it was applied.
  defp failure({:error, text}), do: ", #{text}"
  defp failure(_write), do: ""

  defp outcome({tag, text}) when tag in [:ok, :error], do: text
  defp outcome(_write), do: nil

  ## Plots

  attr :sys, :map, required: true
  attr :at, :string, default: nil, doc: "the subsystem role path `role` is under"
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
      derive(assigns, [:at, :role], fn a ->
        role = role_path(a.at, a.role)

        module = Map.get(a.sys.modules, role)
        plot_spec = Map.get(a.sys.plots, role)

        acquisition_source =
          if plot_spec == nil and module != nil do
            source(a.sys, :acquisition_sources, role, module)
          end

        %{
          role_path: role,
          module: module,
          plottable: plottable?(module, plot_spec) or acquisition_source != nil,
          plot_spec: plot_spec,
          acquisition_source: acquisition_source,
          activity_source: module && source(a.sys, :activity_sources, role, module),
          plot_mode: a.sys.mode,
          offline: offline?(a.sys, role) && {a.sys.mode, offline_title(a.sys)},
          part: part(a.sys, role),
          cursor: if(a.sys.mode == :historical, do: a.sys.at),
          span: if(a.sys.mode == :historical, do: a.sys.span),
          id: plot_id(Context.node(a.sys, role).uuid, role)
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
        acquisition_source={@acquisition_source}
        activity_source={@activity_source}
        offline={@offline}
        height={@height}
        class={@class}
      />
    </div>
    <.no_plot :if={!@plottable} id={@id} part={@part} height={@height} what={@role_path} />
    """
  end

  attr :id, :string, required: true
  attr :part, :map, required: true
  attr :height, :integer, required: true
  attr :what, :string, required: true

  # in place of a plot; that of an absent role takes the plot's height
  defp no_plot(assigns) do
    ~H"""
    <div
      id={@id}
      title={@part.part_title}
      data-part={@part.part}
      style={@part.part && "min-height: calc(#{@height}px * var(--plot-grow, 1))"}
      class={[
        "rounded-box border border-dashed border-line px-3 py-6 text-center text-sm text-muted",
        @part.part && "grid min-w-0 flex-1 place-content-center"
      ]}
    >
      <.part_corner part={@part.part} />
      <span>
        <.icon name="hero-chart-bar-micro" class="size-4" />
        {if @part.part, do: @what, else: "No plot for " <> @what}
      </span>
    </div>
    """
  end

  defp source(sys, kind, role, module),
    do: sys |> Map.get(kind, %{}) |> Map.get(Context.module_key(sys, role, module.name))

  # as HistoryDB decides: a module with a value, or one the role's plot can draw
  defp plottable?(nil, _spec), do: false

  defp plottable?(module, spec),
    do: PlotDB.plottable?(module) or (spec != nil and PlotDB.drawable?(module, spec))

  @doc "The DOM and component id of the plot of `role` in the session `uuid`."
  def plot_id(uuid, role), do: "svplot-#{uuid}-" <> Base.encode16(role, case: :lower)

  attr :sys, :map, required: true
  attr :role, :string, required: true
  attr :param, :string, default: "value", doc: "any numeric parameter of the module"
  attr :height, :integer, default: 32, doc: "in pixels; it is as wide as what it is in"

  @doc """
  The trend of a parameter of the module in `role` over the last 10 minutes:
  its `value` unless `param` names another. The `value` comes with the
  `target` (dashed) when the module has a numeric one, as on the dashboard
  cards; any other parameter is drawn alone, each reading held until the
  next. No axes; hovering shows the readings. Live in a live view; in a
  historical view the 10 minutes before the chosen time, which it follows.
  It loads its own readings, so the view need not declare the parameter for
  it. An absent role keeps the place of its trend, without a line; nothing is
  shown for a parameter the module does not have or one that is not a number.
  One per role and parameter.
  """
  def sv_sparkline(assigns) do
    assigns =
      derive(assigns, fn a ->
        module = Map.get(a.sys.modules, a.role)
        value = module && Module.get_parameter(module, a.param)

        %{
          value_param: if(value && ValueFormat.numeric?(value.datainfo), do: value),
          target_param:
            if(a.param == "value", do: module && Module.get_parameter(module, "target")),
          at: if(a.sys.mode == :historical, do: a.sys.at),
          offline: offline?(a.sys, a.role),
          offline_title: offline_title(a.sys),
          part: part(a.sys, a.role),
          id: sparkline_id(Context.node(a.sys, a.role).uuid, a.role, a.param)
        }
      end)

    ~H"""
    <div :if={@value_param} class="contents" title={@offline && @offline_title}>
      <.live_component
        module={SecantServiceWeb.Components.Sparkline}
        id={@id}
        value_param={@value_param}
        target_param={@target_param}
        at={@at}
        offline={@offline}
        height={@height}
      />
    </div>
    <div
      :if={@part.part}
      id={@id <> "-part"}
      class="relative"
      style={"height: #{@height}px"}
      title={@part.part_title}
      data-part={@part.part}
    >
      <.part_corner part={@part.part} />
      <div class="absolute inset-x-0 top-1/2 border-t border-dashed border-line"></div>
    </div>
    """
  end

  @doc "The DOM and component id of the trend of `param` of `role` in the session `uuid`."
  def sparkline_id(uuid, role, param \\ "value") do
    "svspark-#{uuid}-#{Base.encode16(role, case: :lower)}-#{Base.encode16(param, case: :lower)}"
  end

  attr :sys, :map, required: true

  attr :x, :any,
    required: true,
    doc: "a quantity: `role`, `{role, param}` or `{role, param, path}`"

  attr :y, :any, required: true, doc: "a quantity, as `x`"
  attr :series, :any, default: nil, doc: "a quantity whose value picks a point's line"
  attr :segment, :any, default: nil, doc: "a quantity whose latest change starts the plot"
  attr :pair, :any, default: :exact, doc: "`:exact` or `{:asof, ms}`; anything else pairs exactly"
  attr :window, :integer, default: 3600, doc: "seconds shown without a `segment` (at least 60)"
  attr :x_scale, :string, default: "linear", values: ~w(linear log)
  attr :y_scale, :string, default: "linear", values: ~w(linear log)
  attr :height, :integer, default: 260

  @doc """
  One quantity (`y`) against another (`x`), e.g. current against potential.

  A quantity is a role (its `value`), `{role, param}` or `{role, param,
  path}`, the path dotted as for the value widgets; `x` and `y` must lead
  to numbers, and may be two members of one parameter. The plot loads its
  own readings, so the view need not declare the parameters; it must
  declare the roles, as only declared roles are in `sys.modules` (an
  empty list will do: `optional: %{"cycle" => []}`).

    * `pair`: `:exact` pairs readings with the same timestamp, as a node
      stamps quantities it measured together (and as two members of one
      value always are). `{:asof, ms}` pairs each `y` reading with the
      latest `x` reading at or before it, at most `ms` older: for modules
      polled separately (an ordinary node stamps each at its own poll),
      and for a setpoint reported only when it changes.
    * `series`: a quantity (number, enum, bool or string) whose value at
      each point picks the point's line, e.g. a cycle number. The latest 12
      lines have their own colours and legend entries; older ones are
      muted.
    * `segment`: a quantity whose latest change of value starts the plot,
      e.g. a run number or a queue's current item; the plot starts afresh
      when it changes, but not at an empty value (`""`). Without
      one (or before its first reading) the plot shows `window` seconds.
    * `x_scale`, `y_scale`: `"linear"` or `"log"`; on a log axis, points
      at or below zero are left out.

  Live in a live view; in a historical view what was recorded up to the
  chosen time, which it follows. Shows "No plot" when `x` or `y` does not
  resolve to a number. One per `x` and `y`.

      <.sv_xy_plot sys={@sys} x="potential" y="current" series="cycle" segment="sequence" />
      <.sv_xy_plot sys={@sys} x={{"heater", "target"}} y="resistance" pair={{:asof, 5_000}} />
  """
  def sv_xy_plot(assigns) do
    assigns =
      derive(assigns, [:x, :y, :series, :segment, :pair, :window, :x_scale, :y_scale], fn a ->
        x = xy_quantity(a.sys, a.x, :number)
        y = xy_quantity(a.sys, a.y, :number)
        series = xy_quantity(a.sys, a.series, :state)
        segment = xy_quantity(a.sys, a.segment, :state)
        resolved = %{x: x, y: y, series: series, segment: segment}

        acquisition =
          if x != nil and y != nil do
            Acquisition.xy_source_from_channels(x.acq_channel, y.acq_channel)
          end

        %{
          id: xy_plot_id(a.sys, a.x, a.y),
          plottable: x != nil and y != nil,
          quantities: Map.new(resolved, fn {k, v} -> {k, xy_field(v, :quantity)} end),
          wants: for({k, %{want: want}} <- resolved, into: %{}, do: {k, want}),
          acquisition: acquisition,
          names: %{x: xy_field(x, :label), y: xy_field(y, :label)},
          units: %{x: xy_field(x, :unit), y: xy_field(y, :unit)},
          series_name: xy_field(series, :label),
          scales: %{x: a.x_scale, y: a.y_scale},
          at: if(a.sys.mode == :historical, do: a.sys.at),
          nodes: if(a.sys.mode == :live, do: xy_nodes(a)),
          # also of the node that says which run a point belongs to
          offline:
            Enum.any?(resolved, fn {kind, quantity} ->
              quantity != nil and offline?(a.sys, xy_role(Map.fetch!(a, kind)))
            end) && {a.sys.mode, offline_title(a.sys)},
          part: xy_part(a.sys, [a.x, a.y]),
          missing:
            [{a.x, x}, {a.y, y}]
            |> Enum.filter(fn {_, resolved} -> resolved == nil end)
            |> Enum.map_join(" / ", fn {given, _} -> xy_label(given) end)
        }
      end)

    ~H"""
    <.live_component
      :if={@plottable}
      module={SecantServiceWeb.Components.XYPlot}
      id={@id}
      quantities={@quantities}
      wants={@wants}
      acquisition={@acquisition}
      names={@names}
      units={@units}
      series_name={@series_name}
      scales={@scales}
      pair={@pair}
      window={@window}
      at={@at}
      nodes={@nodes}
      offline={@offline}
      height={@height}
    />
    <.no_plot :if={!@plottable} id={@id} part={@part} height={@height} what={@missing} />
    """
  end

  @doc "The DOM and component id of the x–y plot of `x` and `y` (quantities) in `sys`."
  def xy_plot_id(sys, x, y) do
    # an axis on another session is another plot: reports on their way to the
    # one before must not reach it
    sessions = Enum.map_join([x, y], &role_session(sys, xy_role(&1)))
    sessions <> dom_id(%{sys | nodes: %{}}, [:xy, xy_label(x), xy_label(y)])
  end

  # the session whose recording each quantity is in
  defp xy_nodes(a) do
    for kind <- [:x, :y, :series, :segment],
        given = Map.fetch!(a, kind),
        role = xy_role(given),
        role != nil,
        into: %{},
        do: {kind, Context.node(a.sys, role)[:uuid]}
  end

  # of an absent axis: that one is missing counts more than that one is not
  # there
  defp xy_part(sys, quantities) do
    parts =
      for given <- quantities, role = xy_role(given), role != nil, do: part(sys, role)

    Enum.find(parts, &(&1.part == "missing")) || Enum.find(parts, &(&1.part != nil)) ||
      %{part: nil, part_title: nil}
  end

  defp xy_role(given) when is_tuple(given) and tuple_size(given) > 0, do: xy_role(elem(given, 0))
  defp xy_role(role) when is_binary(role), do: role
  defp xy_role(_given), do: nil

  defp xy_field(nil, _key), do: nil
  defp xy_field(resolved, key), do: Map.fetch!(resolved, key)

  # a quantity as `role.param.path`
  defp xy_label({role, param, path}),
    do: Enum.join(Enum.reject([role, param, path], &is_nil/1), ".")

  defp xy_label({role, param}), do: xy_label({role, param, nil})
  defp xy_label(role), do: xy_label({role, "value", nil})

  # the quantity a widget attribute names, with what the plot needs of it,
  # or nil when it does not resolve to one of `kind`
  defp xy_quantity(_sys, nil, _kind), do: nil

  defp xy_quantity(sys, {role, param, path}, kind) when is_binary(role) and is_binary(param) do
    with %{} = module <- Map.get(sys.modules, role),
         %{} = parameter <- Module.get_parameter(module, param),
         {:ok, quantity} <- Quantity.new(parameter, path, kind) do
      label =
        [module.name, if(param != "value", do: param), path]
        |> Enum.reject(&(&1 in [nil, ""]))
        |> Enum.join(" ")

      acq_channel =
        if param == "value" and path == nil do
          source(sys, :acquisition_sources, role, module)
        end

      %{
        quantity: quantity,
        want: {Context.module_key(sys, role, module.name), param},
        acq_channel: acq_channel,
        label: label,
        unit: ValueFormat.unit(quantity.datainfo)
      }
    else
      _ -> nil
    end
  end

  defp xy_quantity(sys, {role, param}, kind), do: xy_quantity(sys, {role, param, nil}, kind)

  defp xy_quantity(sys, role, kind) when is_binary(role),
    do: xy_quantity(sys, {role, "value", nil}, kind)

  defp xy_quantity(_sys, _other, _kind), do: nil

  ## SVG

  attr :sys, :map, required: true
  attr :at, :string, default: nil, doc: "the subsystem role path `role` is under"
  attr :role, :string, required: true
  attr :param, :string, required: true
  attr :path, :string, default: nil
  attr :key, :string, default: nil
  attr :now_ms, :integer, default: nil
  attr :class, :any, default: nil
  attr :rest, :global, include: ~w(x y dx dy text-anchor dominant-baseline font-size)

  @doc "An SVG `<text>` showing what `sv_value` shows."
  def sv_svg_text(assigns) do
    assigns =
      derive(assigns, [:at, :role, :param, :path, :key, :now_ms], fn a ->
        role = role_path(a.at, a.role)
        shown = lookup(a.sys, role, a.param, a.path)
        meta = widget_freshness(a.sys, role, a.param, shown)
        offline = offline?(a.sys, role)
        part = part(a.sys, role)
        text = if(!part.part, do: value_text(shown, nil, true, nil, nil))
        base_title = part.part_title || value_title(shown, text, offline, a.sys)

        prepared =
          ValueFreshnessComponent.prepare(%{
            freshness: meta.freshness,
            datainfo: meta.info,
            readonly: meta.readonly,
            threshold_ms: meta.threshold_ms,
            mode: a.sys.mode,
            base_title: base_title,
            now_ms: a.now_ms
          })

        %{
          role_path: role,
          shown: shown,
          offline: offline,
          part: part.part,
          text: text,
          state: if(!part.part, do: state_class(shown)),
          base_title: base_title,
          tooltip: prepared.tooltip,
          ts_ms: prepared.ts_ms,
          ts_source: prepared.ts_source,
          threshold_ms: prepared.live? && meta.threshold_ms,
          readonly_attr: prepared.live? && to_string(meta.readonly),
          e_text: prepared.e_text,
          stale_attr: prepared.stale_attr,
          mode: a.sys.mode,
          id: dom_id(a.sys, [:vt, role, a.param, a.path], a.key)
        }
      end)

    ~H"""
    <text
      id={@id}
      phx-hook={ValueFreshnessComponent.hook_name()}
      data-mode={@mode}
      data-ts-ms={@ts_ms}
      data-ts-source={@ts_source}
      data-threshold-ms={@threshold_ms}
      data-readonly={@readonly_attr}
      data-e={@e_text}
      data-base-title={@base_title}
      data-value-stale={@stale_attr}
      data-offline={@offline}
      data-part={@part}
      class={["fill-current font-mono", @state, @class]}
      {@rest}
    >
      <title :if={@tooltip} data-freshness-title>{@tooltip}</title>
      <tspan :if={@part == "missing"} class="sv-part-mark">⚠&#xFE0E; missing</tspan>
      <tspan :if={@part} class={@part == "missing" && "sv-part-dash"}>—</tspan>
      {@text}
    </text>
    """
  end

  attr :sys, :map, required: true
  attr :at, :string, default: nil, doc: "the subsystem role path `role` is under"
  attr :role, :string, required: true
  attr :param, :string, required: true
  attr :path, :string, default: nil
  attr :key, :string, default: nil

  attr :label, :string,
    default: nil,
    doc:
      "its name for screen readers when it writes; default: its role path, parameter and member"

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
      derive(assigns, [:at, :role, :param, :path, :key], fn a ->
        role = role_path(a.at, a.role)

        shown = lookup(a.sys, role, a.param, a.path)
        states = two_states(shown)
        on = on?(shown, states)

        %{
          role_path: role,
          state: svg_state(shown, a.sys, role, a.param),
          offline: offline?(a.sys, role),
          offline_title: offline_title(a.sys),
          blocked: states != nil && blocked(a.sys, role),
          part: part(a.sys, role),
          enabled:
            states != nil and match?({:ok, _, _}, shown) and writable?(a.sys, role, a.param),
          on: states && match?({:ok, _, _}, shown) && to_string(on),
          next: states && other_state(on, states),
          write: Map.get(a.sys.writes, target(role, a.param, a.path)),
          session: Context.session(a.sys, role),
          id: dom_id(a.sys, [:g, role, a.param, a.path], a.key)
        }
      end)

    # data-write shows a write's progress and outcome (styled in app.css);
    # a rejected one also becomes the group's tooltip. Enter on a focused
    # group toggles it, as a click does.
    ~H"""
    <g
      id={@id}
      data-state={@state}
      data-on={@on}
      data-offline={@offline}
      data-part={@part.part}
      data-write={write_state(@write)}
      role={@enabled && "button"}
      tabindex={@enabled && "0"}
      aria-label={@enabled && name(@label, @role_path, @path, @param) <> failure(@write)}
      aria-pressed={@enabled && @on}
      aria-busy={match?({:pending, _}, @write) && "true"}
      class={["sv-svg-state group transition-colors", @enabled && "cursor-pointer", @class]}
      phx-click={@enabled && not match?({:pending, _}, @write) && "sv_write"}
      phx-keydown={@enabled && not match?({:pending, _}, @write) && "sv_write"}
      phx-key="Enter"
      phx-value-role={@role_path}
      phx-value-session={@session}
      phx-value-param={@param}
      phx-value-path={@path || ""}
      phx-value-value={@next}
      {@rest}
    >
      <title :if={match?({:error, _}, @write)} id={@id <> "-feedback"}>{elem(@write, 1)}</title>
      <title :if={(@offline || @blocked) && not match?({:error, _}, @write)}>
        {@blocked || @offline_title}
      </title>
      <title :if={@part.part}>{@part.part_title}</title>
      {render_slot(@inner_block)}
      <.svg_part_corner id={@id <> "-mark"} part={@part.part} />
    </g>
    """
  end

  ## Parts

  attr :sys, :map, required: true
  attr :at, :string, default: nil, doc: "the subsystem role path `role` is under"

  attr :role, :string,
    required: true,
    doc: "a role, or the role path of a subsystem for everything in it"

  attr :svg, :boolean, default: false, doc: "a group of an SVG drawing"
  attr :key, :string, default: nil
  attr :class, :any, default: nil
  attr :rest, :global, include: ~w(transform)
  slot :inner_block, required: true

  @doc """
  A piece of a layout, or with `svg` of a drawing, that belongs to `role`:
  the symbol, pipe and readings of a heater, say. While the part is not there
  (`part_state/2`) all of it is drawn faintly, or marked once as missing,
  with a dashed outline and an icon on its corner. The widgets inside then
  carry no marks of their own.

      <.sv_part sys={@sys} role="temperature_control" svg>
        <path d="M 40 60 h 80" stroke="currentColor" />
        <.sv_svg_text sys={@sys} role="temperature_control.heater" param="value" x="60" y="50" />
      </.sv_part>

  A part that is there is drawn as it is, also while its node is
  disconnected: then its widgets carry the marks.
  """
  def sv_part(assigns) do
    assigns =
      derive(assigns, [:at, :role, :key], fn a ->
        role = role_path(a.at, a.role)

        a.sys
        |> describe_part(role)
        |> Map.put(:id, dom_id(a.sys, [:p, role], a.key))
      end)

    ~H"""
    <g :if={@svg} id={@id} data-part={@part} class={["sv-part", @class]} {@rest}>
      <title :if={@part}>{@part_title}</title>
      {render_slot(@inner_block)}
      <.svg_part_corner id={@id <> "-mark"} part={@part} />
    </g>
    <div
      :if={!@svg}
      id={@id}
      title={@part_title}
      data-part={@part}
      class={["sv-part", @class]}
      {@rest}
    >
      <.part_corner part={@part} />
      {render_slot(@inner_block)}
    </div>
    """
  end

  # a writing widget's name for screen readers: the one the view gives, else
  # its role path, parameter and member, which tell apart like fields
  defp name(label, _role_path, _path, _param) when is_binary(label) and label != "", do: label

  defp name(_label, role_path, path, param) when path in [nil, ""],
    do: role_path <> " " <> param

  defp name(_label, role_path, path, param), do: Enum.join([role_path, param, path], " ")

  defp write_state({tag, _}) when tag in [:pending, :ok, :error], do: Atom.to_string(tag)
  defp write_state(_write), do: nil

  ## Helpers

  @doc """
  A value as short text for its datainfo, never raising: a value that does
  not fit its datainfo (a node can send one, and a recording keeps it) is
  shown as such.
  """
  def format(value, info) do
    ValueFormat.short(value, info, :exact)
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

  defp offline_title(%{mode: :historical}), do: @unrecorded_title
  defp offline_title(_sys), do: @offline_title

  # in a control, where no icon fits
  defp part_word("absent"), do: "—"
  defp part_word(_part), do: "missing"

  defp title(:missing, _offline, _sys), do: title(:missing)

  defp title(shown, true, sys),
    do: Enum.join([offline_title(sys) | List.wrap(title(shown))], ": ")

  defp title(shown, false, _sys), do: title(shown)

  defp title({:error, cls, msg}), do: "#{cls}: #{msg}"
  defp title(:missing), do: "Not available on this node"
  defp title(_shown), do: nil

  # of a value on screen as `text`: with all its digits, where that has fewer
  defp value_title({:ok, value, info} = shown, text, offline, sys) do
    exact = exact_title(value, info, text)

    case Enum.reject([title(shown, offline, sys), exact], &is_nil/1) do
      [] -> nil
      parts -> Enum.join(parts, ": ")
    end
  end

  defp value_title(shown, _text, offline, sys), do: title(shown, offline, sys)

  defp exact_title(value, info, text) when is_number(value) and is_binary(text) do
    exact = format(value, info)
    if ValueFormat.numeric?(info) and ValueFormat.closer?(exact, text, value), do: exact
  end

  defp exact_title(_value, _info, _text), do: nil

  defp widget_freshness(sys, role, param, shown) do
    reads? = param in Map.get(sys.reads, role, [])
    param_meta = parameter(sys, role, param)
    processed = if reads? and shown != :missing, do: Map.get(sys.values, {role, param})
    pollinterval_ms = Map.get(Map.get(sys, :poll_intervals, %{}), role)

    info =
      case shown do
        {:ok, _val, member_info} -> member_info
        {:none, member_info} -> member_info
        _ -> param_meta && param_meta.datainfo
      end

    %{
      freshness: ValueFreshness.extract(processed),
      readonly: param != "status" and match?(%{readonly: true}, param_meta),
      threshold_ms: ValueFreshness.threshold_ms(pollinterval_ms),
      info: info
    }
  end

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

  # the members `sv_choice` offers, as `{label, number}`: all of them, or
  # those its `options` name, in that order
  defp offered(members, nil), do: members

  defp offered(members, options) do
    for option <- options,
        {name, label} = option_label(option),
        {^name, code} <- [List.keyfind(members, name, 0)],
        do: {label, code}
  end

  defp option_label({name, label}), do: {name, label}
  defp option_label(name), do: {name, name}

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
