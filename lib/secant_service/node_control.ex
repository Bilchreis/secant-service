defmodule SecantService.NodeControl do
  @moduledoc """
  Changes parameters and runs commands on SEC nodes from form input, and
  validates the input against the SECoP datainfo first.
  """

  require Logger
  alias SecantClient.NodeStatem
  alias SecantService.AcquisitionData.Decode
  alias SecantService.ValuePath

  def change(unsigned_params) do
    nodeid =
      {String.to_charlist(unsigned_params["host"]), String.to_integer(unsigned_params["port"])}

    module = unsigned_params["module"]
    parameter = unsigned_params["parameter"]
    value = unsigned_params["value"]

    NodeStatem.change(nodeid, module, parameter, value)
  end

  def execute_command(unsigned_params) do
    nodeid =
      {String.to_charlist(unsigned_params["host"]), String.to_integer(unsigned_params["port"])}

    module = unsigned_params["module"]
    command = unsigned_params["command"]
    value = unsigned_params["value"]

    NodeStatem.execute_command(nodeid, module, command, value)
  end

  # Datainfo and values are handled with string keys, exactly as they come
  # from the database and the JSON the user typed. Nothing here creates
  # atoms from user input.

  @doc """
  Flattens a decoded SECoP `value` according to `datainfo` into a map of form
  field names (`"value.member"`, `"value.f0"`, or `"arg"` for a top-level
  scalar) to display strings suitable for `ParameterFormFieldComponents`.

  String leaves are kept unquoted; `bool` and `enum` leaves are formatted for
  their select options; missing or `nil` members inside a composite become `""`
  so reverse-syncing clears stale inputs. A `nil` top-level value returns `%{}`.
  Struct members are read safely without creating atoms.
  """
  def flatten_value(value, datainfo, opts \\ [])

  def flatten_value(nil, _datainfo, _opts), do: %{}

  def flatten_value(value, datainfo, opts) when is_map(datainfo) do
    path = Keyword.get(opts, :path, default_field_path(datainfo))
    max_depth = Keyword.get(opts, :max_depth, 1)
    do_flatten(value, datainfo, path, 0, max_depth)
  end

  defp default_field_path(%{"type" => type}) when type in ["struct", "tuple"], do: ["value"]
  defp default_field_path(_datainfo), do: ["arg"]

  defp do_flatten(value, %{"type" => "struct", "members" => members}, path, depth, max_depth)
       when depth < max_depth and is_map(value) do
    Enum.reduce(members, %{}, fn {member_name, member_info}, acc ->
      member_path = path ++ [member_name]

      case fetch_struct_member(value, member_name) do
        {:ok, member_value} when not is_nil(member_value) ->
          Map.merge(acc, do_flatten(member_value, member_info, member_path, depth + 1, max_depth))

        _ ->
          Map.merge(acc, blank_fields(member_info, member_path, depth + 1, max_depth))
      end
    end)
  end

  defp do_flatten(value, %{"type" => "tuple", "members" => members}, path, depth, max_depth)
       when depth < max_depth and is_list(value) do
    members
    |> Enum.with_index()
    |> Enum.reduce(%{}, fn {member_info, index}, acc ->
      member_path = path ++ ["f#{index}"]
      member_value = Enum.at(value, index)

      if is_nil(member_value) do
        Map.merge(acc, blank_fields(member_info, member_path, depth + 1, max_depth))
      else
        Map.merge(acc, do_flatten(member_value, member_info, member_path, depth + 1, max_depth))
      end
    end)
  end

  defp do_flatten(value, datainfo, path, _depth, _max_depth) do
    %{Enum.join(path, ".") => format_leaf(value, datainfo)}
  end

  defp blank_fields(%{"type" => "struct", "members" => members}, path, depth, max_depth)
       when depth < max_depth do
    Enum.reduce(members, %{}, fn {member_name, member_info}, acc ->
      Map.merge(acc, blank_fields(member_info, path ++ [member_name], depth + 1, max_depth))
    end)
  end

  defp blank_fields(%{"type" => "tuple", "members" => members}, path, depth, max_depth)
       when depth < max_depth do
    members
    |> Enum.with_index()
    |> Enum.reduce(%{}, fn {member_info, index}, acc ->
      Map.merge(acc, blank_fields(member_info, path ++ ["f#{index}"], depth + 1, max_depth))
    end)
  end

  defp blank_fields(_datainfo, path, _depth, _max_depth) do
    %{Enum.join(path, ".") => ""}
  end

  defp format_leaf(nil, _datainfo), do: ""
  defp format_leaf(val, %{"type" => "string"}) when is_binary(val), do: val
  defp format_leaf(val, %{"type" => "bool"}) when is_boolean(val), do: to_string(val)
  defp format_leaf(val, %{"type" => "enum"}) when is_integer(val), do: Integer.to_string(val)
  defp format_leaf(val, _datainfo), do: Jason.encode!(val)

  defp fetch_struct_member(map, name) when is_map(map) do
    case Map.fetch(map, name) do
      {:ok, val} -> {:ok, val}
      :error -> find_member_by_string_key(map, name)
    end
  end

  defp find_member_by_string_key(map, name) do
    Enum.find_value(map, :error, fn {k, v} ->
      if to_string(k) == name, do: {:ok, v}
    end)
  end

  # Navigate from the top-level datainfo to the datainfo of a nested form
  # field such as "value.position.f1" or a top-level scalar "arg". Returns nil
  # for a path that does not exist in the datainfo.
  defp get_datainfo_by_path(datainfo, [root]) when root in ["value", "arg"], do: datainfo
  defp get_datainfo_by_path(datainfo, []), do: datainfo

  defp get_datainfo_by_path(datainfo, [root | rest]) when root in ["value", "arg"],
    do: get_datainfo_by_path(datainfo, rest)

  defp get_datainfo_by_path(datainfo, [key | rest]) do
    case member_info(datainfo, key) do
      {:ok, member_info} -> get_datainfo_by_path(member_info, rest)
      :error -> nil
    end
  end

  defp member_info(%{"type" => "struct", "members" => members}, key) do
    Map.fetch(members, key)
  end

  defp member_info(%{"type" => "tuple", "members" => members}, key) do
    case tuple_index(key) do
      {:ok, index} when index < length(members) -> {:ok, Enum.at(members, index)}
      _ -> :error
    end
  end

  defp member_info(_datainfo, _key), do: :error

  defp tuple_index("f" <> digits) do
    case Integer.parse(digits) do
      {index, ""} when index >= 0 -> {:ok, index}
      _ -> :error
    end
  end

  defp tuple_index(_key), do: :error

  # Write `target` into `value` at `path`, seeding missing containers along the
  # way so blank-start modals (commands and nil-valued parameters) assemble cleanly.
  defp put_validated(_value, _datainfo, [root], target) when root in ["value", "arg"], do: target
  defp put_validated(_value, _datainfo, [], target), do: target

  defp put_validated(value, datainfo, [root | rest], target) when root in ["value", "arg"],
    do: put_validated(value, datainfo, rest, target)

  defp put_validated(value, %{"type" => "struct"} = datainfo, [key | rest], target) do
    map = if is_map(value), do: value, else: %{}

    case member_info(datainfo, key) do
      {:ok, info} -> Map.put(map, key, put_validated(Map.get(map, key), info, rest, target))
      :error -> map
    end
  end

  defp put_validated(
         value,
         %{"type" => "tuple", "members" => members} = datainfo,
         [key | rest],
         target
       ) do
    list =
      if is_list(value) and length(value) == length(members),
        do: value,
        else: List.duplicate(nil, length(members))

    with {:ok, info} <- member_info(datainfo, key),
         {:ok, index} <- tuple_index(key) do
      List.replace_at(list, index, put_validated(Enum.at(list, index), info, rest, target))
    else
      _ -> list
    end
  end

  defp put_validated(value, _datainfo, _path, _target), do: value

  # Remove a cleared field from `value` (deletes a struct key or sets a tuple
  # element to nil).
  defp delete_validated(_value, _datainfo, [root]) when root in ["value", "arg"], do: nil
  defp delete_validated(_value, _datainfo, []), do: nil

  defp delete_validated(value, datainfo, [root | rest]) when root in ["value", "arg"],
    do: delete_validated(value, datainfo, rest)

  defp delete_validated(value, %{"type" => "struct"}, [key]) when is_map(value),
    do: Map.delete(value, key)

  defp delete_validated(value, %{"type" => "struct"} = datainfo, [key | rest])
       when is_map(value) do
    with true <- Map.has_key?(value, key),
         {:ok, info} <- member_info(datainfo, key) do
      Map.put(value, key, delete_validated(Map.get(value, key), info, rest))
    else
      _ -> value
    end
  end

  defp delete_validated(value, %{"type" => "tuple"}, [key]) when is_list(value) do
    case tuple_index(key) do
      {:ok, index} when index < length(value) -> List.replace_at(value, index, nil)
      _ -> value
    end
  end

  defp delete_validated(value, %{"type" => "tuple"} = datainfo, [key | rest])
       when is_list(value) do
    with {:ok, info} <- member_info(datainfo, key),
         {:ok, index} <- tuple_index(key),
         true <- index < length(value) do
      List.replace_at(value, index, delete_validated(Enum.at(value, index), info, rest))
    else
      _ -> value
    end
  end

  defp delete_validated(value, _datainfo, _path), do: value

  # The top-level field is read in templates as `form[:value]`, nested fields
  # as `form["value.member"]` or `form["arg"]`; Phoenix.HTML.Form matches errors
  # by that exact key, so only "value" is an atom.
  defp error_key("value"), do: :value
  defp error_key(target) when is_binary(target), do: target

  defp put_error(form, target, msg),
    do: %{
      form
      | errors: List.keystore(form.errors, error_key(target), 0, {error_key(target), {msg, []}})
    }

  defp delete_error(form, target),
    do: %{form | errors: List.keydelete(form.errors, error_key(target), 0)}

  defp put_param(form, key, val) do
    %{
      form
      | params: Map.put(form.params, key, val),
        source: Map.put(form.source, key, val)
    }
  end

  defp blank?(nil), do: true
  defp blank?(val) when is_binary(val), do: String.trim(val) == ""
  defp blank?(_), do: false

  defp all_optional_struct?(%{"type" => "struct", "members" => members} = datainfo) do
    optional = Map.get(datainfo, "optional", [])
    Map.keys(members) -- optional == []
  end

  defp all_optional_struct?(_), do: false

  def validate_modal(unsigned_params, datainfo, modal_form, opts \\ []) do
    targets = List.wrap(unsigned_params["_target"])
    max_depth = Keyword.get(opts, :max_depth, 1)

    {modal_form, edited_value?} =
      Enum.reduce(targets, {modal_form, false}, fn target, acc ->
        apply_modal_target(target, unsigned_params, datainfo, max_depth, acc)
      end)

    if edited_value? do
      modal_form
    else
      validate_overall_value(modal_form, datainfo)
    end
  end

  defp apply_modal_target("value", unsigned_params, datainfo, max_depth, {form, _value_edited}) do
    {validate_preview_edit(unsigned_params["value"], datainfo, form, max_depth), true}
  end

  defp apply_modal_target(target, unsigned_params, datainfo, _max_depth, {form, value_edited}) do
    path = String.split(target, ".")

    case get_datainfo_by_path(datainfo, path) do
      nil ->
        # not a field of this parameter/command (e.g. a hidden input)
        {form, value_edited}

      field_info ->
        {validate_member_edit(unsigned_params, target, path, field_info, datainfo, form),
         value_edited}
    end
  end

  @doc """
  Validates a modal form on submit: flushes any field edits that changed since
  the last `phx-change`, checks member errors, handles blank inputs (accepting
  `{}` for an all-optional struct), and validates the assembled JSON against
  `datainfo`.
  """
  def validate_modal_submit(unsigned_params, datainfo, modal_form, opts \\ []) do
    max_depth = Keyword.get(opts, :max_depth, 1)
    blank_error = Keyword.get(opts, :blank_error, "Enter a value")

    form = sync_pending_edits(unsigned_params, datainfo, modal_form, max_depth)
    member_errors = Enum.reject(form.errors, &match?({:value, _}, &1))
    raw_value = form.params["value"]

    cond do
      member_errors != [] ->
        form

      blank?(raw_value) ->
        handle_blank_submit(form, datainfo, blank_error)

      true ->
        validate_submit_value(raw_value, datainfo, form)
    end
  end

  defp validate_submit_value(raw_value, datainfo, form) do
    with {:decode, {:ok, decoded}} <- {:decode, decode_input(raw_value, datainfo)},
         {:valid, {:ok, _}} <- {:valid, validate_against_datainfo(datainfo, decoded)} do
      form
      |> delete_error("value")
      |> put_param("value", Jason.encode!(decoded, pretty: true))
    else
      {:decode, {:error, _}} ->
        put_error(
          form,
          "value",
          parse_error_message(raw_value, datainfo) || "Invalid JSON format"
        )

      {:valid, {:error, msg}} ->
        put_error(form, "value", msg)
    end
  end

  defp sync_pending_edits(unsigned_params, datainfo, modal_form, max_depth) do
    member_targets =
      unsigned_params
      |> Map.keys()
      |> Enum.filter(fn key ->
        key != "value" and
          (key == "arg" or String.starts_with?(key, "value.")) and
          get_datainfo_by_path(datainfo, String.split(key, ".")) != nil and
          unsigned_params[key] != Map.get(modal_form.params, key, "")
      end)

    value_changed? =
      Map.has_key?(unsigned_params, "value") and
        unsigned_params["value"] != Map.get(modal_form.params, "value", "")

    cond do
      member_targets != [] ->
        validate_modal(
          Map.put(unsigned_params, "_target", member_targets),
          datainfo,
          modal_form,
          max_depth: max_depth
        )

      value_changed? ->
        validate_modal(
          Map.put(unsigned_params, "_target", ["value"]),
          datainfo,
          modal_form,
          max_depth: max_depth
        )

      true ->
        modal_form
    end
  end

  defp handle_blank_submit(form, datainfo, blank_error) do
    cond do
      all_optional_struct?(datainfo) ->
        form
        |> delete_error("value")
        |> put_param("value", "{}")

      datainfo["type"] == "struct" ->
        case validate_struct(datainfo, %{}) do
          {:ok, _} -> form |> delete_error("value") |> put_param("value", "{}")
          {:error, msg} -> put_error(form, "value", msg)
        end

      true ->
        put_error(form, "value", blank_error)
    end
  end

  # When the user edits or pastes into the JSON preview directly, validate it
  # and reverse-sync valid decoded values back into individual form fields.
  defp validate_preview_edit(raw, datainfo, form, max_depth) do
    form = put_param(form, "value", raw || "")

    if blank?(raw) do
      delete_error(form, "value")
    else
      decode_and_sync_preview(raw, datainfo, form, max_depth)
    end
  end

  defp decode_and_sync_preview(raw, datainfo, form, max_depth) do
    case decode_input(raw, datainfo) do
      {:ok, decoded} ->
        form = maybe_reverse_sync(form, decoded, datainfo, max_depth)
        check_preview_against_datainfo(form, datainfo, decoded)

      {:error, _} ->
        put_error(form, "value", parse_error_message(raw, datainfo) || "Invalid JSON format")
    end
  end

  defp check_preview_against_datainfo(form, datainfo, decoded) do
    case validate_against_datainfo(datainfo, decoded) do
      {:ok, _} -> delete_error(form, "value")
      {:error, msg} -> put_error(form, "value", msg)
    end
  end

  defp maybe_reverse_sync(form, decoded, datainfo, max_depth) do
    if matching_container?(decoded, datainfo) do
      flat = flatten_value(decoded, datainfo, max_depth: max_depth)

      Enum.reduce(flat, form, fn {field_key, field_val}, acc ->
        acc
        |> delete_error(field_key)
        |> put_param(field_key, field_val)
      end)
    else
      form
    end
  end

  defp matching_container?(val, %{"type" => "struct"}), do: is_map(val)
  defp matching_container?(val, %{"type" => "tuple"}), do: is_list(val)
  defp matching_container?(_val, _datainfo), do: true

  defp validate_member_edit(unsigned_params, target, path, field_info, datainfo, form) do
    raw = unsigned_params[target]
    form = put_param(form, target, raw || "")

    if blank?(raw) do
      form
      |> delete_error(target)
      |> remove_from_value(unsigned_params, path, datainfo)
    else
      validate_non_blank_member(raw, unsigned_params, target, path, field_info, datainfo, form)
    end
  end

  defp validate_non_blank_member(raw, unsigned_params, target, path, field_info, datainfo, form) do
    with {:decode, {:ok, decoded}} <- {:decode, decode_input(raw, field_info)},
         {:valid, {:ok, _}} <- {:valid, validate_against_datainfo(field_info, decoded)} do
      form
      |> delete_error(target)
      |> merge_decoded_into_value(unsigned_params, path, decoded, datainfo)
    else
      {:decode, {:error, _}} ->
        put_error(form, target, parse_error_message(raw, field_info) || "Invalid JSON format")

      {:valid, {:error, msg}} ->
        put_error(form, target, msg)
    end
  end

  defp merge_decoded_into_value(form, _params, ["arg"], decoded, _datainfo) do
    put_param(form, "value", Jason.encode!(decoded, pretty: true))
  end

  defp merge_decoded_into_value(form, params, path, decoded, datainfo) do
    base = decode_base_container(current_raw_value(form, params), datainfo)
    updated = put_validated(base, datainfo, path, decoded)
    put_param(form, "value", Jason.encode!(updated, pretty: true))
  end

  defp remove_from_value(form, _params, ["arg"], _datainfo) do
    put_param(form, "value", "")
  end

  defp remove_from_value(form, params, path, datainfo) do
    case decode_existing_value(current_raw_value(form, params)) do
      {:ok, existing} ->
        updated = delete_validated(existing, datainfo, path)
        encoded = encode_after_delete(updated, datainfo)
        put_param(form, "value", encoded)

      :error ->
        form
    end
  end

  defp encode_after_delete(nil, _datainfo), do: ""

  defp encode_after_delete(list, %{"type" => "tuple"}) when is_list(list) do
    if Enum.all?(list, &is_nil/1), do: "", else: Jason.encode!(list, pretty: true)
  end

  defp encode_after_delete(val, _datainfo), do: Jason.encode!(val, pretty: true)

  defp current_raw_value(form, params) do
    case form.params["value"] do
      val when is_binary(val) and val != "" -> val
      _ -> params["value"] || ""
    end
  end

  defp decode_existing_value(raw) when is_binary(raw) and raw != "" do
    case Jason.decode(raw) do
      {:ok, val} -> {:ok, val}
      _ -> :error
    end
  end

  defp decode_existing_value(_), do: :error

  defp decode_base_container(raw, %{"type" => "struct"}) do
    case decode_existing_value(raw) do
      {:ok, map} when is_map(map) -> map
      _ -> %{}
    end
  end

  defp decode_base_container(raw, %{"type" => "tuple", "members" => members}) do
    case decode_existing_value(raw) do
      {:ok, list} when is_list(list) and length(list) == length(members) -> list
      _ -> List.duplicate(nil, length(members))
    end
  end

  defp decode_base_container(raw, _datainfo) do
    case decode_existing_value(raw) do
      {:ok, val} -> val
      _ -> nil
    end
  end

  defp validate_overall_value(form, datainfo) do
    raw = form.params["value"]

    if blank?(raw) do
      delete_error(form, "value")
    else
      validate_non_blank_overall(raw, datainfo, form)
    end
  end

  defp validate_non_blank_overall(raw, datainfo, form) do
    with {:decode, {:ok, decoded}} <- {:decode, decode_input(raw, datainfo)},
         {:valid, {:ok, _}} <- {:valid, validate_against_datainfo(datainfo, decoded)} do
      delete_error(form, "value")
    else
      {:decode, {:error, _}} ->
        put_error(form, "value", parse_error_message(raw, datainfo) || "Invalid JSON format")

      {:valid, {:error, msg}} ->
        put_error(form, "value", msg)
    end
  end

  def validate_field(new_field_value, target, datainfo, form) do
    case decode_input(new_field_value, datainfo) do
      {:ok, value} ->
        case validate_against_datainfo(datainfo, value) do
          {:ok, _} ->
            form
            |> delete_error(target)
            |> put_param(target, new_field_value)

          {:error, msg} ->
            put_error(form, target, msg)
        end

      {:error, _} ->
        put_error(
          form,
          target,
          parse_error_message(new_field_value, datainfo) || "Invalid JSON format"
        )
    end
  end

  def validate(unsigned_params, datainfo, set_form) do
    case decode_input(unsigned_params["value"], datainfo) do
      {:ok, value} ->
        case validate_against_datainfo(datainfo, value) do
          {:ok, _} ->
            # Add validation indicator AND update the form's value
            pretty_value = Jason.encode!(value, pretty: true)

            set_form = %{
              set_form
              | params: Map.put(set_form.params, "value", pretty_value),
                source: Map.put(set_form.source, "value", pretty_value),
                errors: []
            }

            set_form

          {:error, msg} ->
            # Field-specific error
            %{set_form | errors: [value: {msg, []}]}
        end

      {:error, _} ->
        %{set_form | errors: parse_errors(unsigned_params["value"], datainfo)}
    end
  end

  @doc """
  Decodes text typed for a value of `datainfo`: JSON, except that plain text
  typed for a string needs no JSON quotes.
  """
  def decode_input(raw, %{"type" => "string"}) when is_binary(raw) and raw != "" do
    case Jason.decode(raw) do
      {:ok, value} when is_binary(value) -> {:ok, value}
      _ -> {:ok, raw}
    end
  end

  def decode_input(raw, _datainfo) when is_binary(raw) or is_nil(raw), do: Jason.decode(raw || "")
  def decode_input(_raw, _datainfo), do: {:error, :not_text}

  @doc """
  The value to send to change the member `path` of a parameter with
  `datainfo` to `new` (already decoded), for the system views' member
  writes (`SecantService.ValuePath` paths; an empty path is the whole value).

    * The member is validated against its own datainfo first:
      `{:error, {:invalid, message}}` when it does not fit, or when the path
      is not declared by the datainfo.
    * When every struct on the path lists all the other members as
      `optional`, only the branch to the member is sent.
    * Otherwise the whole value is sent: `read_fun` (0-arity, `{:ok, value}`
      or anything else) reads the parameter's current value, the member is
      replaced in it, and the whole value is validated.
      `{:error, :unknown_current}` when the read fails,
      `{:error, {:invalid_current, message}}` when the result does not fit.

  Returns `{:ok, value}`, still to be encoded with `Jason`.
  """
  def member_payload(datainfo, path, new, read_fun) do
    with {:info, {:ok, member_info}} <- {:info, ValuePath.info(datainfo, path)},
         {:member, {:ok, _}} <- {:member, validate_against_datainfo(member_info, new)} do
      case ValuePath.partial(datainfo, path, new) do
        {:ok, branch} -> {:ok, branch}
        :full -> whole_value(datainfo, path, new, read_fun)
      end
    else
      {:info, :error} -> {:error, {:invalid, "Not a member of this parameter"}}
      {:member, {:error, message}} -> {:error, {:invalid, message}}
    end
  end

  @doc """
  The value to send to change several members of a parameter with
  `datainfo` at once, for the system views' forms (`sv_form`): `members` is
  a list of `{path, new}` (already decoded), each as for `member_payload/4`.

  Each member is validated against its own datainfo first. When every one
  of them could be sent as a branch alone, the branches are merged and sent
  without reading anything; otherwise all members are replaced in the
  current value read with `read_fun`, and the whole value is validated, so
  members that are only valid together (fractions that must add up) are
  checked together. Errors as for `member_payload/4`; an empty `members` is
  `{:error, {:invalid, "Nothing to set"}}`.
  """
  def members_payload(_datainfo, [], _read_fun), do: {:error, {:invalid, "Nothing to set"}}

  def members_payload(datainfo, members, read_fun) when is_list(members) do
    with :ok <- distinct_members(members),
         :ok <- validate_members(datainfo, members) do
      branches = Enum.map(members, fn {path, new} -> ValuePath.partial(datainfo, path, new) end)

      if Enum.all?(branches, &match?({:ok, %{}}, &1)) do
        {:ok, Enum.reduce(branches, %{}, fn {:ok, branch}, acc -> deep_merge(acc, branch) end)}
      else
        whole_value(datainfo, members, read_fun)
      end
    end
  end

  # no member twice, and none inside another (`valves` and `valves.v1`)
  defp distinct_members(members) do
    paths =
      Enum.map(members, fn {path, _new} -> path |> ValuePath.parse() |> Enum.map(&index/1) end)

    overlap? =
      Enum.any?(Enum.with_index(paths), fn {a, i} ->
        Enum.any?(Enum.with_index(paths), fn {b, j} -> i != j and List.starts_with?(b, a) end)
      end)

    if overlap?, do: {:error, {:invalid, "Members overlap"}}, else: :ok
  end

  # a tuple element can be written `f1` or `1`
  defp index("f" <> digits = segment),
    do: if(digits =~ ~r/\A\d+\z/, do: digits, else: segment)

  defp index(segment), do: segment

  defp validate_members(datainfo, members) do
    Enum.reduce_while(members, :ok, fn {path, new}, :ok ->
      case ValuePath.info(datainfo, path) do
        {:ok, info} ->
          case validate_against_datainfo(info, new) do
            {:ok, _} -> {:cont, :ok}
            {:error, message} -> {:halt, {:error, {:invalid, "#{path}: #{message}"}}}
          end

        :error ->
          {:halt, {:error, {:invalid, "Not a member of this parameter"}}}
      end
    end)
  end

  defp deep_merge(a, b),
    do:
      Map.merge(a, b, fn
        _key, %{} = x, %{} = y -> deep_merge(x, y)
        _key, _x, y -> y
      end)

  defp whole_value(datainfo, path, new, read_fun),
    do: whole_value(datainfo, [{path, new}], read_fun)

  defp whole_value(datainfo, members, read_fun) do
    with {:ok, current} <- safe_read(read_fun),
         {:ok, updated} <- put_all(ValuePath.stringify(current), datainfo, members) do
      case validate_against_datainfo(datainfo, updated) do
        {:ok, _} -> {:ok, updated}
        {:error, message} -> {:error, {:invalid_current, message}}
      end
    else
      :error -> {:error, {:invalid_current, "The current value does not have this member"}}
      _ -> {:error, :unknown_current}
    end
  end

  defp put_all(value, datainfo, members) do
    Enum.reduce_while(members, {:ok, value}, fn {path, new}, {:ok, acc} ->
      case ValuePath.put(acc, datainfo, path, new) do
        {:ok, updated} -> {:cont, {:ok, updated}}
        :error -> {:halt, :error}
      end
    end)
  end

  defp safe_read(read_fun) do
    case read_fun.() do
      {:ok, value} -> {:ok, value}
      _ -> :unknown
    end
  catch
    _kind, _reason -> :unknown
  end

  @doc """
  The client state of the node `node_id`, read from its own state machine
  only, with a bounded wait (as `SecantService.NodeManager` reads it):
  `{:ok, state}` or `:error` when it is not running or does not answer in
  `timeout` ms. Never `SecantClient.NodeSupervisor.get_active_nodes/0`, which
  calls every node and can hang on one stuck in its handshake.
  """
  def client_state(node_id, timeout \\ 2_000) do
    case Registry.lookup(SecantClient.Registry.NodeStatem, node_id) do
      [{pid, _}] ->
        case :gen_statem.call(pid, :get_state, timeout) do
          {:ok, state} when is_map(state) -> {:ok, state}
          _ -> :error
        end

      [] ->
        :error
    end
  catch
    :exit, _reason -> :error
  end

  @doc """
  Whether a write may go to the session `uuid` of `node_id` now: the node's
  services run from that session, and its client is initialised on it. The
  client takes a new description's uuid before the services restart, so both
  are checked.
  """
  def session_ok?(node_id, uuid) do
    SecantService.NodeSupervisor.running_uuid(node_id) == uuid and
      match?({:ok, %{uuid: ^uuid, state: :initialized}}, client_state(node_id))
  end

  @doc """
  Reads the current value of `module:parameter` fresh from the node (a SECoP
  `read`): `{:ok, value}`, or `{:error, reason}` when the node does not
  answer with a value.
  """
  def read_current(node_id, module, parameter) do
    case NodeStatem.read(node_id, module, parameter) do
      {:reply, _module, _parameter, [value, _qualifiers]} -> {:ok, value}
      other -> {:error, other}
    end
  end

  @doc """
  The argument to send with a command whose datainfo is `command_datainfo`,
  from the text `raw` typed for it, as JSON text: `{:ok, json}` or
  `{:error, message}`. A command without an argument sends `null`, whatever
  was typed. The argument is decoded, validated and encoded again, so the
  text sent never contains a raw line break or anything else that is not
  the JSON of a valid argument.
  """
  def command_payload(command_datainfo, raw) do
    case command_datainfo do
      %{"argument" => argument} when is_map(argument) ->
        with {:ok, value} <- decode_input(raw, argument),
             {:ok, _} <- validate_against_datainfo(argument, value) do
          {:ok, Jason.encode!(value)}
        else
          {:error, message} when is_binary(message) -> {:error, message}
          _ -> {:error, "Invalid argument"}
        end

      _ ->
        {:ok, "null"}
    end
  end

  # Messages for input that is not valid JSON, phrased for the person typing
  # rather than in terms of JSON. An empty field is not an error while typing.
  defp parse_errors(raw, datainfo) do
    case parse_error_message(raw, datainfo) do
      nil -> []
      msg -> [value: {msg, []}]
    end
  end

  defp parse_error_message(raw, datainfo) do
    raw = String.trim(raw || "")
    type = datainfo["type"]

    cond do
      raw == "" ->
        nil

      type in ["double", "scaled", "int"] and Regex.match?(~r/^[+-]?\d*,\d+$/, raw) ->
        "Use a decimal point, e.g. #{String.replace(raw, ",", ".")}"

      type in ["double", "scaled", "int"] ->
        "Not a number"

      true ->
        "Invalid JSON format"
    end
  end

  def validate_against_datainfo(datainfo, value) do
    case datainfo["type"] do
      "double" ->
        validate_double(datainfo, value)

      "int" ->
        validate_int(datainfo, value)

      "scaled" ->
        validate_scaled(datainfo, value)

      "bool" ->
        validate_bool(datainfo, value)

      "enum" ->
        validate_enum(datainfo, value)

      "string" ->
        validate_string(datainfo, value)

      "blob" ->
        validate_blob(datainfo, value)

      "array" ->
        validate_array(datainfo, value)

      "tuple" ->
        validate_tuple(datainfo, value)

      "struct" ->
        validate_struct(datainfo, value)

      "matrix" ->
        validate_matrix(datainfo, value)

      _ ->
        Logger.error("Unknown data type: #{inspect(datainfo)}")
        {:error, "Unknown data type"}
    end
  end

  def validate_double(datainfo, value) do
    cond do
      not is_number(value) ->
        {:error, "Value must be a number"}

      Map.has_key?(datainfo, "min") and value < datainfo["min"] ->
        {:error, "Value #{value} is below minimum #{datainfo["min"]}"}

      Map.has_key?(datainfo, "max") and value > datainfo["max"] ->
        {:error, "Value #{value} is above maximum #{datainfo["max"]}"}

      true ->
        {:ok, value}
    end
  end

  def validate_int(datainfo, value) do
    cond do
      not is_integer(value) ->
        {:error, "Value must be an integer"}

      Map.has_key?(datainfo, "min") and value < datainfo["min"] ->
        {:error, "Value #{value} is below minimum #{datainfo["min"]}"}

      Map.has_key?(datainfo, "max") and value > datainfo["max"] ->
        {:error, "Value #{value} is above maximum #{datainfo["max"]}"}

      true ->
        {:ok, value}
    end
  end

  def validate_scaled(datainfo, value) do
    validate_int(datainfo, value)
  end

  def validate_bool(_datainfo, value) do
    if is_boolean(value) do
      {:ok, value}
    else
      {:error, "Value must be true or false"}
    end
  end

  def validate_enum(_datainfo, value) when not is_integer(value),
    do: {:error, "Enum value must be an integer"}

  def validate_enum(datainfo, value) do
    members = Map.values(datainfo["members"])

    if value in members do
      {:ok, value}
    else
      {:error, "Invalid enum value. Must be one of: #{Enum.join(members, ", ")}"}
    end
  end

  def validate_string(datainfo, value) do
    cond do
      not is_binary(value) ->
        {:error, "Value must be a string"}

      Map.has_key?(datainfo, "maxchars") and String.length(value) > datainfo["maxchars"] ->
        {:error, "String exceeds maximum length of #{datainfo["maxchars"]} characters"}

      Map.has_key?(datainfo, "minchars") and String.length(value) < datainfo["minchars"] ->
        {:error, "String is shorter than minimum length of #{datainfo["minchars"]} characters"}

      Map.get(datainfo, "isUTF8", false) == false and
          String.to_charlist(value) |> Enum.any?(fn c -> c > 127 end) ->
        {:error, "String contains non-ASCII characters"}

      true ->
        {:ok, value}
    end
  end

  def validate_blob(datainfo, value) do
    size = byte_size(Base.decode64!(value))

    cond do
      Map.has_key?(datainfo, "maxbytes") and size > datainfo["maxbytes"] ->
        {:error, "Blob exceeds maximum size of #{datainfo["maxbytes"]} bytes"}

      Map.has_key?(datainfo, "minbytes") and size < datainfo["minbytes"] ->
        {:error, "Blob is smaller than minimum size of #{datainfo["minbytes"]} bytes"}

      true ->
        {:ok, value}
    end
  rescue
    _ -> {:error, "Invalid base64 encoded string"}
  end

  def validate_array(_datainfo, value) when not is_list(value),
    do: {:error, "Value must be an array"}

  def validate_array(datainfo, value) do
    size = length(value)

    cond do
      Map.has_key?(datainfo, "maxlen") and size > datainfo["maxlen"] ->
        {:error, "Array exceeds maximum length of #{datainfo["maxlen"]} items"}

      Map.has_key?(datainfo, "minlen") and size < datainfo["minlen"] ->
        {:error, "Array is shorter than minimum length of #{datainfo["minlen"]} items"}

      true ->
        value
        |> Enum.map(&validate_against_datainfo(datainfo["members"], &1))
        |> first_error(value)
    end
  end

  def validate_tuple(_datainfo, value) when not is_list(value),
    do: {:error, "Value must be a tuple (JSON array)"}

  def validate_tuple(datainfo, value) do
    members = datainfo["members"]

    if length(value) == length(members) do
      value
      |> Enum.zip(members)
      |> Enum.map(fn {val, type} -> validate_against_datainfo(type, val) end)
      |> first_error(value)
    else
      {:error, "Tuple must have exactly #{length(members)} elements, got #{length(value)}"}
    end
  end

  def validate_struct(_datainfo, value) when not is_map(value),
    do: {:error, "Value must be a struct (JSON object)"}

  def validate_struct(datainfo, value) do
    # every member that isn't optional is required
    optional_members = Map.get(datainfo, "optional", [])
    required_keys = Map.keys(datainfo["members"]) -- optional_members

    case Enum.reject(required_keys, &Map.has_key?(value, &1)) do
      [] -> validate_struct_members(datainfo["members"], value)
      missing_keys -> {:error, "Missing required fields: #{Enum.join(missing_keys, ", ")}"}
    end
  end

  # Validates each field that is a member; the first error names its field.
  defp validate_struct_members(members, value) do
    error =
      Enum.find_value(value, fn {k, v} ->
        with true <- Map.has_key?(members, k),
             {:error, msg} <- validate_against_datainfo(members[k], v) do
          {:error, "Field '#{k}': #{msg}"}
        else
          _ -> nil
        end
      end)

    error || {:ok, value}
  end

  @doc "Checks a matrix value typed in by a user (see `SecantService.AcquisitionData.Decode.check_matrix/2`)."
  def validate_matrix(datainfo, value), do: Decode.check_matrix(datainfo, value)

  # `{:ok, value}`, or the first error of the results
  defp first_error(results, value) do
    Enum.find(results, {:ok, value}, &match?({:error, _}, &1))
  end
end
