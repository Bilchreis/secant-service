defmodule SecantService.ValuePath do
  @moduledoc """
  Paths into SECoP values: struct members by name, tuple and array elements
  by index, as `"valves.v3"` or `"composition.2"`. Tuple elements can also be
  written `f0`, `f1`, … as `SecantService.NodeControl` names them.

  The functions walk a value together with its datainfo, so a path only
  resolves where the datainfo declares it. They read live values (members
  that are existing atoms arrive as atom keys) and stored values (string
  keys) alike, create no atoms, and never raise: anything that does not fit
  gives `:error`.
  """

  @type path :: [String.t()]

  @doc "Splits a dotted path; nil or `\"\"` is the whole value (`[]`)."
  def parse(nil), do: []
  def parse(""), do: []
  def parse(path) when is_binary(path), do: String.split(path, ".")
  def parse(path) when is_list(path), do: path

  @doc """
  The datainfo of the member `path` leads to, read from the datainfo alone:
  `{:ok, member_datainfo}` or `:error`.
  """
  def info(datainfo, path) do
    Enum.reduce_while(parse(path), {:ok, datainfo}, fn segment, {:ok, info} ->
      case member_info(info, segment) do
        {:ok, member, _key} -> {:cont, {:ok, member}}
        :error -> {:halt, :error}
      end
    end)
  end

  @doc """
  The keys `path` leads through in a stored value, as strings: struct
  members by name, tuple and array elements by index (`"f1"` becomes
  `"1"`). `{:ok, keys}` or `:error`, read from the datainfo alone. They
  address the value as JSON (`value_json #> keys`).
  """
  def keys(datainfo, path) do
    parse(path)
    |> Enum.reduce_while({:ok, datainfo, []}, fn segment, {:ok, info, keys} ->
      case member_info(info, segment) do
        {:ok, member, {:struct, name}} -> {:cont, {:ok, member, [name | keys]}}
        {:ok, member, {:index, index}} -> {:cont, {:ok, member, [to_string(index) | keys]}}
        :error -> {:halt, :error}
      end
    end)
    |> case do
      {:ok, _info, keys} -> {:ok, Enum.reverse(keys)}
      :error -> :error
    end
  end

  @doc """
  The member `path` leads to in `value`, with its datainfo:
  `{:ok, member_value, member_datainfo}` or `:error`.
  """
  def get(value, datainfo, path) do
    Enum.reduce_while(parse(path), {:ok, value, datainfo}, fn segment, {:ok, current, info} ->
      with {:ok, member, key} <- member_info(info, segment),
           {:ok, next} <- fetch(current, key) do
        {:cont, {:ok, next, member}}
      else
        _ -> {:halt, :error}
      end
    end)
  end

  @doc "The value with string keys throughout (a JSON round trip)."
  def stringify(value), do: value |> Jason.encode!() |> Jason.decode!()

  @doc """
  Fetches a struct member by string name from a map that may have string keys
  (stored) or existing atom keys (live), without creating new atoms.
  """
  def fetch_member(map, name) when is_map(map) and is_binary(name),
    do: fetch(map, {:struct, name})

  def fetch_member(_map, _name), do: :error

  @doc """
  Replaces the member `path` leads to in a stringified `value` (see
  `stringify/1`) with `new`: `{:ok, updated}` or `:error`.
  """
  def put(value, datainfo, path, new), do: do_put(value, datainfo, parse(path), new)

  defp do_put(_value, _datainfo, [], new), do: {:ok, new}

  defp do_put(value, datainfo, [segment | rest], new) do
    with {:ok, member, key} <- member_info(datainfo, segment),
         {:ok, current} <- current(value, datainfo, key, rest),
         {:ok, updated} <- do_put(current, member, rest, new) do
      store(value, key, updated)
    else
      _ -> :error
    end
  end

  # the member to change; an optional struct member the value leaves out can
  # still be set when it is the path's last step (a required one missing
  # means the value does not fit)
  defp current(value, datainfo, {:struct, name} = key, []) when is_map(value) do
    case fetch(value, key) do
      {:ok, member} ->
        {:ok, member}

      :error ->
        if name in List.wrap(Map.get(datainfo, "optional", [])), do: {:ok, nil}, else: :error
    end
  end

  defp current(value, _datainfo, key, _rest), do: fetch(value, key)

  @doc """
  The value to send to change only the member `path` leads to, when the
  datainfo allows leaving the rest out: `{:ok, branch}` when every struct on
  the path lists all the members beside the path in its `optional`, and
  `:full` otherwise, including any path through a tuple or array element (the
  whole value must then be sent). An empty path is the whole value.
  """
  def partial(datainfo, path, new), do: branch(datainfo, parse(path), new)

  defp branch(_datainfo, [], new), do: {:ok, new}

  defp branch(%{"type" => "struct", "members" => members} = info, [name | rest], new)
       when is_map(members) do
    optional = List.wrap(Map.get(info, "optional", []))

    with {:ok, member} <- Map.fetch(members, name),
         true <- Enum.all?(Map.keys(members) -- [name], &(&1 in optional)),
         {:ok, inner} <- branch(member, rest, new) do
      {:ok, %{name => inner}}
    else
      _ -> :full
    end
  end

  defp branch(_datainfo, _path, _new), do: :full

  # The datainfo of one step and the key to read it with: `{:struct, name}`,
  # or `{:index, i}` for tuples and arrays.
  defp member_info(%{"type" => "struct", "members" => members}, name) when is_map(members) do
    case Map.fetch(members, name) do
      {:ok, member} when is_map(member) -> {:ok, member, {:struct, name}}
      _ -> :error
    end
  end

  defp member_info(%{"type" => "tuple", "members" => members}, segment) when is_list(members) do
    with {:ok, index} <- tuple_index(segment),
         member when is_map(member) <- Enum.at(members, index) do
      {:ok, member, {:index, index}}
    else
      _ -> :error
    end
  end

  defp member_info(%{"type" => "array", "members" => member} = info, segment)
       when is_map(member) do
    with {:ok, index} <- index(segment),
         true <- not is_integer(info["maxlen"]) or index < info["maxlen"] do
      {:ok, member, {:index, index}}
    else
      _ -> :error
    end
  end

  defp member_info(_datainfo, _segment), do: :error

  defp tuple_index("f" <> digits), do: index(digits)
  defp tuple_index(segment), do: index(segment)

  # a plain index, one way to write each: no leading zeros, at most 9 digits
  defp index(segment) when is_binary(segment) do
    if Regex.match?(~r/\A(0|[1-9]\d{0,8})\z/, segment),
      do: {:ok, String.to_integer(segment)},
      else: :error
  end

  defp fetch(value, {:struct, name}) when is_map(value) do
    case Map.fetch(value, name) do
      {:ok, member} ->
        {:ok, member}

      :error ->
        # live values: members that are existing atoms arrive as atom keys
        Enum.find_value(value, :error, fn
          {key, member} when is_atom(key) -> if Atom.to_string(key) == name, do: {:ok, member}
          _ -> nil
        end)
    end
  end

  defp fetch(value, {:index, index}) when is_list(value) and index < length(value),
    do: {:ok, Enum.at(value, index)}

  defp fetch(_value, _key), do: :error

  defp store(value, {:struct, name}, new) when is_map(value), do: {:ok, Map.put(value, name, new)}

  defp store(value, {:index, index}, new) when is_list(value) and index < length(value),
    do: {:ok, List.replace_at(value, index, new)}

  defp store(_value, _key, _new), do: :error
end
