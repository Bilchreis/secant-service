defmodule SecantServiceWeb.ClientSubscription do
  @moduledoc """
  The subscription of a long-running process to the SECoP client's PubSub,
  which restarts with the node runtime and forgets its subscribers.

  `subscribe/2` tells whether it succeeded. If not, the process is sent
  `:subscribe_client_pubsub` a little later, on which it calls `subscribe/2`
  again.

  A subscription links the process to the part of the PubSub that holds it.
  That part can also die alone, while the PubSub stays. So the process must
  trap exits, and on an `:EXIT` ask `lost?/1`, whoever it came from. If the
  subscription is lost, it calls `retry/1`, for the same message. Once
  subscribed again it has missed whatever was sent in between: it should read
  again what it follows.
  """

  alias SecantService.ClientEvents

  @retry_ms 100

  @doc """
  Subscribes the calling process to `events`, the most important one last: a
  part of the PubSub that dies in between takes the earlier ones with it, which
  `lost?/1` does not see. Options: `:pubsub` and `:retry_ms`.
  """
  @spec subscribe([ClientEvents.event()], keyword()) :: boolean()
  def subscribe(events, opts \\ []) do
    subscribed? = safe_subscribe(events, Keyword.get(opts, :pubsub, ClientEvents.pubsub()))
    if not subscribed?, do: retry(opts)
    subscribed?
  end

  @doc """
  Whether the calling process has no subscription to `pubsub` (any PubSub)
  left. All of them are lost together.
  """
  @spec lost?(atom()) :: boolean()
  def lost?(pubsub \\ ClientEvents.pubsub()) do
    Registry.keys(pubsub, self()) == []
  rescue
    # it is not there
    ArgumentError -> true
  end

  @doc "Has `:subscribe_client_pubsub` sent to the calling process a little later."
  @spec retry(keyword()) :: :ok
  def retry(opts \\ []) do
    Process.send_after(
      self(),
      :subscribe_client_pubsub,
      Keyword.get(opts, :retry_ms, @retry_ms)
    )

    :ok
  end

  # false when the PubSub is not there, or goes meanwhile
  defp safe_subscribe(events, pubsub) do
    ClientEvents.subscribe(events, pubsub) == :ok
  rescue
    ArgumentError -> false
  catch
    :exit, _reason -> false
  end
end
