defmodule SecantServiceWeb.SystemsLive.Forget do
  @moduledoc """
  An `on_mount` hook for the pages that list the nodes of distributed systems
  with `SecantServiceWeb.SystemViewComponents.SystemNav.contributors/1`: it
  handles the buttons there that forget a node or a system
  (`SecantServiceWeb.DistributedSystems`).
  """
  import Phoenix.LiveView

  alias SecantServiceWeb.DistributedSystems

  def on_mount(:default, _params, _session, socket) do
    {:cont,
     socket
     |> attach_hook(:forget, :handle_event, &handle_event/3)
     |> attach_hook(:forgotten, :handle_async, &handle_async/3)}
  end

  # it waits for the database, the page does not
  defp handle_event("forget_node", %{"root" => root, "name" => name}, socket)
       when is_binary(root) and is_binary(name) do
    {:halt,
     start_async(socket, {:forget, name}, fn -> DistributedSystems.forget_node(root, name) end)}
  end

  defp handle_event("forget_system", %{"root" => root}, socket) when is_binary(root),
    do: {:halt, start_async(socket, {:forget, root}, fn -> DistributedSystems.forget(root) end)}

  defp handle_event(_event, _params, socket), do: {:cont, socket}

  # the pages follow the change by themselves
  defp handle_async({:forget, _name}, {:ok, :ok}, socket), do: {:halt, socket}

  defp handle_async({:forget, name}, result, socket) do
    reason =
      case result do
        {:ok, {:error, :connected}} -> "it is connected"
        {:ok, {:error, :not_recording}} -> "this copy of the service does not record"
        {:ok, {:error, :unknown}} -> "it is not known any more"
        _ -> "the database does not answer. Try again later"
      end

    {:halt, put_flash(socket, :error, "#{name} was not forgotten: #{reason}.")}
  end

  defp handle_async(_name, _result, socket), do: {:cont, socket}
end
