defmodule SecantService.NodeControl do
  require Logger
  alias SecantClient.NodeStatem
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

  # Navigate from the top-level datainfo to the datainfo of a nested form
  # field such as "value.position.f1". Returns nil for a path that does not
  # exist in the datainfo.
  defp get_datainfo_by_path(datainfo, ["value"]), do: datainfo
  defp get_datainfo_by_path(datainfo, []), do: datainfo
  defp get_datainfo_by_path(datainfo, ["value" | rest]), do: get_datainfo_by_path(datainfo, rest)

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

  # Write `target` into `value` at `path`, following the datainfo.
  defp put_validated(_value, _datainfo, ["value"], target), do: target
  defp put_validated(_value, _datainfo, [], target), do: target

  defp put_validated(value, datainfo, ["value" | rest], target),
    do: put_validated(value, datainfo, rest, target)

  defp put_validated(value, %{"type" => "struct"} = datainfo, [key | rest], target)
       when is_map(value) do
    case member_info(datainfo, key) do
      {:ok, info} -> Map.put(value, key, put_validated(Map.get(value, key), info, rest, target))
      :error -> value
    end
  end

  defp put_validated(value, %{"type" => "tuple"} = datainfo, [key | rest], target)
       when is_list(value) do
    with {:ok, info} <- member_info(datainfo, key),
         {:ok, index} <- tuple_index(key),
         true <- index < length(value) do
      List.replace_at(value, index, put_validated(Enum.at(value, index), info, rest, target))
    else
      _ -> value
    end
  end

  defp put_validated(value, _datainfo, _path, _target), do: value

  # The top-level field is read in templates as `form[:value]`, nested fields
  # as `form["value.member"]`; Phoenix.HTML.Form matches errors by that exact
  # key, so only "value" is an atom.
  defp error_key("value"), do: :value
  defp error_key(target) when is_binary(target), do: target

  defp has_error?(form, target), do: List.keymember?(form.errors, error_key(target), 0)

  defp put_error(form, target, msg),
    do: %{
      form
      | errors: List.keystore(form.errors, error_key(target), 0, {error_key(target), {msg, []}})
    }

  defp delete_error(form, target),
    do: %{form | errors: List.keydelete(form.errors, error_key(target), 0)}

  def validate_modal(unsigned_params, datainfo, modal_form) do
    targets = List.wrap(unsigned_params["_target"])

    modal_form =
      Enum.reduce(targets, modal_form, fn target, form ->
        path = String.split(target, ".")

        case get_datainfo_by_path(datainfo, path) do
          nil ->
            # not a field of this parameter (e.g. a hidden input)
            form

          field_info ->
            form = validate_field(unsigned_params[target], target, field_info, form)
            merge_into_value(form, unsigned_params, target, path, datainfo)
        end
      end)

    unsigned_params = Map.put(unsigned_params, "value", modal_form.params["value"])

    # Finally, validate the entire value field to ensure overall consistency
    validate_field(unsigned_params["value"], "value", datainfo, modal_form)
  end

  # Copy a valid member field into the JSON of the whole value. Skipped for the
  # value field itself and while the whole value is not valid JSON.
  defp merge_into_value(form, _params, "value", _path, _datainfo), do: form

  defp merge_into_value(form, params, target, path, datainfo) do
    with false <- has_error?(form, target),
         {:ok, value} <- Jason.decode(params["value"] || ""),
         {:ok, member} <- Jason.decode(params[target] || "") do
      updated = value |> put_validated(datainfo, path, member) |> Jason.encode!(pretty: true)

      %{
        form
        | params: Map.put(form.params, "value", updated),
          source: Map.put(form.source, "value", updated)
      }
    else
      _ -> form
    end
  end

  def validate_field(new_field_value, target, datainfo, form) do
    case Jason.decode(new_field_value || "") do
      {:ok, value} ->
        case validate_against_datainfo(datainfo, value) do
          {:ok, _} ->
            form = delete_error(form, target)

            %{
              form
              | params: Map.put(form.params, target, new_field_value),
                source: Map.put(form.source, target, new_field_value)
            }

          {:error, msg} ->
            put_error(form, target, msg)
        end

      {:error, _} ->
        put_error(form, target, "Invalid JSON format")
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
    raw = String.trim(raw || "")
    type = datainfo["type"]

    cond do
      raw == "" ->
        []

      type in ["double", "scaled", "int"] and Regex.match?(~r/^[+-]?\d*,\d+$/, raw) ->
        [value: {"Use a decimal point, e.g. #{String.replace(raw, ",", ".")}", []}]

      type in ["double", "scaled", "int"] ->
        [value: {"Not a number", []}]

      true ->
        [value: {"Invalid JSON format", []}]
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

  def validate_enum(datainfo, value) do
    if not is_integer(value) do
      {:error, "Enum value must be an integer"}
    else
      # Check if value is in the members values
      if Map.values(datainfo["members"]) |> Enum.member?(value) do
        {:ok, value}
      else
        valid_values = Map.values(datainfo["members"]) |> Enum.join(", ")
        {:error, "Invalid enum value. Must be one of: #{valid_values}"}
      end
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
    try do
      decoded = Base.decode64!(value)
      size = byte_size(decoded)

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
  end

  def validate_array(datainfo, value) do
    if not is_list(value) do
      {:error, "Value must be an array"}
    else
      size = length(value)

      cond do
        Map.has_key?(datainfo, "maxlen") and size > datainfo["maxlen"] ->
          {:error, "Array exceeds maximum length of #{datainfo["maxlen"]} items"}

        Map.has_key?(datainfo, "minlen") and size < datainfo["minlen"] ->
          {:error, "Array is shorter than minimum length of #{datainfo["minlen"]} items"}

        true ->
          # Validate each element against the member type
          results = Enum.map(value, &validate_against_datainfo(datainfo["members"], &1))
          errors = Enum.filter(results, fn {status, _} -> status == :error end)

          if Enum.empty?(errors) do
            {:ok, value}
          else
            # Return first error
            hd(errors)
          end
      end
    end
  end

  def validate_tuple(datainfo, value) do
    if not is_list(value) do
      {:error, "Value must be a tuple (JSON array)"}
    else
      value_size = length(value)
      expected_size = length(datainfo["members"])

      if value_size != expected_size do
        {:error, "Tuple must have exactly #{expected_size} elements, got #{value_size}"}
      else
        # Validate each element against corresponding member type
        results =
          Enum.zip(value, datainfo["members"])
          |> Enum.map(fn {val, type} -> validate_against_datainfo(type, val) end)

        errors = Enum.filter(results, fn {status, _} -> status == :error end)

        if Enum.empty?(errors) do
          {:ok, value}
        else
          # Return first error
          hd(errors)
        end
      end
    end
  end

  def validate_struct(datainfo, value) do
    if not is_map(value) do
      {:error, "Value must be a struct (JSON object)"}
    else
      # Get required member keys (all members except optional ones)
      optional_members = Map.get(datainfo, "optional", [])
      required_keys = Map.keys(datainfo["members"]) -- optional_members

      # Check if all required keys are present
      missing_keys = Enum.filter(required_keys, fn key -> not Map.has_key?(value, key) end)

      if not Enum.empty?(missing_keys) do
        {:error, "Missing required fields: #{Enum.join(missing_keys, ", ")}"}
      else
        # Validate each present field against its type definition
        results =
          for {k, v} <- value, Map.has_key?(datainfo["members"], k) do
            member_type = datainfo["members"][k]
            {k, validate_against_datainfo(member_type, v)}
          end

        errors = Enum.filter(results, fn {_, {status, _}} -> status == :error end)

        if Enum.empty?(errors) do
          {:ok, value}
        else
          # Return first error with field name
          {field, {_, msg}} = hd(errors)
          {:error, "Field '#{field}': #{msg}"}
        end
      end
    end
  end

  def validate_matrix(datainfo, value) do
    # Matrix is transmitted as a JSON object with "len" and "blob" fields
    if not is_map(value) do
      {:error, "Matrix must be a JSON object"}
    else
      if not (Map.has_key?(value, "len") and Map.has_key?(value, "blob")) do
        {:error, "Matrix must have 'len' and 'blob' fields"}
      else
        len = value["len"]
        blob = value["blob"]

        # Validate dimensions
        if not is_list(len) do
          {:error, "Matrix 'len' field must be an array"}
        else
          expected_dimensions = length(datainfo["names"])
          actual_dimensions = length(len)

          if expected_dimensions != actual_dimensions do
            {:error,
             "Matrix has wrong number of dimensions (expected #{expected_dimensions}, got #{actual_dimensions})"}
          else
            # Check dimension lengths against maxlen
            dim_errors =
              Enum.zip(len, datainfo["maxlen"])
              |> Enum.filter(fn {actual, max} -> actual > max end)

            if not Enum.empty?(dim_errors) do
              {actual, max} = hd(dim_errors)
              {:error, "Matrix dimension exceeds maximum length (#{actual} > #{max})"}
            else
              try do
                # Try to decode the blob (just for validation)
                _decoded = Base.decode64!(blob)
                {:ok, value}
              rescue
                _ -> {:error, "Invalid base64 encoded matrix data"}
              end
            end
          end
        end
      end
    end
  end
end
