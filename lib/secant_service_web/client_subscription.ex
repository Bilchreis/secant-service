defmodule SecantServiceWeb.ClientSubscription do
  @moduledoc """
  The subscription of a long-running process to the SECoP client's PubSub,
  which restarts with the node runtime and forgets its subscribers.

  `subscribe/2` monitors the PubSub and returns the monitor, or nil when it
  is not running. The process is then sent `:subscribe_client_pubsub` a
  little later, on which it calls `subscribe/2` again. On the monitor's
  `:DOWN` it calls `retry/1`, for the same message.

  A subscription links the process to the PubSub, so it must trap exits, and
  once subscribed again it has missed whatever was sent in between: it should
  read again what it follows.
  """

  @pubsub :secant_client_pubsub
  @retry_ms 100

  @doc """
  Subscribes the calling process to `topic`. Options: `:pubsub` and
  `:retry_ms`.
  """
  @spec subscribe(String.t(), keyword()) :: reference() | nil
  def subscribe(topic, opts \\ []) do
    pubsub = Keyword.get(opts, :pubsub, @pubsub)

    with pid when is_pid(pid) <- Process.whereis(pubsub),
         ref = Process.monitor(pid),
         {:subscribed, _ref} <- {safe_subscribe(pubsub, topic), ref} do
      ref
    else
      {:error, ref} ->
        Process.demonitor(ref, [:flush])
        retry(opts)

      nil ->
        retry(opts)
    end
  end

  @doc "Has `:subscribe_client_pubsub` sent to the calling process a little later."
  @spec retry(keyword()) :: nil
  def retry(opts \\ []) do
    Process.send_after(
      self(),
      :subscribe_client_pubsub,
      Keyword.get(opts, :retry_ms, @retry_ms)
    )

    nil
  end

  # the PubSub can go between finding it and subscribing
  defp safe_subscribe(pubsub, topic) do
    case Phoenix.PubSub.subscribe(pubsub, topic) do
      :ok -> :subscribed
      _ -> :error
    end
  rescue
    ArgumentError -> :error
  catch
    :exit, _reason -> :error
  end
end
