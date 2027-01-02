defmodule SecantService.PlotDB.XY.Quantity do
  @moduledoc """
  One number or state of a parameter that `SecantService.PlotDB.XY` reads, from
  the database or from a live report (`value/2`).

    * `kind`: `:number` (`double`, `int`, `scaled`) or `:state` (a number, enum,
      bool or string, compared as it is stored);
    * `column`: the parameter's value column;
    * `keys`: the path into the stored value: a JSON path under the `"value"` of
      `value_json`, one element index into a numeric array column, or `[]` for
      the whole value;
    * `path`: the path as the view gave it, for live values;
    * `datainfo`: the datainfo the path leads to;
    * `scale`: what a stored scaled number is multiplied by, else nil.
  """

  import SecantService.Util, only: [is_number_type: 1]

  alias SecantService.SecNodes.Reading.Storage
  alias SecantService.ValuePath

  @enforce_keys [:parameter_id, :kind, :column, :keys, :path, :datainfo, :parameter_datainfo]
  defstruct @enforce_keys ++ [:scale]

  @array_columns [:value_float_array, :value_int_array]

  @doc """
  The quantity `path` leads to in `parameter`, or `:error` if there is none of
  `kind`.
  """
  def new(%{id: id, datainfo: datainfo}, path, kind) when kind in [:number, :state] do
    with {:ok, leaf} <- ValuePath.info(datainfo, path),
         true <- of_kind?(leaf, kind),
         {:ok, keys} <- ValuePath.keys(datainfo, path),
         column = Storage.column(datainfo),
         true <- stored?(column, keys) do
      {:ok,
       %__MODULE__{
         parameter_id: id,
         kind: kind,
         column: column,
         keys: keys,
         path: path,
         datainfo: leaf,
         parameter_datainfo: datainfo,
         scale: scale(leaf)
       }}
    else
      _ -> :error
    end
  end

  defp of_kind?(%{"type" => type}, :number), do: is_number_type(type)

  defp of_kind?(%{"type" => type}, :state),
    do: is_number_type(type) or type in ["enum", "bool", "string"]

  defp of_kind?(_datainfo, _kind), do: false

  defp stored?(_column, []), do: true
  defp stored?(:value_json, _keys), do: true
  defp stored?(column, [_index]) when column in @array_columns, do: true
  defp stored?(_column, _keys), do: false

  defp scale(%{"type" => "scaled", "scale" => scale}) when is_number(scale), do: scale * 1.0
  defp scale(_datainfo), do: nil

  @doc """
  The quantity's value in a value the node reported, or nil when it has none of
  its kind there: a float for a number, the stored form for a state.
  """
  def value(%__MODULE__{} = q, raw) do
    case ValuePath.get(raw, q.parameter_datainfo, q.path) do
      {:ok, member, _info} -> cast(q, member)
      :error -> nil
    end
  end

  defp cast(%{kind: :number, scale: nil}, v) when is_number(v), do: v * 1.0
  defp cast(%{kind: :number, scale: scale}, v) when is_number(v), do: v * scale
  defp cast(%{kind: :number}, _v), do: nil
  defp cast(%{kind: :state}, v) when is_atom(v) and v not in [nil, true, false], do: to_string(v)
  defp cast(%{kind: :state}, v) when is_map(v) or is_list(v), do: nil
  defp cast(%{kind: :state} = q, v), do: state(q, v)

  @doc """
  A state value in the form that live and loaded values compare in: a `double`
  is a float, also where the database gives an integer (`to_jsonb(2.0)` is `2`).
  """
  def state(%__MODULE__{datainfo: %{"type" => "double"}}, v) when is_integer(v), do: v * 1.0
  def state(%__MODULE__{}, v), do: v
end
