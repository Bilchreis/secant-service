defmodule SecantServiceWeb.DataBrowserLive.Index do
  use SecantServiceWeb, :live_view

  alias SecantService.SecNodes

  import SecantServiceWeb.RecordingsComponents, only: [recordings_header: 1]

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:show_json_modal, false)
      |> assign(:json_content, "")
      |> assign(:json_title, "")
      |> assign(:page_title, "Recordings")
      |> assign(
        :retention_days,
        Application.get_env(:secant_service, :data_retention_days, 30)
      )

    {:ok, socket}
  end

  @impl true
  def handle_params(params, _, socket) do
    state_filter = parse_state_filter(params["state_filter"])

    case list_sec_nodes(params, state_filter, replace_invalid_params?: true) do
      {:ok, {sec_nodes, meta}} ->
        {:noreply,
         assign(socket, %{sec_nodes: sec_nodes, meta: meta, state_filter: state_filter})}

      {:error, meta} ->
        valid_path =
          AshPagify.Components.build_path(~p"/browse?state_filter=#{state_filter}", meta.params)

        {:noreply, push_navigate(socket, to: valid_path)}
    end
  end

  @impl true
  def handle_event("filter_state", %{"state" => state}, socket) do
    {:noreply, push_patch(socket, to: ~p"/browse?state_filter=#{state}")}
  end

  @impl true
  def handle_event("toggle_favourite", %{"uuid" => uuid}, socket) do
    with %{} = node <- find_node(socket, uuid),
         {:ok, _updated} <- SecNodes.toggle_sec_node_favourite(node) do
      {:noreply, push_patch(socket, to: current_path(socket))}
    else
      nil -> {:noreply, socket}
      {:error, _error} -> {:noreply, put_flash(socket, :error, "Failed to toggle favourite.")}
    end
  end

  @impl true
  def handle_event("trash_node", %{"uuid" => uuid}, socket) do
    with %{} = node <- find_node(socket, uuid),
         {:ok, _updated} <- SecNodes.trash_sec_node(node) do
      {:noreply,
       socket
       |> put_flash(:info, "Recording moved to the trash.")
       |> push_patch(to: current_path(socket))}
    else
      nil ->
        {:noreply, socket}

      {:error, _error} ->
        {:noreply, put_flash(socket, :error, "Failed to move the recording to the trash.")}
    end
  end

  @impl true
  def handle_event("restore_node", %{"uuid" => uuid}, socket) do
    with %{} = node <- find_node(socket, uuid),
         {:ok, _updated} <- SecNodes.restore_sec_node(node) do
      {:noreply,
       socket
       |> put_flash(:info, "Recording restored.")
       |> push_patch(to: current_path(socket))}
    else
      nil ->
        {:noreply, socket}

      {:error, _error} ->
        {:noreply, put_flash(socket, :error, "Failed to restore the recording.")}
    end
  end

  @impl true
  def handle_event("open_json_modal", %{"uuid" => uuid}, socket) do
    with %{} = node <- find_node(socket, uuid),
         {:ok, %{describe_message: message}} <- SecNodes.get_sec_node_description(uuid) do
      formatted_json = Jason.encode!(message, pretty: true)

      {:noreply,
       assign(socket,
         show_json_modal: true,
         json_content: formatted_json,
         json_title: "JSON Description: #{node.equipment_id} #{node.host}:#{node.port}"
       )}
    else
      nil -> {:noreply, socket}
      {:error, _error} -> {:noreply, put_flash(socket, :error, "Failed to load the description.")}
    end
  end

  @impl true
  def handle_event("close_json_modal", _params, socket) do
    {:noreply, assign(socket, show_json_modal: false)}
  end

  @impl true
  def handle_event("trigger_cleanup", _params, socket) do
    # The trigger's jobs run in the background (queues are not drained outside
    # tests), so there is no result to report yet.
    SecNodes.schedule_cleanup()

    {:noreply,
     socket
     |> put_flash(:info, "Cleanup scheduled. Old recordings move to the trash in the background.")
     |> push_patch(to: current_path(socket))}
  end

  @impl true
  def handle_event("trigger_purge", _params, socket) do
    {:noreply,
     socket
     |> put_flash(:info, "Emptying the trash in the background…")
     |> start_async(:purge_trashed, fn -> SecNodes.purge_trashed_sec_nodes!() end)}
  end

  @impl true
  def handle_async(:purge_trashed, {:ok, %{success: success, failure: failure}}, socket) do
    total = success + failure

    {kind, message} =
      cond do
        failure > 0 ->
          {:error,
           "Emptying the trash finished with #{failure} failure(s); #{success} recording(s) deleted."}

        total > 0 ->
          {:info, "Trash emptied. #{total} recording(s) permanently deleted."}

        true ->
          {:info, "The trash was already empty."}
      end

    {:noreply,
     socket
     |> put_flash(kind, message)
     |> push_patch(to: current_path(socket))}
  end

  def handle_async(:purge_trashed, {:exit, _reason}, socket) do
    {:noreply, put_flash(socket, :error, "Emptying the trash failed.")}
  end

  defp find_node(socket, uuid) do
    Enum.find(socket.assigns.sec_nodes, fn n -> n.uuid == uuid end)
  end

  defp list_sec_nodes(params, state_filter, opts),
    do: SecNodes.browse_sec_nodes(state_filter, params, opts)

  defp parse_state_filter("archived"), do: :archived
  defp parse_state_filter("trashed"), do: :trashed
  defp parse_state_filter("active"), do: :active
  defp parse_state_filter("favourite"), do: :favourite
  defp parse_state_filter(_), do: :all

  defp current_path(socket) do
    state = socket.assigns[:state_filter] || :active
    ~p"/browse?state_filter=#{state}"
  end

  @doc "Datapoint counts with thousands separators, e.g. 47 500."
  def format_count(nil), do: "—"

  def format_count(n) when is_integer(n) do
    n
    |> Integer.to_string()
    |> String.reverse()
    |> String.replace(~r/(\d{3})(?=\d)/, "\\1\u202F")
    |> String.reverse()
  end

  def format_count(n), do: to_string(n)

  defp state_dot_class(:active), do: "bg-st-idle-fill"
  defp state_dot_class(:archived), do: "bg-st-off"
  defp state_dot_class(:trashed), do: "bg-st-warn"
  defp state_dot_class(_), do: "bg-st-off"

  defp state_label(state), do: SecantServiceWeb.DashboardComponents.recording_state_label(state)

  # description is optional in SECoP
  defp description_text(%{description: description}) when description in [nil, ""],
    do: "No description available."

  defp description_text(%{description: description}), do: description

  defp first_line(description) when description in [nil, ""], do: nil
  defp first_line(description), do: description |> String.split("\n", parts: 2) |> hd()
end
