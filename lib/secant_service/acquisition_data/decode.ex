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

  In the database the samples are compressed without loss (`encode/1`,
  `decode/3`): their bytes are regrouped by position within the element (all
  first bytes, then all second bytes, ...), which puts the slowly changing
  sign and exponent bytes next to each other, and then compressed with zstd.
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

  @doc """
  `value` with every map key a string. The client decodes a reply's keys
  that already exist as atoms into atoms (`SecantClient.Parser`), so which
  keys of a struct or matrix arrive as atoms depends on the running system.
  """
  def string_keys(%{} = map) when not is_struct(map),
    do: Map.new(map, fn {key, value} -> {to_string(key), string_keys(value)} end)

  def string_keys(list) when is_list(list), do: Enum.map(list, &string_keys/1)
  def string_keys(value), do: value

  defp check_matrix_and_decode(datainfo, value) when is_map(value) do
    value = string_keys(value)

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
  The samples as stored in the database, `{encoding, binary}`: compressed
  (`:shuffle_zstd`), or as they are (`:raw`) when that is not smaller.
  """
  @spec encode(stored()) :: {:raw | :shuffle_zstd, binary()}
  def encode(%{elementtype: elementtype, data: data}) do
    {:ok, size} = element_size(elementtype)

    compressed =
      data |> shuffle(size) |> :zstd.compress(%{compressionLevel: 3}) |> IO.iodata_to_binary()

    if byte_size(compressed) < byte_size(data),
      do: {:shuffle_zstd, compressed},
      else: {:raw, data}
  end

  @doc "The samples `encode/1` was given."
  @spec decode(:raw | :shuffle_zstd, String.t(), binary()) :: binary()
  def decode(:raw, _elementtype, data), do: data

  def decode(:shuffle_zstd, elementtype, data) do
    {:ok, size} = element_size(elementtype)
    data |> :zstd.decompress() |> IO.iodata_to_binary() |> unshuffle(size)
  end

  defp shuffle(data, 1), do: data

  defp shuffle(data, size) do
    for k <- 0..(size - 1), into: <<>> do
      rest = size - k - 1
      for <<_::binary-size(^k), byte, _::binary-size(^rest) <- data>>, into: <<>>, do: <<byte>>
    end
  end

  defp unshuffle(data, 1), do: data

  # One function per element size: walking the parts side by side as binaries
  # is ten times faster than zipping lists of bytes.
  defp unshuffle(data, size) do
    n = div(byte_size(data), size)

    case for(k <- 0..(size - 1), do: binary_part(data, k * n, n)) do
      [a, b] -> zip(a, b, <<>>)
      [a, b, c, d] -> zip(a, b, c, d, <<>>)
      [a, b, c, d, e, f, g, h] -> zip(a, b, c, d, e, f, g, h, <<>>)
    end
  end

  defp zip(<<a, as::binary>>, <<b, bs::binary>>, acc), do: zip(as, bs, <<acc::binary, a, b>>)
  defp zip(<<>>, <<>>, acc), do: acc

  defp zip(<<a, as::binary>>, <<b, bs::binary>>, <<c, cs::binary>>, <<d, ds::binary>>, acc),
    do: zip(as, bs, cs, ds, <<acc::binary, a, b, c, d>>)

  defp zip(<<>>, <<>>, <<>>, <<>>, acc), do: acc

  defp zip(
         <<a, as::binary>>,
         <<b, bs::binary>>,
         <<c, cs::binary>>,
         <<d, ds::binary>>,
         <<e, es::binary>>,
         <<f, fs::binary>>,
         <<g, gs::binary>>,
         <<h, hs::binary>>,
         acc
       ),
       do: zip(as, bs, cs, ds, es, fs, gs, hs, <<acc::binary, a, b, c, d, e, f, g, h>>)

  defp zip(<<>>, <<>>, <<>>, <<>>, <<>>, <<>>, <<>>, <<>>, acc), do: acc

  @doc """
  Whether the node's buffer was full: the number of samples reached the
  declared `maxlen` (a number for an array; for a matrix, its last entry,
  the sample dimension). The node may have dropped samples then.
  """
  def truncated?([_ | _] = len, %{"type" => "matrix", "maxlen" => [_ | _] = maxlen}),
    do: List.last(len) >= List.last(maxlen)

  def truncated?([n], %{"maxlen" => max}) when is_integer(max), do: n >= max
  def truncated?(_len, _datainfo), do: false

  @doc """
  Joins the chunks of one channel (maps with `start`, `count`,
  `elementtype`, `len` and `data`) into the stored form of its samples from
  index 0. Overlapping chunks give each index once. Joining stops at the
  first gap, or at a chunk whose element type or inner dimensions differ.
  nil when no chunk starts at 0, or its element type is unknown.
  """
  def join(chunks) do
    with [%{start: 0, elementtype: type, len: len} | _] = sorted <- in_order(chunks),
         {:ok, size} <- element_size(type) do
      inner = Enum.drop(len, -1)
      shape = {type, inner, size * Enum.product(inner)}
      {n, parts} = Enum.reduce_while(sorted, {0, []}, &join_chunk(&1, &2, shape))

      %{
        elementtype: type,
        len: inner ++ [n],
        data: parts |> Enum.reverse() |> IO.iodata_to_binary()
      }
    else
      _ -> nil
    end
  end

  defp in_order(chunks), do: Enum.sort_by(chunks, &{&1.start, -&1.count})

  # `n`: samples joined so far; `sample`: bytes per sample
  defp join_chunk(chunk, {n, parts} = acc, {type, inner, sample}) do
    cond do
      chunk.elementtype != type or Enum.drop(chunk.len, -1) != inner or chunk.start > n ->
        {:halt, acc}

      chunk.start + chunk.count <= n ->
        {:cont, acc}

      true ->
        skip = (n - chunk.start) * sample
        part = binary_part(chunk.data, skip, byte_size(chunk.data) - skip)
        {:cont, {chunk.start + chunk.count, [part | parts]}}
    end
  end

  @doc "The first `n` samples of stored data (along its last dimension); nil stays nil."
  def take(nil, _n), do: nil

  def take(%{len: len, elementtype: type, data: data} = stored, n) do
    inner = Enum.drop(len, -1)
    n = min(n, List.last(len))
    {:ok, size} = element_size(type)
    bytes = n * size * Enum.product(inner)
    %{stored | len: inner ++ [n], data: binary_part(data, 0, bytes)}
  end

  @doc """
  The end of the samples `join/1` would join from `chunks` (which need no
  `data`): the index after the last one, 0 when none starts at 0.
  """
  def joined_end(chunks) do
    sorted = in_order(chunks)
    shape = sorted |> List.first() |> shape()

    sorted |> Enum.take_while(&(shape(&1) == shape)) |> stored_end()
  end

  @doc """
  The end of the samples from index 0 on that `chunks` hold without a gap,
  whether or not they can be joined.
  """
  def stored_end(chunks) do
    chunks
    |> in_order()
    |> Enum.reduce_while(0, fn chunk, n ->
      if chunk.start > n, do: {:halt, n}, else: {:cont, max(n, chunk.start + chunk.count)}
    end)
  end

  @doc "Whether `stored` has every sample of `chunks`."
  def covers?(stored, chunks) do
    shape = shape(stored)
    count = List.last(stored.len)
    Enum.all?(chunks, &(shape(&1) == shape and &1.start + &1.count <= count))
  end

  defp shape(nil), do: nil
  defp shape(%{elementtype: type, len: len}), do: {type, Enum.drop(len, -1)}

  @doc """
  The thinned copy of one-dimensional data, as `{stride, binary}`: every
  `stride`-th sample from index 0, as `"<f8"`. The stride is given, or else
  the smallest that keeps at most #{@thin_points} points (`thin_stride/1`).
  Channels thinned with the same stride keep the same indices. nil for more
  than one dimension.
  """
  def thin(stored, stride \\ nil)

  def thin(%{elementtype: elementtype, len: [n], data: data}, stride) do
    stride = stride || thin_stride(n)
    {:ok, size} = element_size(elementtype)

    thinned =
      for i <- 0..(n - 1)//stride, n > 0, into: <<>> do
        data |> binary_part(i * size, size) |> element(elementtype) |> f8()
      end

    {stride, thinned}
  end

  def thin(_stored, _stride), do: nil

  @doc "The smallest stride that thins `n` samples to at most #{@thin_points} points."
  def thin_stride(n), do: max(1, div(n + @thin_points - 1, @thin_points))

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
