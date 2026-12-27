defmodule SecantServiceWeb.SystemView.Runs.Components do
  @moduledoc """
  What the history of a system spread over several nodes shows of its runs
  (`SecantServiceWeb.SystemView.Runs`): a lane per node above the timeline, the
  list of runs, the nodes without a recording at the chosen time, and why there
  is no view then.
  """
  use SecantServiceWeb, :html

  alias SecantServiceWeb.SystemView.History
  alias SecantServiceWeb.SystemView.History.Run
  alias SecantServiceWeb.SystemViewComponents.SystemNav, as: Nav

  @listed_runs 50

  attr :lanes, :list, required: true, doc: "`SecantServiceWeb.SystemView.Runs.lanes/2`"
  attr :range, :map, required: true, doc: "the stretch they cover, that of the cursor's track"
  attr :at, :integer, required: true

  @doc "When each node was recorded, each session leading to its recording."
  def lanes(assigns) do
    ~H"""
    <div id="history-lanes" class="flex flex-col gap-1">
      <div class="max-h-40 overflow-y-auto">
        <div class="relative flex flex-col gap-1">
          <div
            :for={lane <- @lanes}
            data-lane={lane.name}
            class="relative h-4 overflow-hidden rounded bg-base-300/50"
          >
            <.link
              :for={session <- lane.sessions}
              navigate={~p"/browse/node/#{session.uuid}"}
              data-session={session.uuid}
              data-later={session.later?}
              title={"#{lane.name}: open this recording"}
              aria-label={"Open a recording of #{lane.name}"}
              class={[
                "group pointer-events-none absolute inset-y-0 min-w-0.5 focus-visible:outline-2 focus-visible:outline-primary",
                session.later? && "z-10 border-l-2 border-base-content"
              ]}
              style={place(session.start, session.stop, @range.start, @range.end)}
            >
              <%!-- only these take a click: another session can be in a pause of this one --%>
              <span
                :for={{start, stop} <- session.pieces}
                data-piece
                class="pointer-events-auto absolute inset-y-0 min-w-0.5 bg-st-idle-fill/45 transition-colors group-hover:bg-st-idle-fill/70"
                style={place(start, stop, session.start, session.stop)}
              ></span>
            </.link>
            <span class="pointer-events-none absolute inset-y-0 left-1.5 z-20 max-w-full truncate font-mono text-[10px] leading-4">
              {lane.name}
            </span>
          </div>
          <div
            id="history-lanes-cursor"
            class="pointer-events-none absolute inset-y-0 z-20 w-0.5 -translate-x-1/2 bg-primary"
            style={"left: #{percent(@at, @range.start, @range.end)}%"}
          >
          </div>
        </div>
      </div>
      <p class="text-[11px] text-muted">
        A bar is a recording of its node, and a line where the next one begins.
      </p>
    </div>
    """
  end

  # a session or a run that is a single moment
  defp place(_start, _stop, from, to) when to <= from, do: "left: 0%; width: 100%"

  defp place(start, stop, from, to) do
    left = percent(start, from, to)
    # what is at the very end stays inside, as wide as it is at least
    "left: min(#{left}%, 100% - 2px); width: #{Float.round(percent(stop, from, to) - left, 4)}%"
  end

  defp percent(_t, from, to) when to <= from, do: 100.0

  defp percent(t, from, to),
    do: ((t - from) / (to - from) * 100) |> max(0.0) |> min(100.0) |> Float.round(4)

  attr :source, Run, required: true
  attr :query, :list, default: [], doc: "what the addresses of the other runs keep"

  @doc "The runs of the system, and the one before and after that on screen."
  def runs_nav(assigns) do
    %{run: run, runs: runs} = assigns.source
    index = Enum.find_index(runs, &(&1.start == run.start))

    assigns =
      assign(assigns,
        index: index,
        count: length(runs),
        listed: Enum.take(runs, @listed_runs),
        newer: if(index > 0, do: Enum.at(runs, index - 1)),
        older: Enum.at(runs, index + 1)
      )

    ~H"""
    <div id="history-runs" class="join shrink-0">
      <.run_step id="run-previous" run={@older} source={@source} query={@query} label="Previous run">
        <.icon name="hero-chevron-left-micro" class="size-4" />
      </.run_step>
      <div class="dropdown dropdown-end join-item">
        <div
          tabindex="0"
          role="button"
          aria-haspopup="menu"
          class="btn btn-xs join-item border-line bg-transparent font-normal"
        >
          Run {@count - @index} of {@count}
          <.icon name="hero-chevron-down-micro" class="size-3.5 text-muted" />
        </div>
        <ul
          tabindex="-1"
          role="menu"
          class="menu dropdown-content menu-sm z-40 mt-2 max-h-[60vh] w-96 max-w-[90vw] flex-nowrap overflow-y-auto rounded-box border border-line bg-base-100 p-2 shadow-xl"
        >
          <li :for={run <- @listed} role="none">
            <.link
              id={"run-#{run.start}"}
              role="menuitem"
              data-run
              navigate={run_path(@source, run, @query)}
              aria-current={if(run.start == @source.run.start, do: "page")}
              class={[
                "flex flex-col items-start gap-0",
                run.start == @source.run.start && "menu-active"
              ]}
            >
              <span>
                <.local_time id={"run-#{run.start}-start"} at={run.start} />
                · {duration(run.end - run.start)}
              </span>
              <span class="max-w-full truncate font-mono text-[11px] opacity-70">
                {Enum.join(run.nodes, ", ")}
              </span>
            </.link>
          </li>
          <li :if={@count > length(@listed)} class="menu-disabled px-3 py-1 text-xs">
            and {@count - length(@listed)} older: go back run by run from the oldest listed
          </li>
        </ul>
      </div>
      <.run_step id="run-next" run={@newer} source={@source} query={@query} label="Next run">
        <.icon name="hero-chevron-right-micro" class="size-4" />
      </.run_step>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :run, :map, required: true
  attr :source, Run, required: true
  attr :query, :list, required: true
  attr :label, :string, required: true
  slot :inner_block, required: true

  defp run_step(assigns) do
    ~H"""
    <.link
      :if={@run}
      id={@id}
      navigate={run_path(@source, @run, @query)}
      title={@label}
      aria-label={@label}
      class="btn btn-xs btn-square join-item border-line bg-transparent"
    >
      {render_slot(@inner_block)}
    </.link>
    <span
      :if={!@run}
      aria-hidden="true"
      class="btn btn-xs btn-square btn-disabled join-item"
    >
      {render_slot(@inner_block)}
    </span>
    """
  end

  defp run_path(source, run, query),
    do: Run.path(source, [at: History.iso(run.end)] ++ query)

  @doc "A length of time in words, to the minute, and to the second below one."
  def duration(ms) do
    minutes = div(ms, 60_000)

    case {div(minutes, 1440), rem(div(minutes, 60), 24), rem(minutes, 60)} do
      {0, 0, 0} -> "#{div(ms, 1000)} s"
      {0, 0, m} -> "#{m} min"
      {0, h, m} -> "#{h} h #{m} min"
      {d, h, _} -> "#{d} d #{h} h"
    end
  end

  attr :nodes, :list, required: true, doc: "`{name, :off | :later}`"

  @doc "The nodes without a recording at the chosen time."
  def away(assigns) do
    ~H"""
    <span
      :for={{name, why} <- @nodes}
      data-away={name}
      title={
        if(why == :off,
          do: "This node was not recorded at this time: its last values before it are shown",
          else: "This node was first recorded later in this run"
        )
      }
      class="inline-flex items-center gap-1.5 rounded-full border border-dashed border-line px-2.5 py-0.5 text-[11px] text-muted"
    >
      <.icon name="hero-signal-slash-micro" class="sv-offline-icon size-3 shrink-0" />
      <span class="font-mono">{name}</span>
      {if(why == :off, do: "not recorded", else: "not recorded yet")}
    </span>
    """
  end

  attr :reason, :any, required: true, doc: "`t:SecantServiceWeb.SystemView.History.Source.view/0`"

  @doc "Why there is no view at the chosen time."
  def no_view(assigns) do
    ~H"""
    <div id="history-no-view" class="mx-auto max-w-xl py-8 text-center">
      <p class="font-semibold">No view at this time</p>
      <%= case @reason do %>
        <% {:problems, problems} -> %>
          <p class="mt-1 text-sm text-muted">The nodes' parts did not fit together:</p>
          <Nav.problems problems={problems} />
        <% {:lacking, lacking} -> %>
          <Nav.lacking lacking={lacking} nobody="which no node recorded by this time provides" />
        <% _ -> %>
          <p class="mt-1 text-sm text-muted">
            The nodes did not declare this system, or no system definition gives it a view.
          </p>
      <% end %>
    </div>
    """
  end
end
