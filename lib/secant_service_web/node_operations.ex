defmodule SecantServiceWeb.NodeOperations do
  @moduledoc """
  The node operations (parameter changes, commands) a page has sent and still
  waits for. A LiveView that sends some has this module as an `on_mount` hook.

  Of each `t:key/0` one runs at a time, whichever of the page's widgets asks:
  the page holds the key until the operation has ended, with a result or a
  crash. `stop` is never held back.

  An operation runs in a task that is monitored, not linked: once started, it
  is carried out also when the page is closed.
  """

  import Phoenix.LiveView

  alias Phoenix.LiveView.Socket

  @typedoc "`{:set, host, port, module, parameter}` or `{:cmd, host, port, module, command}`"
  @type key :: {:set | :cmd, String.t(), String.t(), String.t(), String.t()}

  def on_mount(:default, _params, _session, socket) do
    {:cont,
     socket
     |> put_private(:node_operations, %{})
     |> attach_hook(:node_operations, :handle_info, &handle_info/2)}
  end

  @doc """
  Starts `job` from a component of the page. `reply` is called in the page's
  process with what the job returned, `{:error, :busy}` if it was not started
  since one of this key is running, or `{:error, :crashed}`.

  The LiveView has to call `flush/1` when it terminates.
  """
  @spec request(key(), (-> term()), (term() -> any())) :: :ok
  def request(key, job, reply) do
    send(self(), {__MODULE__, :start, key, job, reply})
    :ok
  end

  @doc """
  Starts `job` from the page itself. `done` gets the socket and the result as
  for `request/3`, and returns the socket.
  """
  @spec start(Socket.t(), key(), (-> term()), (Socket.t(), term() -> Socket.t())) ::
          {:ok, Socket.t()} | :busy
  def start(socket, key, job, done) do
    running = socket.private.node_operations

    if locks?(key) and Enum.any?(running, fn {_ref, {held, _done}} -> held == key end) do
      :busy
    else
      task = starter().(job)
      {:ok, put_private(socket, :node_operations, Map.put(running, task.ref, {key, done}))}
    end
  end

  @doc """
  Starts what was requested and not yet started. For the page's `terminate/2`:
  the tab can be closed right after the click.
  """
  @spec flush(Socket.t()) :: Socket.t()
  def flush(socket) do
    receive do
      {__MODULE__, :start, _key, _job, _reply} = message ->
        {:halt, socket} = handle_info(message, socket)
        flush(socket)
    after
      0 -> socket
    end
  end

  defp locks?({:cmd, _host, _port, _module, "stop"}), do: false
  defp locks?(_key), do: true

  defp handle_info({__MODULE__, :start, key, job, reply}, socket) do
    done = fn socket, result ->
      reply.(result)
      socket
    end

    case start(socket, key, job, done) do
      {:ok, socket} -> {:halt, socket}
      :busy -> {:halt, done.(socket, {:error, :busy})}
    end
  end

  defp handle_info({ref, result}, socket)
       when is_map_key(socket.private.node_operations, ref) do
    Process.demonitor(ref, [:flush])
    {:halt, finish(socket, ref, result)}
  end

  # the task has logged why
  defp handle_info({:DOWN, ref, :process, _pid, _reason}, socket)
       when is_map_key(socket.private.node_operations, ref),
       do: {:halt, finish(socket, ref, {:error, :crashed})}

  defp handle_info(_message, socket), do: {:cont, socket}

  defp finish(socket, ref, result) do
    {{_key, done}, running} = Map.pop!(socket.private.node_operations, ref)
    socket |> put_private(:node_operations, running) |> done.(result)
  end

  # replaced in tests, to hold an operation before it does anything
  defp starter do
    Application.get_env(
      :secant_service,
      :node_operation_starter,
      &Task.Supervisor.async_nolink(SecantService.TaskSupervisor, &1)
    )
  end
end
