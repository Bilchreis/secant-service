defmodule SecantServiceWeb.SystemView.History.Source do
  @moduledoc """
  What a historical system view (`SecantServiceWeb.NodeBrowserLive.System`) shows
  the history of: a system of one recorded session
  (`SecantServiceWeb.SystemView.History.Session`), or a run of a distributed system
  (`SecantServiceWeb.SystemView.History.Run`).

  The page keeps the timeline, the chosen time and playback. The source knows the
  `range` they move in and gives the `view` at a time.
  """

  alias SecantServiceWeb.RecordedSystems
  alias SecantServiceWeb.SessionInterval
  alias SecantServiceWeb.SystemView.Context
  alias SecantServiceWeb.SystemView.History

  @type t :: struct()

  @typedoc """
  The view at a time.

    * `match` and its `pages` (`SecantServiceWeb.Systems.view_pages/1`), or nil and
      the `reason`: `{:problems, [text]}`, `{:lacking, lacking}`
      (`SecantServiceWeb.Systems.lacking/2`) or `:no_view`;
    * `sys`: the context without values;
    * `ids`: the parameters to read, and `slots` where their values go;
    * `away`: the nodes without a recording at the time;
    * `entry`: what the menu of subsystems lists
      (`SecantServiceWeb.SystemNav.node_entries/5`);
    * `known`: put in by the page, the time shown and the readings of `ids` at it.

  A source may keep more.
  """
  @type view :: %{
          optional(atom()) => term(),
          match: map() | nil,
          pages: [map()] | nil,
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
  What is known where there is no history: the row of the list of recorded systems
  to go `back` to, and what the view lacks (`SecantServiceWeb.Systems.lacking/2`).
  """
  @type unavailable :: %{
          optional(:back) => RecordedSystems.key() | nil,
          optional(:lacking) => list() | nil
        }

  @doc "The history that the `params` of an address name, or why there is none."
  @callback open(params :: map()) ::
              {:ok, opened()} | {:error, status :: atom(), unavailable()}

  @doc """
  The function that reads the state at a time, for `shown/2`. It runs in a task, so
  it holds only what it needs, and raises when something cannot be read.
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
