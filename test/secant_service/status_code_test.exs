defmodule SecantService.StatusCodeTest do
  use SecantService.DataCase, async: true

  alias SecantService.Repo
  alias SecantService.StatusCode

  test "the range of a code and its name" do
    for {codes, range, name} <- [
          {[0, 99], :disabled, "DISABLED"},
          {[100, 199], :idle, "IDLE"},
          {[200, 299], :warning, "WARN"},
          {[300, 399], :busy, "BUSY"},
          {[400, 499], :error, "ERROR"},
          {[-1, 500, nil, 100.5], :unknown, nil}
        ],
        code <- codes do
      assert {code, StatusCode.range(code), StatusCode.range_name(code)} == {code, range, name}
    end
  end

  test "the codes of a controller that is busy, preparing or prepared" do
    codes = Enum.to_list(-200..600) ++ [nil, "300", 300.5]

    assert Enum.filter(codes, &StatusCode.busy?/1) == Enum.to_list(300..399)
    assert Enum.filter(codes, &StatusCode.preparing?/1) == Enum.to_list(340..349)

    assert Enum.filter(codes, &StatusCode.prepared?/1) ==
             Enum.concat([150..159, 250..259, 450..459])
  end

  test "the activity class of a code, the same in SQL" do
    for {code, class} <-
          [{300, "busy"}, {339, "busy"}, {340, "prep"}, {350, "busy"}] ++
            [{150, "held"}, {100, "other"}, {400, "other"}, {550, "other"}] do
      assert {code, StatusCode.activity_class(code)} == {code, class}
    end

    assert StatusCode.activity_class(nil) == nil

    %{rows: rows} =
      Repo.query!("""
      SELECT code, #{StatusCode.activity_class_sql("code")}
      FROM generate_series(-200::bigint, 1100) AS code ORDER BY code
      """)

    assert rows == for(code <- -200..1100, do: [code, StatusCode.activity_class(code)])
  end
end
