defmodule SecantService.AcquisitionData.DecodeTest do
  use ExUnit.Case, async: true

  alias SecantService.AcquisitionData.Decode

  @matrix %{
    "type" => "matrix",
    "elementtype" => "<f4",
    "names" => ["x", "y"],
    "maxlen" => [100, 100]
  }

  defp array(type, maxlen \\ 1_000_000),
    do: %{"type" => "array", "maxlen" => maxlen, "members" => %{"type" => type}}

  describe "matrix" do
    test "the spec's example is kept raw, first dimension fastest" do
      value = %{"len" => [2, 3], "blob" => "AACAPwAAAEAAAEBAAACAQAAAoEAAAMBA"}

      assert {:ok, %{elementtype: "<f4", len: [2, 3], data: data}} =
               Decode.normalise(:matrix, @matrix, value)

      assert byte_size(data) == 24
      assert Decode.to_numbers("<f4", data) == [1.0, 2.0, 3.0, 4.0, 5.0, 6.0]
    end

    test "a blob of the wrong size is refused" do
      value = %{"len" => [2, 3], "blob" => Base.encode64(<<0::32>>)}

      assert {:error, "Matrix blob holds 4 bytes, expected 24"} =
               Decode.normalise(:matrix, @matrix, value)
    end

    test "a wrong dimension count is refused" do
      value = %{"len" => [6], "blob" => "AACAPwAAAEAAAEBAAACAQAAAoEAAAMBA"}

      assert {:error, "Matrix has wrong number of dimensions" <> _} =
               Decode.normalise(:matrix, @matrix, value)
    end

    test "an unknown element type is refused" do
      value = %{"len" => [1, 1], "blob" => Base.encode64(<<0>>)}
      di = %{@matrix | "elementtype" => "<f1"}
      assert {:error, "unknown element type" <> _} = Decode.normalise(:matrix, di, value)
    end

    test "every SECoP element type reads back" do
      for {et, bits, values} <- [
            {"<u1", <<1, 255>>, [1, 255]},
            {">i2", <<-2::signed-big-16, 7::signed-big-16>>, [-2, 7]},
            {"<i4", <<-5::signed-little-32>>, [-5]},
            {">u8", <<9::unsigned-big-64>>, [9]},
            {">f8", <<1.5::float-big-64>>, [1.5]},
            {"<f2", <<0.5::float-little-16>>, [0.5]}
          ] do
        assert Decode.to_numbers(et, bits) == values, et
      end
    end

    test "NaN keeps its place as nil" do
      nan = <<0, 0, 0xC0, 0x7F>>
      assert Decode.to_numbers("<f4", nan <> <<2.0::float-little-32>>) == [nil, 2.0]
    end
  end

  describe "arrays" do
    test "doubles become <f8, integers among them included" do
      assert {:ok, %{elementtype: "<f8", len: [3], data: data}} =
               Decode.normalise({:array, :f8}, array("double"), [0.0, 0.5, 1])

      assert data == <<0.0::float-little-64, 0.5::float-little-64, 1.0::float-little-64>>
    end

    test "ints become <i8" do
      assert {:ok, %{elementtype: "<i8", len: [2], data: data}} =
               Decode.normalise({:array, :i8}, array("int"), [3, -4])

      assert Decode.to_numbers("<i8", data) == [3, -4]
    end

    test "a non-numeric member is refused" do
      assert {:error, _} = Decode.normalise({:array, :f8}, array("double"), [1.0, "x"])
      assert {:error, _} = Decode.normalise({:array, :i8}, array("int"), [1, 2.5])
      assert {:error, _} = Decode.normalise({:array, :f8}, array("double"), %{"len" => [1]})
    end

    test "an int out of int64 is refused" do
      assert {:error, "9223372036854775808 is out of the int64 range"} =
               Decode.normalise({:array, :i8}, array("int"), [9_223_372_036_854_775_808])
    end
  end

  describe "truncated?" do
    test "a dimension at its declared maxlen" do
      assert Decode.truncated?([100_000], array("double", 100_000))
      refute Decode.truncated?([99_999], array("double", 100_000))
    end

    test "a matrix counts only its last (sample) dimension" do
      # maxlen [100, 100]: 3 samples of 100 values each
      refute Decode.truncated?([100, 3], @matrix)
      assert Decode.truncated?([3, 100], @matrix)
      assert Decode.truncated?([100], %{"type" => "matrix", "maxlen" => [100]})
    end

    test "not below a larger declared maxlen" do
      refute Decode.truncated?([100_000], array("double", 1_000_000))
    end
  end

  describe "encode and decode" do
    test "give back the same bytes for every element size" do
      for type <- ["<u1", "<i2", ">i4", "<f4", "<i8", ">f8"], n <- [0, 1, 2, 1000] do
        {:ok, size} = Decode.element_size(type)
        # slowly rising numbers, which compress
        rising = for k <- 1..n//1, into: <<>>, do: <<k::size(size)-unit(8)>>
        random = :crypto.strong_rand_bytes(n * size)

        for data <- [rising, random] do
          {encoding, encoded} = Decode.encode(%{elementtype: type, len: [n], data: data})
          assert Decode.decode(encoding, type, encoded) == data
        end

        if n == 1000 do
          stored = %{elementtype: type, len: [n], data: rising}
          assert {:shuffle_zstd, _} = Decode.encode(stored)
        end
      end
    end

    test "compress samples that change slowly" do
      data = for k <- 1..10_000, into: <<>>, do: <<k * 0.5::float-little-64>>

      assert {:shuffle_zstd, encoded} =
               Decode.encode(%{elementtype: "<f8", len: [10_000], data: data})

      assert byte_size(encoded) < byte_size(data) / 10
    end

    test "leave samples as they are when compressing does not make them smaller" do
      data = :crypto.strong_rand_bytes(8_000)
      assert Decode.encode(%{elementtype: "<f8", len: [1_000], data: data}) == {:raw, data}
      assert Decode.encode(%{elementtype: "<f8", len: [0], data: <<>>}) == {:raw, <<>>}
    end
  end

  describe "thin" do
    test "1 000 000 points thin to 20 000 at stride 50" do
      {:ok, stored} = Decode.normalise({:array, :i8}, array("int"), Enum.to_list(0..999_999))
      assert {50, thinned} = Decode.thin(stored)

      numbers = Decode.to_numbers("<f8", thinned)
      assert length(numbers) == 20_000
      assert Enum.take(numbers, 3) == [0.0, 50.0, 100.0]
      assert List.last(numbers) == 999_950.0
    end

    test "5 000 points are all kept" do
      {:ok, stored} =
        Decode.normalise({:array, :f8}, array("double"), Enum.map(1..5_000, &(&1 * 1.0)))

      assert {1, thinned} = Decode.thin(stored)
      assert Decode.to_numbers("<f8", thinned) == Enum.map(1..5_000, &(&1 * 1.0))
    end

    test "nothing to thin in an empty channel" do
      {:ok, stored} = Decode.normalise({:array, :f8}, array("double"), [])
      assert Decode.thin(stored) == {1, <<>>}
    end

    test "a given stride is used as is" do
      {:ok, stored} = Decode.normalise({:array, :f8}, array("double"), [0.0, 1.0, 2.0, 3.0, 4.0])
      assert {2, thinned} = Decode.thin(stored, 2)
      assert Decode.to_numbers("<f8", thinned) == [0.0, 2.0, 4.0]
    end

    test "a matrix of more than one dimension has no thinned copy" do
      {:ok, stored} =
        Decode.normalise(:matrix, @matrix, %{
          "len" => [2, 3],
          "blob" => "AACAPwAAAEAAAEBAAACAQAAAoEAAAMBA"
        })

      assert Decode.thin(stored) == nil
    end
  end

  describe "join" do
    defp chunk(start, values, inner \\ []) do
      count = div(length(values), max(Enum.product(inner), 1))
      data = for v <- values, into: <<>>, do: <<v * 1.0::float-little-64>>
      %{start: start, count: count, elementtype: "<f8", len: inner ++ [count], data: data}
    end

    test "joins chunks in index order, taking each index once" do
      chunks = [chunk(3, [3, 4]), chunk(0, [0, 1, 2]), chunk(2, [2, 3]), chunk(5, [5])]
      joined = Decode.join(chunks)

      assert joined.len == [6]
      assert Decode.to_numbers("<f8", joined.data) == [0.0, 1.0, 2.0, 3.0, 4.0, 5.0]
      assert Decode.joined_end(chunks) == 6
    end

    test "stops at a gap" do
      chunks = [chunk(0, [0, 1]), chunk(3, [3])]
      assert Decode.join(chunks).len == [2]
      assert Decode.joined_end(chunks) == 2
    end

    test "stops at a chunk of another shape" do
      for other <- [chunk(2, [2, 3], [2]), %{chunk(2, [2]) | elementtype: ">f8"}] do
        assert Decode.join([chunk(0, [0, 1]), other]).len == [2]
        assert Decode.joined_end([chunk(0, [0, 1]), other]) == 2
        assert Decode.stored_end([chunk(0, [0, 1]), other]) > 2
      end

      assert Decode.join([%{chunk(0, [0]) | elementtype: "<f3"}]) == nil
    end

    test "tells whether joined samples hold those of every chunk" do
      chunks = [chunk(0, [0, 1, 2, 3]), chunk(2, [2, 3])]
      joined = Decode.join(chunks)
      assert Decode.covers?(joined, chunks)

      for more <- [chunk(3, [3, 4]), chunk(5, [5]), chunk(2, [1, 2, 3, 4], [2])],
          do: refute(Decode.covers?(joined, [more | chunks]))
    end

    test "joins samples that are arrays along the last dimension" do
      joined = Decode.join([chunk(0, [0, 1, 2, 3], [2]), chunk(2, [4, 5], [2])])
      assert joined.len == [2, 3]
      assert Decode.to_numbers("<f8", joined.data) == [0.0, 1.0, 2.0, 3.0, 4.0, 5.0]
    end

    test "nothing without a chunk at 0" do
      assert Decode.join([chunk(1, [1])]) == nil
      assert Decode.join([]) == nil
      assert Decode.joined_end([chunk(1, [1])]) == 0
    end
  end
end
