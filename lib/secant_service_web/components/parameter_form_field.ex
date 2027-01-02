defmodule SecantServiceWeb.Components.ParameterFormFieldComponents do
  @moduledoc """
  Form inputs for a SECoP value (parameter change or command argument), one per
  SECoP data type, nested for structs and tuples.
  """

  use Phoenix.Component
  import SecantService.Util, only: [is_number_type: 1]
  import SecantServiceWeb.CoreComponents
  alias SecantServiceWeb.ValueFormat

  attr :datainfo, :map, required: true
  attr :modal_form, :map, required: true
  attr :depth, :integer, default: 0
  attr :max_depth, :integer, default: 1
  attr :path, :list, default: ["value"]
  attr :name, :string, default: "Value", doc: "what it is called for who cannot see its label"
  attr :parameter_id, :string, required: true
  attr :location, :string, required: true

  def input_parameter(assigns) do
    ~H"""
    <%= case @datainfo["type"] do %>
      <% "struct" -> %>
        <.input_struct
          datainfo={@datainfo}
          location={@location}
          modal_form={@modal_form}
          depth={@depth}
          max_depth={@max_depth}
          path={@path}
          name={@name}
          parameter_id={@parameter_id}
        />
      <% "tuple" -> %>
        <.input_tuple
          datainfo={@datainfo}
          location={@location}
          modal_form={@modal_form}
          depth={@depth}
          max_depth={@max_depth}
          path={@path}
          name={@name}
          parameter_id={@parameter_id}
        />
      <% type when is_number_type(type) -> %>
        <.input_numeric
          datainfo={@datainfo}
          location={@location}
          modal_form={@modal_form}
          depth={@depth}
          max_depth={@max_depth}
          path={@path}
          name={@name}
          parameter_id={@parameter_id}
        />
      <% "bool" -> %>
        <.input_bool
          datainfo={@datainfo}
          location={@location}
          modal_form={@modal_form}
          depth={@depth}
          max_depth={@max_depth}
          path={@path}
          name={@name}
          parameter_id={@parameter_id}
        />
      <% "enum" -> %>
        <.input_enum
          datainfo={@datainfo}
          location={@location}
          modal_form={@modal_form}
          depth={@depth}
          max_depth={@max_depth}
          path={@path}
          name={@name}
          parameter_id={@parameter_id}
        />
      <% "array" -> %>
        <.input_array
          datainfo={@datainfo}
          location={@location}
          modal_form={@modal_form}
          depth={@depth}
          max_depth={@max_depth}
          path={@path}
          name={@name}
          parameter_id={@parameter_id}
        />
      <% "string" -> %>
        <.input_string
          datainfo={@datainfo}
          location={@location}
          modal_form={@modal_form}
          depth={@depth}
          max_depth={@max_depth}
          path={@path}
          name={@name}
          parameter_id={@parameter_id}
        />
      <% "blob" -> %>
        <span class="text-xs italic text-muted">Blob editing is not supported</span>
      <% "matrix" -> %>
        <span class="text-xs italic text-muted">Matrix editing is not supported</span>
      <% _ -> %>
        <span class="text-xs italic text-muted">Unsupported type</span>
    <% end %>
    """
  end

  attr :datainfo, :map, required: true
  attr :modal_form, :map, required: true
  attr :depth, :integer, default: 0
  attr :max_depth, :integer, default: 1
  attr :path, :list, default: ["value"]
  attr :name, :string, default: "Value", doc: "what it is called for who cannot see its label"
  attr :parameter_id, :string, required: true
  attr :location, :string, required: true

  def input_numeric(assigns) do
    field = Enum.join(assigns.path, ".")
    step = if assigns.datainfo["type"] == "double", do: "any", else: "1"
    unit = ValueFormat.unit(assigns.datainfo)

    assigns =
      assigns
      |> assign(:field, field)
      |> assign(:step, step)
      |> assign(:unit, unit)
      |> assign(:placeholder, numeric_placeholder(assigns.datainfo))
      |> assign(
        :input_id,
        "#{assigns.parameter_id}-#{assigns.location}-#{assigns.modal_form[field].id}"
      )

    ~H"""
    <.input
      id={@input_id}
      aria-label={@name}
      name={@field}
      type="number"
      step={@step}
      placeholder={@placeholder}
      autocomplete="off"
      field={@modal_form[@field]}
      value={Phoenix.HTML.Form.input_value(@modal_form, @field)}
      class="input input-sm w-full font-mono text-xs placeholder:text-muted"
    />
    <span :if={@unit != ""} class="shrink-0 font-mono text-xs text-muted">{@unit}</span>
    <.datainfo_tooltip datainfo={@datainfo} />
    """
  end

  attr :datainfo, :map, required: true
  attr :modal_form, :map, required: true
  attr :depth, :integer, default: 0
  attr :max_depth, :integer, default: 1
  attr :path, :list, default: ["value"]
  attr :name, :string, default: "Value", doc: "what it is called for who cannot see its label"
  attr :parameter_id, :string, required: true
  attr :location, :string, required: true

  def input_string(assigns) do
    field = Enum.join(assigns.path, ".")

    assigns =
      assigns
      |> assign(:field, field)
      |> assign(:placeholder, string_placeholder(assigns.datainfo))
      |> assign(
        :input_id,
        "#{assigns.parameter_id}-#{assigns.location}-#{assigns.modal_form[field].id}"
      )

    ~H"""
    <.input
      id={@input_id}
      aria-label={@name}
      name={@field}
      type="text"
      placeholder={@placeholder}
      autocomplete="off"
      field={@modal_form[@field]}
      value={Phoenix.HTML.Form.input_value(@modal_form, @field)}
      class="input input-sm w-full font-mono text-xs placeholder:text-muted"
    />
    <.datainfo_tooltip datainfo={@datainfo} />
    """
  end

  attr :datainfo, :map, required: true
  attr :modal_form, :map, required: true
  attr :depth, :integer, default: 0
  attr :max_depth, :integer, default: 1
  attr :path, :list, default: ["value"]
  attr :name, :string, default: "Value", doc: "what it is called for who cannot see its label"
  attr :parameter_id, :string, required: true
  attr :location, :string, required: true
  attr :prompt, :string, default: "choose…"

  def input_bool(assigns) do
    field = Enum.join(assigns.path, ".")

    assigns =
      assigns
      |> assign(:field, field)
      |> assign(
        :input_id,
        "#{assigns.parameter_id}-#{assigns.location}-#{assigns.modal_form[field].id}"
      )

    ~H"""
    <.input
      id={@input_id}
      aria-label={@name}
      name={@field}
      type="select"
      options={[{"true", "true"}, {"false", "false"}]}
      prompt={@prompt}
      field={@modal_form[@field]}
      value={Phoenix.HTML.Form.input_value(@modal_form, @field)}
      class="select select-sm w-full font-mono text-xs"
    />
    <.datainfo_tooltip datainfo={@datainfo} />
    """
  end

  attr :datainfo, :map, required: true
  attr :modal_form, :map, required: true
  attr :depth, :integer, default: 0
  attr :max_depth, :integer, default: 1
  attr :path, :list, default: ["value"]
  attr :name, :string, default: "Value", doc: "what it is called for who cannot see its label"
  attr :parameter_id, :string, required: true
  attr :location, :string, required: true
  attr :show_tooltip, :boolean, default: true
  attr :prompt, :string, default: "choose…"
  attr :id, :string, default: nil
  attr :class, :string, default: ""

  def input_enum(assigns) do
    select_options =
      assigns.datainfo["members"]
      |> Enum.sort_by(&elem(&1, 1))
      |> Enum.map(fn {name, code} -> {name, Integer.to_string(code)} end)

    base_class = "select select-sm w-full font-mono text-xs"

    class =
      if assigns[:class] in [nil, ""],
        do: base_class,
        else: "#{base_class} #{assigns[:class]}"

    field = Enum.join(assigns.path, ".")

    assigns =
      assigns
      |> assign(:field, field)
      |> assign(:options, select_options)
      |> assign(:class, class)
      |> assign(
        :input_id,
        assigns.id ||
          "#{assigns.parameter_id}-#{assigns.location}-#{assigns.modal_form[field].id}"
      )

    ~H"""
    <.input
      id={@input_id}
      aria-label={@name}
      name={@field}
      type="select"
      options={@options}
      prompt={@prompt}
      field={@modal_form[@field]}
      value={Phoenix.HTML.Form.input_value(@modal_form, @field)}
      class={@class}
    />
    <%= if @show_tooltip do %>
      <.datainfo_tooltip datainfo={@datainfo} />
    <% end %>
    """
  end

  attr :datainfo, :map, required: true
  attr :modal_form, :map, required: true
  attr :depth, :integer, default: 0
  attr :max_depth, :integer, default: 1
  attr :path, :list, default: ["value"]
  attr :name, :string, default: "Value", doc: "what it is called for who cannot see its label"
  attr :parameter_id, :string, required: true
  attr :location, :string, required: true

  def input_struct(assigns) do
    field = Enum.join(assigns.path, ".")
    optional = MapSet.new(Map.get(assigns.datainfo, "optional", []))

    members =
      assigns.datainfo["members"]
      |> Enum.sort_by(fn {name, _info} -> {MapSet.member?(optional, name), name} end)

    assigns =
      assigns
      |> assign(:field, field)
      |> assign(:optional, optional)
      |> assign(:members, members)
      |> assign(
        :grid_cols,
        if(map_size(assigns.datainfo["members"]) > 6,
          do: "grid-cols-1 sm:grid-cols-2 lg:grid-cols-3",
          else: "grid-cols-1"
        )
      )
      |> assign(
        :input_id,
        "#{assigns.parameter_id}-#{assigns.location}-#{assigns.modal_form[field].id}"
      )

    ~H"""
    <%= if @depth >= @max_depth do %>
      <.input
        id={@input_id}
        aria-label={@name}
        name={@field}
        type="text"
        placeholder="JSON object"
        autocomplete="off"
        field={@modal_form[@field]}
        value={Phoenix.HTML.Form.input_value(@modal_form, @field)}
        class="input input-sm w-full font-mono text-xs placeholder:text-muted"
      />
      <.datainfo_tooltip datainfo={@datainfo} />
    <% else %>
      <div class={["grid gap-2 items-center rounded-lg border border-line p-2", @grid_cols]}>
        <%= for {member_name, member_info} <- @members do %>
          <div class="grid grid-cols-2 gap-2 items-center w-full">
            <div class="text-right text-xs font-medium text-muted wrap-anywhere">
              {member_name}<span
                :if={MapSet.member?(@optional, member_name)}
                class="ml-1 font-normal opacity-70"
              >(optional)</span>:
            </div>
            <div class="flex items-center gap-2 [&>.fieldset]:mb-0 [&>.fieldset]:min-w-0 [&>.fieldset]:flex-1">
              <.input_parameter
                datainfo={member_info}
                path={@path ++ [member_name]}
                name={"#{@name}, #{member_name}"}
                modal_form={@modal_form}
                depth={@depth + 1}
                max_depth={@max_depth}
                parameter_id={@parameter_id}
                location={@location}
              />
            </div>
          </div>
        <% end %>
      </div>
    <% end %>
    """
  end

  attr :datainfo, :map, required: true
  attr :modal_form, :map, required: true
  attr :depth, :integer, default: 0
  attr :max_depth, :integer, default: 1
  attr :path, :list, default: ["value"]
  attr :name, :string, default: "Value", doc: "what it is called for who cannot see its label"
  attr :parameter_id, :string, required: true
  attr :location, :string, required: true

  def input_tuple(assigns) do
    field = Enum.join(assigns.path, ".")

    assigns =
      assigns
      |> assign(:field, field)
      |> assign(
        :grid_cols,
        if(length(assigns.datainfo["members"]) > 6,
          do: "grid-cols-1 sm:grid-cols-2 lg:grid-cols-3",
          else: "grid-cols-1"
        )
      )
      |> assign(
        :input_id,
        "#{assigns.parameter_id}-#{assigns.location}-#{assigns.modal_form[field].id}"
      )

    ~H"""
    <%= if @depth >= @max_depth do %>
      <.input
        id={@input_id}
        aria-label={@name}
        name={@field}
        type="text"
        placeholder="JSON array"
        autocomplete="off"
        field={@modal_form[@field]}
        value={Phoenix.HTML.Form.input_value(@modal_form, @field)}
        class="input input-sm w-full font-mono text-xs placeholder:text-muted"
      />
      <.datainfo_tooltip datainfo={@datainfo} />
    <% else %>
      <div class={["grid gap-2 items-center rounded-lg border border-line p-2", @grid_cols]}>
        <%= for {member_info, index} <- Enum.with_index(@datainfo["members"]) do %>
          <div class="grid grid-cols-2 gap-2 items-center w-full">
            <div class="text-right text-xs font-medium text-muted wrap-anywhere">
              Item {index + 1}:
            </div>
            <div class="flex items-center gap-2 [&>.fieldset]:mb-0 [&>.fieldset]:min-w-0 [&>.fieldset]:flex-1">
              <.input_parameter
                datainfo={member_info}
                path={@path ++ ["f#{index}"]}
                name={"#{@name}, item #{index + 1}"}
                modal_form={@modal_form}
                depth={@depth + 1}
                max_depth={@max_depth}
                parameter_id={@parameter_id}
                location={@location}
              />
            </div>
          </div>
        <% end %>
      </div>
    <% end %>
    """
  end

  attr :datainfo, :map, required: true
  attr :modal_form, :map, required: true
  attr :depth, :integer, default: 0
  attr :max_depth, :integer, default: 1
  attr :path, :list, default: ["value"]
  attr :name, :string, default: "Value", doc: "what it is called for who cannot see its label"
  attr :parameter_id, :string, required: true
  attr :location, :string, required: true

  def input_array(assigns) do
    field = Enum.join(assigns.path, ".")

    assigns =
      assigns
      |> assign(:field, field)
      |> assign(:placeholder, array_placeholder(assigns.datainfo))
      |> assign(
        :input_id,
        "#{assigns.parameter_id}-#{assigns.location}-#{assigns.modal_form[field].id}"
      )

    ~H"""
    <.input
      id={@input_id}
      aria-label={@name}
      name={@field}
      type="text"
      placeholder={@placeholder}
      autocomplete="off"
      field={@modal_form[@field]}
      value={Phoenix.HTML.Form.input_value(@modal_form, @field)}
      class="input input-sm w-full font-mono text-xs placeholder:text-muted"
    />

    <.datainfo_tooltip datainfo={@datainfo} />
    """
  end

  attr :datainfo, :map, required: true

  def datainfo_tooltip(assigns) do
    assigns =
      assigns
      |> assign(:pretty_datainfo, Jason.encode!(assigns.datainfo, pretty: true))

    ~H"""
    <span
      class="inline-flex shrink-0 cursor-help"
      title={"Datainfo:\n" <> @pretty_datainfo}
    >
      <.icon name="hero-information-circle" class="size-4 text-muted" />
    </span>
    """
  end

  defp numeric_placeholder(datainfo) do
    case ValueFormat.limits(datainfo) do
      nil -> datainfo["type"]
      limits -> limits
    end
  end

  defp string_placeholder(datainfo) do
    case {datainfo["minchars"], datainfo["maxchars"]} do
      {nil, nil} -> "text"
      {min, nil} -> "at least #{min} chars"
      {nil, max} -> "up to #{max} chars"
      {min, max} -> "#{min}…#{max} chars"
    end
  end

  defp array_placeholder(datainfo) do
    item = ValueFormat.type_label(datainfo["members"])

    case ValueFormat.limits(datainfo) do
      nil -> "[#{item}, ...]"
      limits -> "[#{item}, ...] (#{limits})"
    end
  end
end
