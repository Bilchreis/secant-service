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
  milliseconds) as `dd.mm.yyyy hh:mm`, with seconds or milliseconds by
  `precision`.
  """
  attr :id, :string, required: true
  attr :at, :any, required: true
  attr :precision, :atom, default: :minute, values: [:minute, :second, :millisecond]
  attr :class, :any, default: nil
  attr :rest, :global

  def local_time(%{at: nil} = assigns), do: ~H""

  def local_time(assigns) do
    at = to_utc(assigns.at)

    assigns =
      assigns
      |> assign(:iso, DateTime.to_iso8601(at))
      |> assign(:fallback, fallback(at, assigns.precision))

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
      {@fallback}
    </time>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".LocalTime">
      const pad = (n, w = 2) => String(n).padStart(w, "0");
      const zoneFormat = new Intl.DateTimeFormat(undefined, { timeZoneName: "short" });
      const zone = (d) =>
        zoneFormat.formatToParts(d).find((p) => p.type === "timeZoneName")?.value ?? "";
      const show = (el) => {
        const d = new Date(el.getAttribute("datetime"));
        if (isNaN(d)) return;
        const p = el.dataset.precision;
        let t = `${pad(d.getDate())}.${pad(d.getMonth() + 1)}.${d.getFullYear()} ` +
          `${pad(d.getHours())}:${pad(d.getMinutes())}`;
        if (p !== "minute") t += `:${pad(d.getSeconds())}`;
        if (p === "millisecond") t += `.${pad(d.getMilliseconds(), 3)}`;
        el.textContent = `${t} ${zone(d)}`;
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

  defp fallback(at, :minute), do: Calendar.strftime(at, "%d.%m.%Y %H:%M UTC")
  defp fallback(at, :second), do: Calendar.strftime(at, "%d.%m.%Y %H:%M:%S UTC")

  defp fallback(at, :millisecond),
    do: at |> DateTime.truncate(:millisecond) |> Calendar.strftime("%d.%m.%Y %H:%M:%S.%f UTC")
end
