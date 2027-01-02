defmodule SecantServiceWeb.Components.ModuleIndicator do
  @moduledoc "Shows a module's name and its status, updated with live values."

  use Phoenix.LiveComponent

  require Logger

  alias SecantClient.NodeTable
  alias SecantService.NodeValues
  alias SecantService.Util
  alias SecantServiceWeb.SECoPComponents
  alias SecantServiceWeb.ValueFreshness
  import SecantServiceWeb.Components.ValueFreshness, only: [freshness_wrap: 1]
  import SecantServiceWeb.CoreComponents, only: [icon: 1]
  import SecantServiceWeb.DashboardComponents, only: [status_word: 1]

  @impl true
  def mount(socket) do
    {:ok, socket}
  end

  defp get_status_value(module_name, node_id, status_param) do
    stat_val =
      if status_param != nil do
        stat_val =
          case NodeTable.lookup(
                 {:service, node_id},
                 {:data_report, String.to_existing_atom(module_name), :status}
               ) do
            {:ok, data_report} ->
              data_report

            {:error, _} ->
              Logger.debug(
                "Data report for module #{module_name} and parameter status not found in NodeTable for node #{inspect(node_id)}."
              )

              NodeValues.process_data_report(status_param.name, nil, status_param.datainfo)
          end

        stat_val
      else
        nil
      end

    stat_val
  end

  @impl true
  def update(
        %{
          host: host,
          port: port,
          module_name: module_name,
          highest_if_class: highest_if_class,
          status_param: status_param,
          node_state: node_state,
          indicator_select: indicator_select
        } = assigns,
        socket
      ) do
    node_id = {String.to_charlist(host), port}

    socket =
      socket
      |> assign(:id, assigns.id)
      |> assign(:highest_if_class, highest_if_class)
      |> assign(:status_param, status_param)
      |> assign(:module_name, module_name)
      |> assign(:node_state, node_state)
      |> assign(:node_id, node_id)
      |> assign(:indicator_select, indicator_select)
      |> assign(:now_ms, Map.get(assigns, :now_ms))
      |> assign_new(:status_value, fn -> get_status_value(module_name, node_id, status_param) end)

    {:ok, socket}
  end

  @impl true
  def update(%{value_update: processed_value_update} = _assigns, socket) do
    {:ok, assign(socket, :status_value, processed_value_update)}
  end

  # Live values are only trustworthy while the node is connected and sending
  # updates; otherwise every status shows how stale it is instead.
  defp offline_parts(:paused), do: {"bg-st-off", "text-muted", "paused"}
  defp offline_parts(_), do: {"bg-st-off", "text-muted", "offline"}

  defp status_parts(nil), do: {"bg-st-off", "text-muted", nil, nil}

  # The node could not read the status itself (error_update on "status").
  defp status_parts(%{error_report: [error_cls, error_msg | _]}),
    do:
      {"bg-st-error", "text-st-error", "unreadable",
       "The node could not read the status: #{error_cls}: #{error_msg}"}

  defp status_parts(%{stat_color: color, stat_code: code, stat_string: string}) do
    {SECoPComponents.status_to_color(color), SECoPComponents.status_to_text(color),
     to_string(code), string}
  end

  # no status received yet
  defp status_parts(_status_value), do: {"bg-st-off", "text-muted", nil, nil}

  attr :id, :string, required: true
  attr :status_value, :map, default: nil
  attr :node_state, :atom, default: :initialized
  attr :module_name, :string, required: true
  attr :has_status, :boolean, default: true
  attr :now_ms, :integer, default: nil

  @doc "Function component for a module rail row (no LiveComponent wrapper)."
  def rail_indicator(assigns) do
    assigns = assign(assigns, :freshness, ValueFreshness.extract(assigns.status_value))

    ~H"""
    <.rail_row
      id={@id}
      status_value={@status_value}
      node_state={@node_state}
      module_name={@module_name}
      has_status={@has_status}
      freshness={@freshness}
      now_ms={@now_ms}
    />
    """
  end

  attr :id, :string, required: true
  attr :status_value, :map, default: nil
  attr :node_state, :atom, default: :initialized
  attr :layout, :atom, default: :stacked
  attr :has_status, :boolean, default: true
  attr :now_ms, :integer, default: nil

  @doc "Function component for a card/inspector status chip (no LiveComponent wrapper)."
  def status_indicator(assigns) do
    assigns = assign(assigns, :freshness, ValueFreshness.extract(assigns.status_value))

    ~H"""
    <.status_chip
      id={@id}
      status_value={@status_value}
      node_state={@node_state}
      layout={@layout}
      has_status={@has_status}
      freshness={@freshness}
      now_ms={@now_ms}
    />
    """
  end

  attr :id, :string, required: true
  attr :status_value, :map, default: nil
  attr :node_state, :atom, default: :initialized
  attr :module_name, :string, required: true
  attr :has_status, :boolean, default: true
  attr :freshness, :map, required: true
  attr :now_ms, :integer, default: nil

  # Row in the module rail: dot, name, status code.
  defp rail_row(assigns) do
    {dot, text, code, string} = status_parts(assigns.status_value)

    {dot, text, code} =
      cond do
        not assigns.has_status -> {"bg-st-off/50", "text-muted", ""}
        assigns.node_state != :initialized -> offline_parts(assigns.node_state)
        true -> {dot, text, code}
      end

    assigns =
      assigns
      |> assign(dot: dot, text: text, code: code, string: string)

    ~H"""
    <.freshness_wrap
      id={"freshness:" <> @id}
      freshness={@freshness}
      readonly={false}
      mode={:live}
      inline={true}
      base_title={@string}
      now_ms={@now_ms}
      class="flex min-w-0 flex-1 items-center gap-2"
    >
      <span class={["size-2 shrink-0 rounded-full", @dot]}></span>
      <span class="min-w-0 flex-1 truncate">{Util.display_name(@module_name)}</span>
      <%!-- a module that is fine needs no more than its dot --%>
      <span
        :if={@code}
        class={["shrink-0 text-xs font-semibold", @text, @code in ["IDLE", "offline"] && "sr-only"]}
      >
        {status_word(@code)}
      </span>
    </.freshness_wrap>
    """
  end

  attr :id, :string, required: true
  attr :status_value, :map, default: nil
  attr :node_state, :atom, default: :initialized
  attr :layout, :atom, default: :stacked
  attr :has_status, :boolean, default: true
  attr :freshness, :map, required: true
  attr :now_ms, :integer, default: nil

  # Status chip for cards and the inspector: dot + code, then the status text.
  defp status_chip(assigns) do
    {dot, text, code, string} = status_parts(assigns.status_value)

    {dot, text, code, string} =
      if assigns.node_state == :initialized do
        {dot, text, code, string}
      else
        {dot, text, code} = offline_parts(assigns.node_state)
        {dot, text, code, string && "last known: " <> string}
      end

    alarm =
      assigns.node_state == :initialized and
        match?(%{stat_color: c} when c in [:warning, :error], assigns.status_value)

    assigns = assign(assigns, dot: dot, text: text, code: code, string: string, alarm: alarm)

    ~H"""
    <.freshness_wrap
      id={"freshness:" <> @id}
      freshness={@freshness}
      readonly={false}
      mode={:live}
      base_title={@string}
      now_ms={@now_ms}
      class={["min-w-0", @layout == :stacked && "truncate"]}
    >
      <span
        :if={@alarm}
        class={[
          "inline-flex items-center gap-1 rounded-full px-2 py-0.5 text-sm font-semibold text-base-100",
          @dot
        ]}
      >
        <.icon name="hero-exclamation-triangle-micro" class="size-3.5" />
        {status_word(@code)}
      </span>
      <span
        :if={!@alarm}
        class={["inline-flex items-center gap-1.5 text-sm font-semibold", @text]}
      >
        <span class={["size-2 rounded-full", @dot]}></span>
        {status_word(@code) || "No data yet"}
      </span>
      <span :if={@layout == :stacked and @string not in [nil, ""]} class="text-sm text-muted">
        · {@string}
      </span>
    </.freshness_wrap>
    """
  end

  @impl true
  def render(assigns) do
    assigns =
      assigns
      |> assign(:freshness, ValueFreshness.extract(assigns.status_value))
      |> assign(:has_status, assigns.status_param != nil)

    ~H"""
    <div class="contents">
      <%= case @indicator_select do %>
        <% :outer -> %>
          <.rail_row
            id={@id}
            status_value={@status_value}
            node_state={@node_state}
            module_name={@module_name}
            has_status={@has_status}
            freshness={@freshness}
            now_ms={@now_ms}
          />
        <% :inner -> %>
          <.status_chip
            id={@id}
            status_value={@status_value}
            node_state={@node_state}
            layout={:stacked}
            has_status={@has_status}
            freshness={@freshness}
            now_ms={@now_ms}
          />
        <% :compact -> %>
          <.status_chip
            id={@id}
            status_value={@status_value}
            node_state={@node_state}
            layout={:inline}
            has_status={@has_status}
            freshness={@freshness}
            now_ms={@now_ms}
          />
      <% end %>
    </div>
    """
  end
end
