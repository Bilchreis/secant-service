defmodule SecantService.RowQueueTest do
  use ExUnit.Case, async: true

  alias SecantService.RowQueue

  @down {:error, %DBConnection.ConnectionError{message: "down"}}
  @refused {:error, %RuntimeError{message: "refused"}}

  setup do
    # the exits of crashed writes, as in the processes that use it
    Process.flag(:trap_exit, true)
    :ok
  end

  defp queue(rows), do: Enum.reduce(rows, %RowQueue{}, &RowQueue.put(&2, &1))
  defp row(id, version \\ 1), do: %{id: id, version: version}

  # a write that tells the test, and answers what `answers` has next
  defp writer(answers \\ []) do
    test = self()
    agent = start_supervised!({Agent, fn -> answers end}, id: make_ref())

    fn row ->
      send(test, {:write, row})

      case Agent.get_and_update(agent, &{List.first(&1, {:ok, row}), Enum.drop(&1, 1)}) do
        :exit -> exit(:no_connection)
        :raise -> raise "not a row"
        answer -> answer
      end
    end
  end

  # the next message about the row being written
  defp result(queue) do
    assert_receive message when elem(message, 0) not in [:write, :EXIT]
    RowQueue.result(queue, message)
  end

  defp deadline(ms), do: System.monotonic_time(:millisecond) + ms

  test "rows are written in order, one at a time" do
    write = writer()
    queue = queue([row(:a), row(:b)]) |> RowQueue.flush(write) |> RowQueue.flush(write)
    assert {:written, %{id: :a}, queue} = result(queue)
    refute_received {:write, %{id: :b}}
    assert {:written, %{id: :b}, queue} = queue |> RowQueue.flush(write) |> result()
    assert RowQueue.rows(queue) == []
    assert RowQueue.flush(queue, write) == queue
  end

  test "a newer version replaces the one that waits, in its place" do
    assert [%{id: :a, version: 2}, %{id: :b}] =
             RowQueue.rows(queue([row(:a), row(:b), row(:a, 2)]))
  end

  test "a newer version than the one being written is written as well" do
    write = writer()
    queue = queue([row(:a)]) |> RowQueue.flush(write) |> RowQueue.put(row(:a, 2))
    assert [%{version: 1}, %{version: 2}] = RowQueue.rows(queue)
    assert {:written, %{version: 1}, queue} = result(queue)
    assert RowQueue.rows(queue) == [row(:a, 2)]
  end

  for {what, answer} <- [{"an error that may pass", Macro.escape(@down)}, {"an exit", :exit}] do
    @tag :capture_log
    test "after #{what} it waits until it is resumed" do
      write = writer([unquote(answer)])
      queue = queue([row(:a)]) |> RowQueue.flush(write)
      assert {:retry, _error, queue} = result(queue)
      assert RowQueue.flush(queue, write).writing == nil

      assert {:written, %{id: :a}, _} =
               queue |> RowQueue.resume() |> RowQueue.flush(write) |> result()
    end
  end

  for {what, answer} <- [{"refused", Macro.escape(@refused)}, {"one that raises", :raise}] do
    test "a row that is #{what} stays until it is dropped" do
      queue = queue([row(:a), row(:b)]) |> RowQueue.flush(writer([unquote(answer)]))
      assert {:refused, %{id: :a} = row, %RuntimeError{}, queue} = result(queue)
      assert [%{id: :a}, %{id: :b}] = RowQueue.rows(queue)
      assert [%{id: :b}] = queue |> RowQueue.drop(row) |> RowQueue.rows()
    end
  end

  test "a refused row does not take a newer version with it" do
    queue = queue([row(:a)]) |> RowQueue.flush(writer([@refused])) |> RowQueue.put(row(:a, 2))
    assert {:refused, %{version: 1} = row, _error, queue} = result(queue)
    assert queue |> RowQueue.drop(row) |> RowQueue.rows() == [row(:a, 2)]
  end

  test "other messages are ignored" do
    queue = queue([row(:a)]) |> RowQueue.flush(writer())
    assert RowQueue.result(queue, {make_ref(), {:ok, :other}}) == :ignore
    assert RowQueue.result(%RowQueue{}, {make_ref(), {:ok, :other}}) == :ignore
  end

  @tag :capture_log
  test "a drain tries again what fails for now, and goes on after a refused row" do
    queue = queue([row(:a), row(:b), row(:c)]) |> RowQueue.flush(writer([@down, :exit]))
    write = writer([:exit, {:ok, :a}, @refused])
    {done, queue} = RowQueue.drain(queue, write, deadline(5_000))
    assert [%{id: :a}, %{id: :c}] = done.written
    assert [{%{id: :b}, %RuntimeError{}}] = done.refused
    assert done.error == nil
    assert RowQueue.rows(queue) == []
  end

  test "a drain gives up at its deadline and keeps what is left" do
    {done, queue} = RowQueue.drain(queue([row(:a), row(:b)]), fn _row -> @down end, deadline(250))
    assert %{written: [], refused: [], error: %DBConnection.ConnectionError{}} = done
    assert [%{id: :a}, %{id: :b}] = RowQueue.rows(queue)

    # a later one goes on with it
    assert {%{written: [_, _]}, queue} = RowQueue.drain(queue, writer(), deadline(1_000))
    assert RowQueue.rows(queue) == []
  end

  test "a drain does not wait longer for a write than until its deadline" do
    {done, queue} =
      RowQueue.drain(queue([row(:a)]), fn _ -> Process.sleep(:infinity) end, deadline(50))

    assert done.error == :timeout
    assert [%{id: :a}] = RowQueue.rows(queue)
  end
end
