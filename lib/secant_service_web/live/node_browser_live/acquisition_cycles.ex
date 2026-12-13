defmodule SecantServiceWeb.NodeBrowserLive.AcquisitionCycles do
  @moduledoc """
  The session page's list of acquisition cycles: one row per cycle with its
  timing, outcome, stored channels and quality markers. Reads no samples.
  """
  use Phoenix.Component

  import SecantServiceWeb.CoreComponents, only: [icon: 1]
  import SecantServiceWeb.SECoPComponents, only: [status_to_color: 1]
  import SecantServiceWeb.Components.LocalTime

  alias SecantService.Util

  attr :cycles, :any, required: true, doc: "the `@streams.cycles` stream"
  attr :more?, :boolean, default: false

  attr :live?, :boolean,
    default: true,
    doc: "whether the session is active: an inactive one's open and pending cycles are stalled"

  attr :expected_roles, :map, default: %{}, doc: "controller name => roles it should store"

  attr :pick_interval?, :boolean,
    default: false,
    doc: "whether a cycle can set the session interval (the page has a session bar)"

  def acquisition_cycles(assigns) do
    ~H"""
    <section
      id="acquisitions"
      class="rounded-box border border-line bg-base-100 p-4"
      aria-labelledby="acquisitions-title"
    >
      <div class="mb-3 flex items-baseline justify-between gap-3">
        <h2 id="acquisitions-title" class="font-semibold">Acquisitions</h2>
        <span class="text-[11px] text-muted">newest first · full data of each cycle</span>
      </div>

      <div class="overflow-x-auto">
        <table class="table table-sm">
          <thead>
            <tr class="text-muted">
              <th>Controller</th>
              <th>Start</th>
              <th>End</th>
              <th class="text-right">Duration</th>
              <th>End status</th>
              <th class="text-right">Samples</th>
              <th>Channels</th>
              <th class="text-right">Size</th>
              <th></th>
            </tr>
          </thead>
          <tbody id="acquisition-cycles" phx-update="stream">
            <tr
              :for={{dom_id, cycle} <- @cycles}
              id={dom_id}
              class="transition-colors hover:bg-base-200/60"
            >
              <td class="font-mono text-xs">{cycle.controller}</td>
              <td class="whitespace-nowrap tabular-nums">
                <.local_time
                  :if={cycle.started_at}
                  id={dom_id <> "-start"}
                  at={cycle.started_at}
                  precision={:second}
                />
              </td>
              <td class="whitespace-nowrap tabular-nums">
                <%= cond do %>
                  <% cycle.state == :open and @live? -> %>
                    <span class="inline-flex items-center gap-1.5" data-role="running">
                      <span class="size-2 animate-pulse rounded-full bg-st-busy-fill"></span> running
                    </span>
                  <% cycle.state == :open -> %>
                    <span class="text-muted" data-role="unfinished">unfinished</span>
                  <% true -> %>
                    <.local_time
                      :if={cycle.ended_at}
                      id={dom_id <> "-end"}
                      at={cycle.ended_at}
                      precision={:second}
                    />
                <% end %>
              </td>
              <td class="text-right tabular-nums">{format_duration(cycle)}</td>
              <td>
                <span
                  :if={cycle.end_status_code}
                  class="inline-flex items-center gap-1.5"
                  title={"status code #{cycle.end_status_code}"}
                >
                  <span class={[
                    "size-2 rounded-full",
                    status_to_color(status_range(cycle.end_status_code))
                  ]}></span>
                  <span class="max-w-48 truncate">
                    {cycle.end_status_text || status_range(cycle.end_status_code)}
                  </span>
                </span>
              </td>
              <td class="text-right tabular-nums">{format_count(cycle.sample_count)}</td>
              <td>
                <div class="flex flex-wrap gap-1">
                  <span
                    :for={role <- cycle.channel_roles || []}
                    class="rounded-full border border-line px-2 font-mono text-[11px]"
                  >
                    {role}
                  </span>
                </div>
              </td>
              <td class="whitespace-nowrap text-right tabular-nums">
                {if cycle.state == :done, do: Util.format_bytes(cycle.data_bytes)}
              </td>
              <td>
                <div class="flex flex-wrap items-center justify-end gap-1">
                  <button
                    :if={@pick_interval? and cycle.started_at}
                    id={dom_id <> "-interval"}
                    type="button"
                    phx-click="cycle_interval"
                    phx-value-from={DateTime.to_unix(cycle.started_at, :millisecond)}
                    phx-value-to={cycle.ended_at && DateTime.to_unix(cycle.ended_at, :millisecond)}
                    class="btn btn-ghost btn-xs btn-square text-muted hover:text-base-content"
                    title="Show this cycle's time in the plot"
                    aria-label="Show this cycle's time in the plot"
                  >
                    <.icon name="hero-magnifying-glass-plus-micro" class="size-4" />
                  </button>
                  <span
                    :if={cycle.state == :pending and @live?}
                    class="badge badge-soft badge-info badge-sm gap-1 whitespace-nowrap"
                    data-marker="pending"
                  >
                    <span class="loading loading-spinner loading-xs"></span> fetching data
                  </span>
                  <span
                    :if={cycle.state != :done and not @live?}
                    class="tooltip tooltip-left"
                    data-tip="The recording stopped before this cycle's data was fetched. It is fetched if the recording goes live again."
                  >
                    <span class="badge badge-soft badge-sm whitespace-nowrap" data-marker="unfinished">
                      no data yet
                    </span>
                  </span>
                  <span
                    :if={cycle.truncated}
                    class="tooltip tooltip-left"
                    data-tip="The node's buffer was full: early samples may be missing."
                  >
                    <span
                      class="badge badge-soft badge-warning badge-sm gap-1"
                      data-marker="truncated"
                    >
                      <.icon name="hero-scissors-micro" class="size-3" /> truncated
                    </span>
                  </span>
                  <span
                    :if={incomplete?(cycle)}
                    class="tooltip tooltip-left"
                    data-tip="Some data could not be fetched or stored: a channel failed, or the node started another acquisition before the end of this one was fetched"
                  >
                    <span
                      class="badge badge-soft badge-error badge-sm whitespace-nowrap"
                      data-marker="incomplete"
                    >
                      {incomplete_label(cycle, @expected_roles)}
                    </span>
                  </span>
                  <span
                    :if={cycle.catch_up}
                    class="tooltip tooltip-left"
                    data-tip="Fetched after a reconnect: the node may have started another acquisition in between."
                  >
                    <span class="badge badge-soft badge-sm gap-1" data-marker="catch-up">
                      <.icon name="hero-arrow-path-micro" class="size-3" /> catch-up
                    </span>
                  </span>
                </div>
              </td>
            </tr>
          </tbody>
        </table>
      </div>

      <div :if={@more?} class="mt-3 flex justify-center">
        <button
          type="button"
          id="more-cycles"
          phx-click="more_cycles"
          class="btn btn-sm border-line bg-transparent font-normal"
        >
          Older cycles
        </button>
      </div>
    </section>
    """
  end

  defp incomplete?(cycle), do: cycle.state == :done and not cycle.complete

  defp incomplete_label(cycle, expected_roles) do
    case Map.get(expected_roles, cycle.controller, []) -- (cycle.channel_roles || []) do
      [] -> "incomplete"
      missing -> "missing " <> Enum.join(missing, ", ")
    end
  end

  defp format_duration(%{started_at: %DateTime{} = from, ended_at: %DateTime{} = to}) do
    ms = DateTime.diff(to, from, :millisecond)
    seconds = div(ms, 1000)

    cond do
      ms < 60_000 -> :erlang.float_to_binary(ms / 1000, decimals: 1) <> " s"
      seconds < 3600 -> "#{div(seconds, 60)}:#{pad(rem(seconds, 60))}"
      true -> "#{div(seconds, 3600)}:#{pad(div(rem(seconds, 3600), 60))}:#{pad(rem(seconds, 60))}"
    end
  end

  defp format_duration(_cycle), do: ""

  defp pad(n), do: n |> Integer.to_string() |> String.pad_leading(2, "0")

  defp format_count(nil), do: ""

  defp format_count(n) do
    n
    |> Integer.to_string()
    |> String.reverse()
    |> String.replace(~r/(\d{3})(?=\d)/, "\\1 ")
    |> String.reverse()
  end

  # the SECoP status range of a code, for its colour
  defp status_range(code) when code < 100, do: :disabled
  defp status_range(code) when code < 200, do: :idle
  defp status_range(code) when code < 300, do: :warning
  defp status_range(code) when code < 400, do: :busy
  defp status_range(_code), do: :error
end
