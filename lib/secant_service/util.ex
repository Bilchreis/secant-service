defmodule SecantService.Util do
  @moduledoc """
  Small helpers for what a node sends: display names, short value renderings,
  byte sizes, http(s) links, describe messages, number types and times.
  """

  # the years 0 to 9999, which `DateTime` and the database both have. Up to a
  # whole second, so that no rounding of a smaller unit reaches the year 10000
  @min_time -62_167_219_200
  @max_time 253_402_300_799

  @doc """
  Whether the timestamp of a report (its `t`, in Unix seconds) is a possible
  date. A node can send any number: to convert one outside of these limits
  fails, and above about 1e302 already the multiplication does.
  """
  defguard is_node_time(t) when is_number(t) and t >= @min_time and t <= @max_time

  @doc "As `is_node_time/1`, for a time in Unix milliseconds."
  defguard is_unix_ms(ms)
           when is_integer(ms) and ms >= @min_time * 1000 and ms <= @max_time * 1000 + 999

  @doc "The earliest time of `is_unix_ms/1`."
  def min_unix_ms, do: @min_time * 1000

  @doc """
  The `t` of a report in Unix microseconds, as its reading is stored; finer
  digits are cut off. Another rule would store the values that a node sends
  again after a restart a second time, as of another microsecond.
  """
  def node_time_us(t) when is_node_time(t), do: trunc(t * 1_000_000)

  @doc "The `t` of a report in Unix milliseconds, as its stored reading is plotted."
  def node_time_ms(t), do: Integer.floor_div(node_time_us(t), 1000)

  @doc "The `t` of a report as a `DateTime`."
  def from_node_time(t), do: t |> node_time_us() |> DateTime.from_unix!(:microsecond)

  @doc "The `DateTime` of a time in Unix milliseconds, of which a fraction is cut off."
  def from_ms(ms), do: ms |> trunc() |> DateTime.from_unix!(:millisecond)

  @doc "A time in Unix milliseconds; a naive one, as the plots' queries give it, is UTC."
  def to_ms(%DateTime{} = at), do: DateTime.to_unix(at, :millisecond)
  def to_ms(%NaiveDateTime{} = at), do: at |> DateTime.from_naive!("Etc/UTC") |> to_ms()

  @doc "Whether the `type` of a datainfo is one of SECoP's numbers."
  defguard is_number_type(type) when type in ["double", "int", "scaled"]

  @doc """
  Human-readable name from a SECoP identifier: underscores become spaces and
  each word starts upper case. Existing capitals are kept, so `MFC_group_1`
  becomes "MFC Group 1" rather than "Mfc Group 1".
  """
  def display_name(nil), do: ""

  def display_name(name) do
    name
    |> String.split("_", trim: true)
    |> Enum.map_join(" ", &upcase_first/1)
  end

  defp upcase_first(<<first::utf8, rest::binary>>), do: String.upcase(<<first::utf8>>) <> rest
  defp upcase_first(word), do: word

  @doc "A session's describe message as JSON text, nil if it has none."
  @spec describe_json(map()) :: String.t() | nil
  def describe_json(%{describe_message_raw: raw}) when is_binary(raw), do: raw
  def describe_json(%{describe_message: message}) when is_map(message), do: Jason.encode!(message)
  def describe_json(_node), do: nil

  @doc """
  Compact one-line rendering of an arbitrary (JSON-like) value for property
  lists, cut to `max` characters.
  """
  def short_inspect(value, max \\ 140)

  def short_inspect(value, max) when is_binary(value), do: truncate(value, max)

  def short_inspect(value, max) do
    text =
      case Jason.encode(value) do
        {:ok, json} -> json
        {:error, _} -> inspect(value)
      end

    truncate(text, max)
  end

  defp truncate(text, max) do
    if String.length(text) > max, do: String.slice(text, 0, max - 1) <> "…", else: text
  end

  @doc """
  Whether `url` is an absolute http(s) URL with a host: the only URLs from a
  node that are fetched or rendered as links (no `javascript:` or `data:`).
  """
  @spec http_url?(term()) :: boolean()
  def http_url?(url) when is_binary(url) do
    case URI.parse(url) do
      %URI{scheme: scheme, host: host} when scheme in ["http", "https"] and is_binary(host) ->
        host != ""

      _ ->
        false
    end
  end

  def http_url?(_), do: false

  def get_highest_if_class(iflist) do
    cond do
      Enum.member?(iflist, "AcquisitionController") -> :acquisition_controller
      Enum.member?(iflist, "AcquisitionChannel") -> :acquisition_channel
      # removed later
      Enum.member?(iflist, "Triggerable") -> :acquisition
      # removed later
      Enum.member?(iflist, "Measurable") -> :acquisition
      Enum.member?(iflist, "Acquisition") -> :acquisition
      # custom calibratable IF class
      Enum.member?(iflist, "_Calibratable") -> :calibratable
      Enum.member?(iflist, "Drivable") -> :drivable
      Enum.member?(iflist, "Readable") -> :readable
      Enum.member?(iflist, "Communicator") -> :communicator
      true -> nil
    end
  end

  @doc """
  Format bytes into human-readable format (B, KB, MB, GB, TB).

  Examples:
      iex> format_bytes(1024)
      "1.0 KB"
      iex> format_bytes(1024 * 1024)
      "1.0 MB"
      iex> format_bytes(512)
      "512 B"
  """
  def format_bytes(bytes) when is_integer(bytes) and bytes >= 0 do
    cond do
      bytes < 1024 ->
        "#{bytes} B"

      bytes < 1024 * 1024 ->
        kb = bytes / 1024
        "#{Float.round(kb, 1)} KB"

      bytes < 1024 * 1024 * 1024 ->
        mb = bytes / (1024 * 1024)
        "#{Float.round(mb, 1)} MB"

      bytes < 1024 * 1024 * 1024 * 1024 ->
        gb = bytes / (1024 * 1024 * 1024)
        "#{Float.round(gb, 1)} GB"

      true ->
        tb = bytes / (1024 * 1024 * 1024 * 1024)
        "#{Float.round(tb, 1)} TB"
    end
  end

  # Handle Decimal values from database aggregates
  def format_bytes(%Decimal{} = bytes) do
    bytes
    |> Decimal.to_integer()
    |> format_bytes()
  end

  # Handle nil
  def format_bytes(nil), do: "0 B"

  # Handle Decimal values from database aggregates

  # Handle nil
end
