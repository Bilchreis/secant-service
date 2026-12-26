defmodule SecantServiceWeb.SystemView.History.Source do
  @moduledoc """
  What a historical system view (`SecantServiceWeb.NodeBrowserLive.System`)
  shows the history of: a system of one recorded session
  (`SecantServiceWeb.SystemView.History.Session`), or a run of a system
  spread over several nodes (`SecantServiceWeb.SystemView.History.Run`).

  The page keeps the timeline, the chosen time and playback. The source knows
  the `range` they move in and gives the `view` at a time: its match, body and
  values. In a session the view stays the same; in a run it changes with the
  sessions its nodes had.
  """

  alias SecantServiceWeb.RecordedSystems
  alias SecantServiceWeb.SessionInterval
  alias SecantServiceWeb.SystemView.Context
  alias SecantServiceWeb.SystemView.History

  @type t :: struct()

  @typedoc """
  The view at a time. `sys` is the body's context without values. Without a
  body, `reason` says why: `{:problems, [text]}`, `{:lacking, lacking}`
  (`SecantServiceWeb.Systems.lacking/2`) or `:no_view`. `away` are the nodes
  without a recording at the time, `{name, :off | :later}`. `ids` are the
  parameters to read, `slots` where their values go. `known` is the page's:
  the time shown and the readings of `ids` at it. `entry` is what the subsystem
  menu lists then (`SecantServiceWeb.SystemNav.node_entries/5`), nil without
  any. A source may keep more.
  """
  @type view :: %{
          optional(atom()) => term(),
          match: map() | nil,
          body: (map() -> Phoenix.LiveView.Rendered.t()) | nil,
          reason: nil | :no_view | {:problems, [String.t()]} | {:lacking, list()},
          sys: Context.t() | nil,
          slots: [{String.t(), struct()}],
          ids: [integer()],
          away: [{String.t(), :off | :later}],
          entry: map() | nil
        }

  @type opened :: %{
          source: t(),
          range: History.range(),
          view: view(),
          readings: map(),
          at: integer(),
          back: RecordedSystems.key()
        }

  @typedoc """
  What is known where there is no history: the row to go `back` to in the list
  of recorded systems, and what the view lacks
  (`SecantServiceWeb.Systems.lacking/2`).
  """
  @type unavailable :: %{
          optional(:back) => RecordedSystems.key() | nil,
          optional(:lacking) => list() | nil
        }

  @doc "The history that the `params` of an address name, or why there is none."
  @callback open(params :: map()) ::
              {:ok, opened()} | {:error, status :: atom(), unavailable()}

  @doc """
  The function that reads the state at a time, run in a task: it holds only
  what it needs, raises when something cannot be read, and its result goes to
  `shown/2`.
  """
  @callback read(t(), view(), at :: integer()) :: (-> term())

  @doc "The view and the readings of a finished read."
  @callback shown(view(), result :: term()) :: {view(), readings :: map()}

  @doc "Whether the `params` of an address lead to this same history."
  @callback covers?(t(), params :: map()) :: boolean()

  @doc "The track to draw for an interval."
  @callback layout(t(), History.range(), SessionInterval.interval()) :: History.range()

  @doc "The lanes above that track, one per node. Only called while they are shown."
  @callback lanes(t(), History.range(), SessionInterval.interval()) :: list()

  @doc "Subscribes to what changes the link to the live view."
  @callback follow(t()) :: :ok

  @doc "The address of the live view, while there is something live in it."
  @callback live(t()) :: String.t() | nil

  @doc "The same after a `message`, `live` being the last."
  @callback live(t(), message :: term(), live :: String.t() | nil) :: String.t() | nil
end
