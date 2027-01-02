defmodule SecantServiceWeb.Components.LocalTime do
  @moduledoc """
  A point in time shown in the viewer's time zone, with the zone named.

  The page renders the time in UTC (marked as such); a hook rewrites it in the
  browser's time zone, the zone the charts use, so every time on every page
  reads the same way.
  """
  use Phoenix.Component

  @doc """
  Renders `at` (a `DateTime`, `NaiveDateTime` taken as UTC, or Unix
  milliseconds) as `dd.mm.yyyy hh:mm`, with seconds or a fraction of them by
  `precision`.
  """
  attr :id, :string, required: true
  attr :at, :any, required: true

  attr :precision, :atom,
    default: :minute,
    values: [:minute, :second, :millisecond, :microsecond]

  attr :class, :any, default: nil
  attr :rest, :global

  def local_time(%{at: nil} = assigns), do: ~H""

  def local_time(assigns) do
    assigns = assign(assigns, :iso, assigns.at |> to_utc() |> DateTime.to_iso8601())

    ~H"""
    <time
      id={@id}
      datetime={@iso}
      data-precision={@precision}
      phx-hook=".LocalTime"
      title={@iso}
      class={@class}
      {@rest}
    >
      {utc_text(@at, @precision)}
    </time>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".LocalTime">
      import { dateTime } from "@/js/time.mjs";

      const show = (el) => {
        const text = dateTime(el.getAttribute("datetime"), el.dataset.precision);
        if (text) el.textContent = text;
      };
      export default {
        mounted() { show(this.el); },
        updated() { show(this.el); },
      };
    </script>
    """
  end

  defp to_utc(%DateTime{} = at), do: DateTime.shift_zone!(at, "Etc/UTC")
  defp to_utc(%NaiveDateTime{} = at), do: DateTime.from_naive!(at, "Etc/UTC")
  defp to_utc(ms) when is_integer(ms), do: DateTime.from_unix!(ms, :millisecond)

  @doc "`at` in UTC, as `local_time/1` shows it until the browser knows better."
  def utc_text(at, :millisecond),
    do: at |> to_utc() |> DateTime.truncate(:millisecond) |> utc_text(:microsecond)

  def utc_text(at, precision), do: at |> to_utc() |> Calendar.strftime(utc_format(precision))

  defp utc_format(:minute), do: "%d.%m.%Y %H:%M UTC"
  defp utc_format(:second), do: "%d.%m.%Y %H:%M:%S UTC"
  defp utc_format(:microsecond), do: "%d.%m.%Y %H:%M:%S.%f UTC"
end
