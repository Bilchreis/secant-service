defmodule SecantServiceWeb.ClientSubscription do
  @moduledoc """
  The subscription of a long-running process to the SECoP client's PubSub,
  which restarts with the node runtime and forgets its subscribers.

  The process must

    * call `subscribe/2` again on `:subscribe_client_pubsub`, which it is sent a
      little later when that fails;
    * trap exits, ask `lost?/1` on every `:EXIT`, and call `retry/1` if so: a
      subscription links it to the part of the PubSub that holds it, which can
      also die alone;
    * once subscribed again, read again what it follows, as it missed what was
      sent in between.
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

  @doc "Whether the calling process has no subscription to `pubsub` (any PubSub) left."
  @spec lost?(atom()) :: boolean()
  def lost?(pubsub \\ ClientEvents.pubsub()) do
    Registry.keys(pubsub, self()) == []
  rescue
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
