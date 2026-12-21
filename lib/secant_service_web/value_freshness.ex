defmodule SecantServiceWeb.ValueFreshness do
  @moduledoc """
  Pure helpers for SECoP reading freshness: extracting timestamps (`t` or server
  `received_at` fallback) and uncertainty (`e`), computing staleness thresholds
  from `pollinterval`, and formatting relative age and tooltips.

  All clock-dependent functions accept an explicit `now_ms` (Unix milliseconds)
  so unit and LiveView tests can assert exact boundary behaviour.
  """

  alias SecantServiceWeb.ValueFormat

  @default_threshold_ms 60_000
  @pollinterval_multiplier 10
  @default_age_threshold_ms 9_000
  @age_visible_multiplier 1.5

  @type source :: :t | :received_at | nil
  @type t :: %{
          ts_ms: integer() | nil,
          source: source(),
          e: any(),
          qualifiers: map()
        }

  @doc "Default staleness threshold (ms) when a module has no positive `pollinterval`."
  def default_threshold_ms, do: @default_threshold_ms

  @doc """
  Extracts freshness metadata from a processed `NodeValues` report map.
  When an `error_report` is present alongside an older `data_report`, the error
  report is the latest reading and its qualifiers are used.
  """
  @spec extract(map() | nil) :: t()
  def extract(%{error_report: [_cls, _msg, %{} = qualifiers]} = processed),
    do: extract(qualifiers, Map.get(processed, :received_at))

  def extract(%{error_report: [_cls, _msg | _]} = processed),
    do: extract(%{}, Map.get(processed, :received_at))

  def extract(%{data_report: [_value, %{} = qualifiers]} = processed),
    do: extract(qualifiers, Map.get(processed, :received_at))

  def extract(%{data_report: [_value | _]} = processed),
    do: extract(%{}, Map.get(processed, :received_at))

  def extract(%{received_at: received_at}) when is_integer(received_at),
    do: extract(%{}, received_at)

  def extract(_other),
    do: %{ts_ms: nil, source: nil, e: nil, qualifiers: %{}}

  @doc """
  Extracts freshness metadata from a raw SECoP qualifiers map and optional
  server `received_at` fallback (Unix milliseconds).
  """
  @spec extract(map() | nil, integer() | nil) :: t()
  def extract(qualifiers, received_at) do
    qualifiers = if is_map(qualifiers), do: qualifiers, else: %{}
    {ts_ms, source} = resolve_timestamp(qualifiers, received_at)

    %{
      ts_ms: ts_ms,
      source: source,
      e: qualifier_get(qualifiers, :e, "e"),
      qualifiers: qualifiers
    }
  end

  defp resolve_timestamp(qualifiers, received_at) do
    case qualifier_get(qualifiers, :t, "t") do
      t when is_number(t) ->
        {round(t * 1_000), :t}

      _ ->
        if is_integer(received_at) do
          {received_at, :received_at}
        else
          {nil, nil}
        end
    end
  end

  defp qualifier_get(map, atom_key, string_key) do
    case Map.fetch(map, atom_key) do
      {:ok, val} -> val
      :error -> Map.get(map, string_key)
    end
  end

  @doc """
  Extracts a positive module `pollinterval` in milliseconds from a processed
  report or numeric seconds value. Returns `nil` when absent or non-positive.
  """
  @spec pollinterval_ms(map() | number() | nil) :: pos_integer() | nil
  def pollinterval_ms(%{data_report: [seconds, _]}) when is_number(seconds) and seconds > 0,
    do: max(1, round(seconds * 1_000))

  def pollinterval_ms(seconds) when is_number(seconds) and seconds > 0,
    do: max(1, round(seconds * 1_000))

  def pollinterval_ms(_other), do: nil

  @doc """
  Staleness threshold in milliseconds: `10 × pollinterval` when positive,
  otherwise `60_000` (60 s).
  """
  @spec threshold_ms(integer() | nil) :: pos_integer()
  def threshold_ms(pollinterval_ms) when is_integer(pollinterval_ms) and pollinterval_ms > 0,
    do: @pollinterval_multiplier * pollinterval_ms

  def threshold_ms(_pollinterval_ms), do: @default_threshold_ms

  @doc """
  Minimum reading age (ms) before the inline `"updated X s ago"` string is
  shown: `1.5 × pollinterval` when a positive `pollinterval` is known,
  otherwise `9_000` (9 s).
  """
  @spec age_threshold_ms(integer() | nil) :: pos_integer()
  def age_threshold_ms(pollinterval_ms) when is_integer(pollinterval_ms) and pollinterval_ms > 0,
    do: max(1, round(pollinterval_ms * @age_visible_multiplier))

  def age_threshold_ms(_pollinterval_ms), do: @default_age_threshold_ms

  @doc """
  Whether the inline `"updated X s ago"` string should be visible at `now_ms`
  (only once elapsed time strictly exceeds `age_threshold_ms`).
  """
  @spec show_age?(integer() | nil, pos_integer(), integer()) :: boolean()
  def show_age?(ts_ms, age_threshold_ms, now_ms \\ System.system_time(:millisecond))

  def show_age?(ts_ms, age_threshold_ms, now_ms)
      when is_integer(ts_ms) and is_integer(age_threshold_ms) and is_integer(now_ms) do
    now_ms - ts_ms > age_threshold_ms
  end

  def show_age?(_ts_ms, _age_threshold_ms, _now_ms), do: false

  @doc """
  Whether a reading at `ts_ms` is stale at `now_ms`. Only `readonly? == true`
  parameters can be stale; writable parameters always return `false`.
  """
  @spec stale?(integer() | nil, pos_integer(), boolean(), integer()) :: boolean()
  def stale?(ts_ms, threshold_ms, readonly?, now_ms \\ System.system_time(:millisecond))

  def stale?(ts_ms, threshold_ms, true, now_ms)
      when is_integer(ts_ms) and is_integer(threshold_ms) and is_integer(now_ms) do
    now_ms - ts_ms > threshold_ms
  end

  def stale?(_ts_ms, _threshold_ms, _readonly?, _now_ms), do: false

  @doc """
  Relative reading age string (e.g. `"updated 3 s ago"`). Clamps negative
  clock skew at 0 seconds. Returns `nil` when `ts_ms` is nil.
  """
  @spec format_age(integer() | nil, integer()) :: String.t() | nil
  def format_age(ts_ms, now_ms \\ System.system_time(:millisecond))

  def format_age(ts_ms, now_ms) when is_integer(ts_ms) and is_integer(now_ms) do
    elapsed_s = max(0, div(now_ms - ts_ms, 1_000))

    cond do
      elapsed_s < 60 -> "updated #{elapsed_s} s ago"
      elapsed_s < 3_600 -> "updated #{div(elapsed_s, 60)} min ago"
      elapsed_s < 86_400 -> "updated #{div(elapsed_s, 3_600)} h ago"
      true -> "updated #{div(elapsed_s, 86_400)} d ago"
    end
  end

  def format_age(_ts_ms, _now_ms), do: nil

  @doc """
  Formats `ts_ms` in UTC matching `SecantServiceWeb.Components.LocalTime`
  (`dd.mm.yyyy hh:mm:ss UTC`) as the non-JS server fallback.
  """
  @spec format_utc(integer() | nil) :: String.t() | nil
  def format_utc(ts_ms) when is_integer(ts_ms) do
    case DateTime.from_unix(ts_ms, :millisecond) do
      {:ok, dt} -> Calendar.strftime(dt, "%d.%m.%Y %H:%M:%S UTC")
      {:error, _} -> nil
    end
  end

  def format_utc(_ts_ms), do: nil

  @doc "Formats the SECoP `e` uncertainty qualifier (with unit when numeric)."
  @spec format_e(any(), map() | nil) :: String.t() | nil
  def format_e(nil, _datainfo), do: nil

  def format_e(e, datainfo) when is_number(e) do
    unit = ValueFormat.unit(datainfo)

    if unit != "" do
      "± #{ValueFormat.number(e)} #{unit}"
    else
      "± #{ValueFormat.number(e)}"
    end
  end

  def format_e(e, _datainfo) when is_binary(e), do: "± #{e}"

  def format_e(e, _datainfo) do
    "± " <> Jason.encode!(e)
  rescue
    _ -> "± " <> inspect(e, limit: 10, printable_limit: 100)
  end

  @doc """
  Builds the fallback hover/focus tooltip text from freshness metadata, optional
  `datainfo`, and options:

    * `:base` - existing tooltip text (e.g. status text or error) placed first
    * `:mode` - `:live` (default, includes relative age) or `:historical`
    * `:now_ms` - reference clock in Unix ms (default: current system time)
  """
  @spec tooltip_text(t(), map() | nil, keyword()) :: String.t() | nil
  def tooltip_text(freshness, datainfo \\ nil, opts \\ []) do
    base = Keyword.get(opts, :base)
    mode = Keyword.get(opts, :mode, :live)
    now_ms = Keyword.get(opts, :now_ms, System.system_time(:millisecond))

    age = if mode == :live, do: format_age(freshness.ts_ms, now_ms)

    abs_time =
      case format_utc(freshness.ts_ms) do
        nil -> nil
        utc when freshness.source == :received_at -> utc <> " (received)"
        utc -> utc
      end

    e_text = format_e(freshness.e, datainfo)

    parts =
      [
        if(is_binary(base) and base != "", do: base),
        age,
        abs_time,
        e_text
      ]
      |> Enum.reject(&is_nil/1)

    case parts do
      [] -> nil
      list -> Enum.join(list, " · ")
    end
  end
end
