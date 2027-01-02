defmodule SecantServiceWeb.Components.ParameterValueDisplay do
  @moduledoc "Shows a parameter's live value and the form to change it."

  use Phoenix.LiveComponent

  require Logger

  alias Phoenix.LiveView.JS
  alias SecantClient.NodeTable
  alias SecantService.NodeControl
  alias SecantService.Util
  alias SecantServiceWeb.InFlight
  import SecantServiceWeb.CoreComponents

  import SecantServiceWeb.Components.ParameterFormFieldComponents
  import SecantServiceWeb.Components.ValueDisplay
  import SecantServiceWeb.Components.ValueFreshness, only: [freshness_wrap: 1]
  alias SecantService.NodeValues
  alias SecantServiceWeb.ValueFormat
  alias SecantServiceWeb.ValueFreshness

  @card_freshness_params ~w(value status target)

  @impl true
  def mount(socket) do
    {:ok, socket}
  end

  defp get_parameter_value(module_name, node_id, parameter) do
    case NodeTable.lookup(
           {:service, node_id},
           {:data_report, String.to_existing_atom(module_name),
            String.to_existing_atom(parameter.name)}
         ) do
      {:ok, data_report} ->
        data_report

      {:error, :notfound} ->
        Logger.debug(
          "Data report for module #{module_name} and parameter #{parameter.name} not found in NodeTable for node #{inspect(node_id)}."
        )

        NodeValues.process_data_report(parameter.name, nil, parameter.datainfo)

      {:error, :table_not_found} ->
        Logger.debug(
          "ETS table not found for node #{inspect(node_id)}, likely during reconnection. Returning nil."
        )

        NodeValues.process_data_report(parameter.name, nil, parameter.datainfo)
    end
  end

  @impl true
  def update(
        %{
          class: class,
          host: host,
          port: port,
          module_name: module_name,
          parameter: parameter,
          location: location,
          id_str: id_str
        } = assigns,
        socket
      ) do
    variant = Map.get(assigns, :variant, :row)
    now_ms = Map.get(assigns, :now_ms)

    # The parent re-renders these components whenever its own assigns change
    # (e.g. selecting another module). Only (re)initialise forms on first
    # mount or when the parameter itself changed, so text typed into a Set
    # field is not wiped by unrelated re-renders.
    if socket.assigns[:parameter] && socket.assigns.parameter.id == parameter.id do
      {:ok,
       socket |> assign(:class, class) |> assign(:variant, variant) |> assign(:now_ms, now_ms)}
    else
      {:ok,
       init(socket, host, port, module_name, parameter, location, id_str, class, variant, now_ms)}
    end
  end

  @impl true
  def update(%{pollinterval_update: processed}, socket) do
    {:ok, assign(socket, :pollinterval_ms, ValueFreshness.pollinterval_ms(processed))}
  end

  @impl true
  def update(%{value_update: current} = _assigns, socket) do
    socket =
      case current do
        %{error_report: [error_cls, error_msg | qualifiers]} ->
          Logger.warning("Error Update: #{error_cls}, #{error_msg}, #{inspect(qualifiers)}")
          assign_current(socket, current)

        %{data_report: [_, _]} ->
          assign_current(socket, current)

        _ ->
          Logger.warning("Malformed datareport received: #{inspect(current)}")
          socket
      end

    {:ok, socket}
  end

  def update(%{set_result: result, unsigned_params: unsigned_params}, socket) do
    InFlight.release(op_key(unsigned_params))
    form_key = form_key(unsigned_params["form_type"])
    form = Map.fetch!(socket.assigns, form_key)
    datainfo = socket.assigns.parameter.datainfo

    socket =
      case result do
        {:changed, _module, _parameter, [value, qualifiers]} ->
          updated_form =
            if form_key == :modal_form do
              build_modal_form(form.params, value, datainfo)
            else
              {:ok, str_value} = Jason.encode(value)
              unsigned_params = Map.put(unsigned_params, "value", str_value)
              NodeControl.validate(unsigned_params, datainfo, form)
            end

          socket
          |> assign(:parameter_value, value)
          |> assign(:parameter_qualifiers, if(is_map(qualifiers), do: qualifiers, else: %{}))
          |> assign(:parameter_received_at, System.system_time(:millisecond))
          |> then(&if(&1.assigns.draft_dirty, do: &1, else: assign(&1, form_key, updated_form)))
          |> assign(:set_feedback, {:ok, set_summary(value, datainfo)})

        {:error, message_type, specifier, error_class, error_message, _} ->
          Logger.error(
            "Error setting parameter #{unsigned_params["parameter"]}: #{message_type}, #{specifier}, #{error_class}, #{error_message}"
          )

          socket
          |> assign(form_key, %{form | errors: [value: {"#{error_class}, #{error_message}", []}]})
          |> assign(:set_feedback, {:error, "Rejected by node: #{error_class}"})

        {:error, reason} when reason in [:disconnected, :uninitialized, :not_connected] ->
          assign(socket, :set_feedback, {:error, "Not sent: node not connected"})

        other ->
          Logger.error(
            "Setting parameter #{unsigned_params["parameter"]} failed: #{inspect(other)}"
          )

          assign(
            socket,
            :set_feedback,
            {:error,
             "No answer from node — the value may or may not have been applied; check the target"}
          )
      end

    {:ok, assign(socket, :set_pending, false)}
  end

  defp form_key("modal"), do: :modal_form
  defp form_key(_), do: :set_form

  defp blank?(nil), do: true
  defp blank?(value) when is_binary(value), do: String.trim(value) == ""
  defp blank?(_), do: false

  defp exact_title(value, %{datainfo: datainfo}),
    do: ValueFormat.exact_title(value, datainfo, ValueFormat.short(value, datainfo))

  defp set_summary(value, datainfo),
    do: "Accepted: " <> ValueFormat.short(value, datainfo, :exact)

  @impl true
  def handle_event("validate_parameter", unsigned_params, socket) do
    # the user is editing again; the pending Set's reply must not replace this draft
    socket = if socket.assigns.set_pending, do: assign(socket, :draft_dirty, true), else: socket

    updated_socket =
      case unsigned_params["form_type"] do
        "simple" ->
          updated_set_form =
            NodeControl.validate(
              unsigned_params,
              socket.assigns.parameter.datainfo,
              socket.assigns.set_form
            )

          socket
          |> assign(:set_form, updated_set_form)
          |> assign(:set_feedback, nil)

        "modal" ->
          updated_modal_form =
            NodeControl.validate_modal(
              unsigned_params,
              socket.assigns.parameter.datainfo,
              socket.assigns.modal_form
            )

          socket
          |> assign(:modal_form, updated_modal_form)
          |> assign(:modal_dirty, true)
          |> assign(:set_feedback, nil)

        _ ->
          socket
      end

    {:noreply, updated_socket}
  end

  def handle_event("set_parameter", _unsigned_params, %{assigns: %{set_pending: true}} = socket) do
    {:noreply, socket}
  end

  def handle_event(
        "set_parameter",
        _unsigned_params,
        %{assigns: %{parameter: %{readonly: true}}} = socket
      ) do
    {:noreply, assign(socket, :set_feedback, {:error, "This parameter is read-only"})}
  end

  def handle_event("set_parameter", unsigned_params, socket) do
    # What to change comes from the component's own assigns, never from client params.
    unsigned_params = Map.merge(unsigned_params, target_params(socket))
    form_key = form_key(unsigned_params["form_type"])
    form = Map.fetch!(socket.assigns, form_key)

    validated_form =
      if form_key == :modal_form do
        NodeControl.validate_modal_submit(
          unsigned_params,
          socket.assigns.parameter.datainfo,
          form,
          blank_error: "Enter a value"
        )
      else
        if blank?(unsigned_params["value"]) do
          %{form | errors: [value: {"Enter a value", []}]}
        else
          NodeControl.validate(unsigned_params, socket.assigns.parameter.datainfo, form)
        end
      end

    if validated_form.errors != [] do
      {:noreply, socket |> assign(form_key, validated_form) |> assign(:set_feedback, nil)}
    else
      not_pretty_value = Jason.decode!(validated_form.params["value"]) |> Jason.encode!()
      unsigned_params = Map.put(unsigned_params, "value", not_pretty_value)

      if InFlight.claim(op_key(unsigned_params)) do
        {:noreply, start_change(socket, form_key, validated_form, unsigned_params)}
      else
        {:noreply,
         assign(
           socket,
           :set_feedback,
           {:error, "Another change to this parameter is still being sent"}
         )}
      end
    end
  end

  def handle_event("close_parameter_value_modal", _params, socket) do
    {:noreply, assign(socket, show_parameter_value_modal: false)}
  end

  def handle_event("open_parameter_value_modal", _params, socket) do
    socket =
      if not socket.assigns[:modal_dirty] and not is_nil(socket.assigns.parameter_value) do
        modal_form =
          build_modal_form(
            socket.assigns.modal_form.params,
            socket.assigns.parameter_value,
            socket.assigns.parameter.datainfo
          )

        assign(socket, :modal_form, modal_form)
      else
        socket
      end

    {:noreply, assign(socket, show_parameter_value_modal: true)}
  end

  # ---------------------------------------------------------------------------
  # Render
  # ---------------------------------------------------------------------------

  defp set_button_class({:ok, _}), do: "border-st-idle text-st-idle"
  defp set_button_class({:error, _}), do: "border-st-error text-st-error"

  defp set_button_class(_),
    do: "border-primary text-ink hover:bg-primary hover:text-primary-content"

  attr :feedback, :any, required: true
  attr :pending, :boolean, required: true
  attr :id, :string, required: true

  # Result of the last Set, kept until the user edits the field again.
  # Announced to screen readers; acceptance is not the same as the measured
  # value reaching the target, so it says "Accepted", not "done".
  defp set_feedback(assigns) do
    ~H"""
    <div id={@id} role="status" aria-live="polite" class="min-h-0 font-mono text-xs">
      <%= cond do %>
        <% @pending -> %>
          <span class="inline-flex items-center gap-1.5 text-muted">
            <span class="loading loading-spinner loading-xs"></span> Sending to node…
          </span>
        <% match?({:ok, _}, @feedback) -> %>
          <span class="inline-flex items-center gap-1 text-st-idle">
            <.icon name="hero-check-micro" class="size-3.5" />{elem(@feedback, 1)}
          </span>
        <% match?({:error, _}, @feedback) -> %>
          <span class="inline-flex items-center gap-1 text-st-error">
            <.icon name="hero-exclamation-triangle-micro" class="size-3.5" />{elem(@feedback, 1)}
          </span>
        <% true -> %>
      <% end %>
    </div>
    """
  end

  @impl true
  def render(assigns) do
    freshness =
      ValueFreshness.extract(
        Map.get(assigns, :parameter_qualifiers, %{}),
        Map.get(assigns, :parameter_received_at)
      )

    pollinterval_ms = Map.get(assigns, :pollinterval_ms)
    card_surface? = assigns.location == "module_dash"
    show_card_age? = not card_surface? or assigns.parameter.name in @card_freshness_params
    status_param? = assigns.parameter.name == "status"

    assigns =
      assigns
      |> assign(:writable, not assigns.parameter.readonly)
      |> assign(:size, if(assigns.variant == :hero, do: :lg, else: :md))
      |> assign(:freshness, freshness)
      |> assign(:threshold_ms, ValueFreshness.threshold_ms(pollinterval_ms))
      |> assign(:stale_eligible?, assigns.parameter.readonly and not status_param?)
      |> assign(:show_card_age?, show_card_age?)
      |> assign(:show_age?, show_card_age? and not status_param?)
      |> assign(
        :modal_value_errors,
        if(assigns.modal_form,
          do: Enum.map(assigns.modal_form[:value].errors, &translate_error/1),
          else: []
        )
      )

    ~H"""
    <div class={["min-w-0", @class]}>
      <%= if @variant == :target do %>
        <div class="flex items-baseline justify-between gap-2 text-xs text-muted">
          <span class="text-sm">Target</span>
          <.freshness_wrap
            id={"freshness:" <> @id_str}
            freshness={@freshness}
            datainfo={@parameter.datainfo}
            readonly={false}
            threshold_ms={@threshold_ms}
            mode={:live}
            show_age={false}
            show_dev={true}
            inline={true}
            base_title={
              Enum.join(
                ["current target" | List.wrap(exact_title(@parameter_value, @parameter))],
                ": "
              )
            }
            now_ms={@now_ms}
            class="truncate text-sm font-semibold text-base-content tabular-nums"
          >
            {ValueFormat.short(@parameter_value, @parameter.datainfo)}
          </.freshness_wrap>
        </div>
      <% else %>
        <.freshness_wrap
          id={"freshness:" <> @id_str}
          freshness={@freshness}
          datainfo={@parameter.datainfo}
          readonly={@stale_eligible?}
          threshold_ms={@threshold_ms}
          mode={:live}
          show_age={@show_age?}
          show_dev={@show_card_age?}
          base_title={exact_title(@parameter_value, @parameter)}
          now_ms={@now_ms}
        >
          <.value_block
            id={"value:" <> @id_str}
            value={@parameter_value}
            datainfo={@parameter.datainfo}
            qualifiers={@parameter_qualifiers}
            size={@size}
          />
        </.freshness_wrap>
      <% end %>

      <div
        :if={@parameter_error != nil}
        class="mt-1 rounded border border-st-error/50 px-2 py-1 font-mono text-xs text-st-error"
      >
        {Enum.at(@parameter_error, 0)}: {Enum.at(@parameter_error, 1)}
      </div>

      <.form
        :if={@writable and @variant != :hero}
        for={@set_form}
        id={"set-form:" <> @id_str}
        phx-submit="set_parameter"
        phx-change="validate_parameter"
        phx-target={@myself}
        class="form-row mt-1.5 flex items-start gap-1.5"
      >
        <input
          type="hidden"
          name="form_type"
          value={Phoenix.HTML.Form.input_value(@set_form, :form_type)}
        />
        <input type="hidden" name="port" value={Phoenix.HTML.Form.input_value(@set_form, :port)} />
        <input type="hidden" name="host" value={Phoenix.HTML.Form.input_value(@set_form, :host)} />
        <input
          type="hidden"
          name="location"
          value={Phoenix.HTML.Form.input_value(@set_form, :location)}
        />
        <input type="hidden" name="module" value={Phoenix.HTML.Form.input_value(@set_form, :module)} />
        <input type="hidden" name="parameter" value={@parameter.name} />
        <%= case @parameter.datainfo["type"] do %>
          <% "enum" -> %>
            <.input_enum
              id={"form:" <> to_string(@parameter.id) <> @location}
              datainfo={@parameter.datainfo}
              location={@location}
              modal_form={@set_form}
              parameter_id={to_string(@parameter.id)}
              show_tooltip={false}
              name={"New #{@parameter.name} for #{@module_name}"}
              prompt={if is_nil(@parameter_value), do: "choose…", else: nil}
              class="select-sm w-full font-mono text-xs"
            />
          <% "bool" -> %>
            <%!-- an explicit choice: typing JSON true/false is easy to get wrong --%>
            <.input
              name="value"
              type="select"
              field={@set_form[:value]}
              options={[{"true", "true"}, {"false", "false"}]}
              prompt="choose…"
              aria-label={"New #{@parameter.name} for #{@module_name}"}
              disabled={@set_pending}
              id={"form:" <> to_string(@parameter.id) <> @location}
              class="select select-sm w-full font-mono text-xs"
            />
          <% _ -> %>
            <.input
              name="value"
              type="text"
              field={@set_form[:value]}
              placeholder={set_placeholder(@parameter.datainfo)}
              aria-label={"New #{@parameter.name} for #{@module_name}"}
              readonly={@set_pending}
              phx-debounce="400"
              autocomplete="off"
              id={"form:" <> to_string(@parameter.id) <> @location}
              class="input input-sm w-full font-mono text-xs placeholder:text-muted"
            />
        <% end %>
        <button
          type="submit"
          disabled={@set_pending}
          aria-label={"Set #{@parameter.name} of #{@module_name}"}
          class={[
            "btn btn-sm shrink-0 border bg-transparent font-semibold",
            set_button_class(@set_feedback)
          ]}
        >
          {if @set_pending, do: "Setting…", else: "Set"}
        </button>
        <button
          :if={@is_composite}
          type="button"
          phx-click="open_parameter_value_modal"
          phx-target={@myself}
          class="btn btn-sm btn-ghost shrink-0 border border-line"
          title="Edit field by field"
        >
          Edit…
        </button>
      </.form>
      <.set_feedback
        :if={@writable and @variant != :hero}
        id={"set-feedback:" <> @id_str}
        feedback={@set_feedback}
        pending={@set_pending}
      />

      <.modal
        :if={@writable and @is_composite and @variant != :hero}
        id={"modal_" <> to_string(@parameter.id) <> @location}
        title={"Set " <> Util.display_name(@parameter.name) <> " of " <> Util.display_name(@module_name)}
        show={@show_parameter_value_modal}
        on_cancel={JS.push("close_parameter_value_modal", target: @myself)}
      >
        <.form
          for={@modal_form}
          id={"set-modal-form:" <> @id_str}
          phx-submit="set_parameter"
          phx-change="validate_parameter"
          phx-target={@myself}
        >
          <input
            type="hidden"
            name="form_type"
            value={Phoenix.HTML.Form.input_value(@modal_form, :form_type)}
          />
          <input type="hidden" name="port" value={Phoenix.HTML.Form.input_value(@modal_form, :port)} />
          <input type="hidden" name="host" value={Phoenix.HTML.Form.input_value(@modal_form, :host)} />
          <input
            type="hidden"
            name="location"
            value={Phoenix.HTML.Form.input_value(@modal_form, :location)}
          />
          <input
            type="hidden"
            name="module"
            value={Phoenix.HTML.Form.input_value(@modal_form, :module)}
          />

          <div class="max-h-[50vh] overflow-y-auto">
            <.input_parameter
              datainfo={@parameter.datainfo}
              modal_form={@modal_form}
              parameter_id={to_string(@parameter.id)}
              location={@location}
            />
          </div>

          <input type="hidden" name="parameter" value={@parameter.name} />
          <div class="mt-2 text-xs text-muted">JSON preview</div>
          <div class="[&>.fieldset]:mb-0">
            <.input
              id={to_string(@parameter.id) <> @location <> "_preview"}
              name="value"
              type="textarea"
              aria-label="JSON preview"
              value={Phoenix.HTML.Form.input_value(@modal_form, :value)}
              rows="6"
              class={
                if(@modal_value_errors != [],
                  do: "textarea w-full font-mono text-xs textarea-error",
                  else: "textarea w-full font-mono text-xs"
                )
              }
            />
          </div>
          <div class="mt-1 min-h-5" role="status" aria-live="polite">
            <p
              :for={msg <- @modal_value_errors}
              class="flex items-center gap-1.5 text-xs text-st-error"
            >
              <.icon name="hero-exclamation-circle-mini" class="size-4 flex-none" />
              {msg}
            </p>
          </div>
          <div class="mt-2 flex items-center gap-3">
            <button type="submit" class="btn btn-sm btn-primary" disabled={@set_pending}>
              {if @set_pending, do: "Setting…", else: "Set"}
            </button>
            <.set_feedback
              id={"set-feedback-modal:" <> @id_str}
              feedback={@set_feedback}
              pending={@set_pending}
            />
          </div>
        </.form>
      </.modal>
    </div>
    """
  end

  attr :id_str, :string, required: true
  attr :parameter, :map, required: true
  attr :value_map, :map, default: nil
  attr :pollinterval_ms, :integer, default: nil
  attr :class, :string, default: ""
  attr :now_ms, :integer, default: nil

  @doc """
  Function component for read-only `:hero` card value displays on the live
  dashboard. Renders the exact same freshness wrapper, value block, and error
  banner as `ParameterValueDisplay` without per-card LiveComponent overhead.
  """
  def hero_display(assigns) do
    current = assigns.value_map
    {value, error, freshness} = extract_current(current)
    status_param? = assigns.parameter.name == "status"
    show_card_age? = assigns.parameter.name in @card_freshness_params

    assigns =
      assigns
      |> assign(:parameter_value, value)
      |> assign(:parameter_error, error)
      |> assign(:parameter_qualifiers, freshness.qualifiers)
      |> assign(:freshness, freshness)
      |> assign(:threshold_ms, ValueFreshness.threshold_ms(assigns.pollinterval_ms))
      |> assign(:stale_eligible?, assigns.parameter.readonly and not status_param?)
      |> assign(:show_card_age?, show_card_age?)
      |> assign(:show_age?, show_card_age? and not status_param?)

    ~H"""
    <div class={["min-w-0", @class]}>
      <.freshness_wrap
        id={"freshness:" <> @id_str}
        freshness={@freshness}
        datainfo={@parameter.datainfo}
        readonly={@stale_eligible?}
        threshold_ms={@threshold_ms}
        mode={:live}
        show_age={@show_age?}
        show_dev={@show_card_age?}
        base_title={exact_title(@parameter_value, @parameter)}
        now_ms={@now_ms}
      >
        <.value_block
          id={"value:" <> @id_str}
          value={@parameter_value}
          datainfo={@parameter.datainfo}
          qualifiers={@parameter_qualifiers}
          size={:lg}
        />
      </.freshness_wrap>

      <div
        :if={@parameter_error != nil}
        class="mt-1 rounded border border-st-error/50 px-2 py-1 font-mono text-xs text-st-error"
      >
        {Enum.at(@parameter_error, 0)}: {Enum.at(@parameter_error, 1)}
      </div>
    </div>
    """
  end

  defp extract_current(current) do
    value =
      case current do
        %{data_report: [v, _qualifiers]} -> v
        _ -> nil
      end

    error =
      case current do
        %{error_report: [error_cls, error_msg | _]} -> [error_cls, error_msg]
        _ -> nil
      end

    {value, error, ValueFreshness.extract(current)}
  end

  # The current value of the parameter, as NodeValues keeps it: the latest
  # reading, its qualifiers and receive time, and the error reported after it,
  # if any. Both are shown, the same way on mount and on a live update.
  defp assign_current(socket, current) do
    {value, error, freshness} = extract_current(current)

    assign(socket,
      parameter_value: value,
      parameter_error: error,
      parameter_qualifiers: freshness.qualifiers,
      parameter_received_at: Map.get(current || %{}, :received_at)
    )
  end

  defp get_module_pollinterval_ms(module_name, node_id) do
    case NodeTable.lookup(
           {:service, node_id},
           {:data_report, String.to_existing_atom(module_name), :pollinterval}
         ) do
      {:ok, processed} -> ValueFreshness.pollinterval_ms(processed)
      _ -> nil
    end
  rescue
    ArgumentError -> nil
  end

  defp init(socket, host, port, module_name, parameter, location, id_str, class, variant, now_ms) do
    node_id = {String.to_charlist(host), port}

    val_map = get_parameter_value(module_name, node_id, parameter)
    pollinterval_ms = get_module_pollinterval_ms(module_name, node_id)

    socket = assign_current(socket, val_map)

    writable = not parameter.readonly and variant != :hero
    is_composite = parameter.datainfo["type"] in ["struct", "tuple"]

    base_form =
      if writable do
        %{
          "location" => "#{location}",
          "host" => to_string(host),
          "port" => Integer.to_string(port),
          "parameter" => parameter.name,
          "module" => module_name,
          "form_type" => "simple"
        }
      end

    set_form =
      if writable do
        value =
          case {parameter.datainfo["type"], socket.assigns.parameter_value} do
            {"enum", nil} -> ""
            {"enum", val} -> Jason.encode!(val, pretty: true)
            _ -> nil
          end

        base_form |> Map.put("value", value) |> to_form()
      end

    modal_form =
      if writable and is_composite do
        build_modal_form(base_form, socket.assigns.parameter_value, parameter.datainfo)
      end

    socket
    |> assign(:parameter, parameter)
    |> assign(:module_name, module_name)
    |> assign(:node_id, node_id)
    |> assign(:host, host)
    |> assign(:port, port)
    |> assign(:class, class)
    |> assign(:variant, variant)
    |> assign(:set_form, set_form)
    |> assign(:modal_form, modal_form)
    |> assign(:modal_dirty, false)
    |> assign(:location, location)
    |> assign(:show_parameter_value_modal, false)
    |> assign(:is_composite, is_composite)
    |> assign(:set_pending, false)
    |> assign(:draft_dirty, false)
    |> assign(:set_feedback, nil)
    |> assign(:pollinterval_ms, pollinterval_ms)
    |> assign(:now_ms, now_ms)
    |> assign(:id_str, id_str)
  end

  defp build_modal_form(base_params, value, datainfo) do
    encoded = if is_nil(value), do: "", else: Jason.encode!(value, pretty: true)
    flat_map = NodeControl.flatten_value(value, datainfo)

    base_params
    |> Map.take(["location", "host", "port", "parameter", "module"])
    |> Map.merge(%{"form_type" => "modal", "value" => encoded})
    |> Map.merge(flat_map)
    |> to_form()
  end

  defp set_placeholder(datainfo) do
    case {ValueFormat.limits(datainfo), ValueFormat.unit(datainfo)} do
      {nil, ""} when is_map_key(datainfo, "members") -> "new value"
      {nil, ""} -> "new value (#{ValueFormat.type_label(datainfo)})"
      {nil, unit} -> "new value [#{unit}]"
      {limits, unit} -> String.trim("#{limits} #{unit}")
    end
  end

  defp target_params(socket) do
    %{
      "host" => to_string(socket.assigns.host),
      "port" => to_string(socket.assigns.port),
      "module" => socket.assigns.module_name,
      "parameter" => socket.assigns.parameter.name
    }
  end

  defp op_key(params),
    do: {:set, params["host"], params["port"], params["module"], params["parameter"]}

  defp start_change(socket, form_key, validated_form, unsigned_params) do
    # The node may take a while to answer (or not answer at all); never
    # block the dashboard process on it.
    pid = self()
    id = socket.assigns.id_str

    Task.Supervisor.start_child(SecantService.TaskSupervisor, fn ->
      result =
        try do
          NodeControl.change(unsigned_params)
        catch
          kind, reason -> {:exception, Exception.format_banner(kind, reason)}
        end

      send(pid, {:in_flight_done, op_key(unsigned_params)})

      send_update(pid, __MODULE__,
        id: id,
        set_result: result,
        unsigned_params: unsigned_params
      )
    end)

    socket
    |> assign(form_key, validated_form)
    |> assign(:set_pending, true)
    |> assign(:draft_dirty, false)
    |> assign(:set_feedback, nil)
  end
end
