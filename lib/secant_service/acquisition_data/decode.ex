defmodule SecantService.AcquisitionData.Decode do
  @moduledoc """
  Turns what an acquisition channel's `get_data` returns into the stored
  form: raw samples in a binary, with their SECoP element type and the
  length of each dimension. Reading them back needs only those two.

    * A `matrix` (`{"len": [...], "blob": base64}`) is kept as the node sent
      it, in its `elementtype`; the first dimension varies fastest.
    * An array of `double` becomes `"<f8"`, an array of `int` `"<i8"`, with
      one dimension. So the switch of a node from arrays to matrices changes
      nothing for readers.

  Element types are SECoP's: `<` or `>` for the byte order, `i`, `u` or `f`,
  and the size in bytes (1, 2, 4 or 8; floats 2, 4 or 8).
  """

  import Bitwise, only: [bsl: 2]

  @thin_points 20_000
  @int64_min -bsl(1, 63)
  @int64_max bsl(1, 63) - 1

  @type stored :: %{elementtype: String.t(), len: [non_neg_integer()], data: binary()}

  @doc "Most points a thinned copy holds."
  def thin_points, do: @thin_points

  @doc """
  The stored form of a `get_data` result `value`, for a channel of `kind`
  (`:matrix` or `{:array, :f8 | :i8}`) whose result datainfo is `datainfo`.
  """
  @spec normalise(:matrix | {:array, :f8 | :i8}, map(), term()) ::
          {:ok, stored()} | {:error, String.t()}
  def normalise(:matrix, datainfo, value) do
    with {:ok, len, data} <- check_matrix_and_decode(datainfo, value),
         {:ok, size} <- element_size(datainfo["elementtype"]),
         :ok <- check_size(data, len, size) do
      {:ok, %{elementtype: datainfo["elementtype"], len: len, data: data}}
    end
  end

  def normalise({:array, type}, _datainfo, values) when is_list(values) do
    case pack(type, values, []) do
      {:ok, data} -> {:ok, %{elementtype: elementtype(type), len: [length(values)], data: data}}
      {:error, _} = error -> error
    end
  end

  def normalise({:array, _type}, _datainfo, _value), do: {:error, "result is not an array"}

  defp elementtype(:f8), do: "<f8"
  defp elementtype(:i8), do: "<i8"

  defp pack(_type, [], acc), do: {:ok, acc |> Enum.reverse() |> IO.iodata_to_binary()}

  defp pack(:f8, [x | rest], acc) when is_number(x),
    do: pack(:f8, rest, [<<x * 1.0::float-little-64>> | acc])

  defp pack(:i8, [x | rest], acc) when is_integer(x) and x >= @int64_min and x <= @int64_max,
    do: pack(:i8, rest, [<<x::signed-little-64>> | acc])

  defp pack(:i8, [x | _], _acc) when is_integer(x), do: {:error, "#{x} is out of the int64 range"}
  defp pack(type, [x | _], _acc), do: {:error, "#{inspect(x, limit: 3)} is not #{name(type)}"}

  defp name(:f8), do: "a number"
  defp name(:i8), do: "an integer"

  @doc """
  Checks the shape of a matrix value against its datainfo: a map with a
  `len` list, one entry per dimension, none over its `maxlen`, and a base64
  `blob`. Returns the value. The blob's size is not checked here (a value
  typed in by a user carries no element type); `normalise/3` does.
  """
  def check_matrix(datainfo, value) when is_map(value) do
    case check_matrix_and_decode(datainfo, value) do
      {:ok, _len, _data} -> {:ok, value}
      {:error, _} = error -> error
    end
  end

  def check_matrix(_datainfo, _value), do: {:error, "Matrix must be a JSON object"}

  defp check_matrix_and_decode(datainfo, value) when is_map(value) do
    with {:ok, len} <- fetch_len(value),
         :ok <- require_blob(value),
         :ok <- check_dimensions(datainfo, len),
         {:ok, data} <- decode_blob(value["blob"]) do
      {:ok, len, data}
    end
  end

  defp check_matrix_and_decode(_datainfo, _value), do: {:error, "Matrix must be a JSON object"}

  defp require_blob(%{"blob" => _}), do: :ok
  defp require_blob(_value), do: {:error, "Matrix must have 'len' and 'blob' fields"}

  defp fetch_len(%{"len" => len}) when is_list(len) do
    if Enum.all?(len, &(is_integer(&1) and &1 >= 0)),
      do: {:ok, len},
      else: {:error, "Matrix 'len' field must be an array of lengths"}
  end

  defp fetch_len(%{"len" => _}), do: {:error, "Matrix 'len' field must be an array"}
  defp fetch_len(_value), do: {:error, "Matrix must have 'len' and 'blob' fields"}

  defp check_dimensions(datainfo, len) do
    names = List.wrap(datainfo["names"])
    maxlen = List.wrap(datainfo["maxlen"])

    cond do
      length(names) != length(len) ->
        {:error,
         "Matrix has wrong number of dimensions (expected #{length(names)}, got #{length(len)})"}

      over = Enum.find(Enum.zip(len, maxlen), fn {actual, max} -> actual > max end) ->
        {actual, max} = over
        {:error, "Matrix dimension exceeds maximum length (#{actual} > #{max})"}

      true ->
        :ok
    end
  end

  defp decode_blob(blob) when is_binary(blob) do
    case Base.decode64(blob) do
      {:ok, data} -> {:ok, data}
      :error -> {:error, "Invalid base64 encoded matrix data"}
    end
  end

  defp decode_blob(_blob), do: {:error, "Invalid base64 encoded matrix data"}

  defp check_size(data, len, size) do
    expected = Enum.product(len) * size

    if byte_size(data) == expected,
      do: :ok,
      else: {:error, "Matrix blob holds #{byte_size(data)} bytes, expected #{expected}"}
  end

  @doc "The size in bytes of a SECoP element type, e.g. 4 for `\"<f4\"`."
  def element_size(<<order, type, size>>)
      when order in [?<, ?>] and type in [?i, ?u, ?f] and size in [?1, ?2, ?4, ?8] and
             not (type == ?f and size == ?1),
      do: {:ok, size - ?0}

  def element_size(elementtype), do: {:error, "unknown element type #{inspect(elementtype)}"}

  @doc """
  Whether the node's buffer was full: a dimension reached its declared
  `maxlen` (a list for a matrix, a number for an array). The node may have
  dropped its oldest samples then.
  """
  def truncated?(len, %{"type" => "matrix", "maxlen" => maxlen}) when is_list(maxlen),
    do: Enum.zip(len, maxlen) |> Enum.any?(fn {n, max} -> n >= max end)

  def truncated?([n], %{"maxlen" => max}) when is_integer(max), do: n >= max
  def truncated?(_len, _datainfo), do: false

  @doc """
  The thinned copy of one-dimensional data, as `{stride, binary}`: every
  `stride`-th sample from index 0, as `"<f8"`, at most #{@thin_points}
  points. The stride depends only on the length, so equally long channels are
  thinned at the same indices. nil for more than one dimension.
  """
  def thin(%{elementtype: elementtype, len: [n], data: data}) do
    stride = max(1, div(n + @thin_points - 1, @thin_points))
    {:ok, size} = element_size(elementtype)

    thinned =
      for i <- 0..(n - 1)//stride, into: <<>> do
        data |> binary_part(i * size, size) |> element(elementtype) |> f8()
      end

    {stride, thinned}
  end

  def thin(_stored), do: nil

  # NaN and infinities don't decode as floats: they become nil, so indices hold
  defp f8(x) when is_number(x), do: <<x * 1.0::float-little-64>>
  defp f8(nil), do: <<0, 0, 0, 0, 0, 0, 0xF8, 0x7F>>

  @doc """
  The samples of a stored binary as numbers, in storage order. A float that
  is NaN or infinite comes back as nil, so the indices still line up.
  """
  def to_numbers(elementtype, data) do
    {:ok, size} = element_size(elementtype)
    for <<chunk::binary-size(^size) <- data>>, do: element(chunk, elementtype)
  end

  defp element(chunk, <<order, type, _size>>) do
    bits = bit_size(chunk)

    case {order, type, chunk} do
      {?<, ?f, <<x::float-little-size(^bits)>>} -> x
      {?>, ?f, <<x::float-big-size(^bits)>>} -> x
      {_, ?f, _} -> nil
      {?<, ?i, <<x::signed-little-size(^bits)>>} -> x
      {?>, ?i, <<x::signed-big-size(^bits)>>} -> x
      {?<, ?u, <<x::unsigned-little-size(^bits)>>} -> x
      {?>, ?u, <<x::unsigned-big-size(^bits)>>} -> x
    end
  end
end
