defmodule SecantService.HeldRecordedSystems do
  @moduledoc """
  `SecantService.RecordedSystems` for tests: a `read/0` that tells the test, as
  `{:reading, pid}`, and ends once that is sent `:go`, or fails on `:fail`.
  With `:held_descriptions` set, `descriptions/1` does the same with
  `{:describing, pid}`.
  """
  alias SecantService.RecordedSystems

  def read, do: held(:reading, &RecordedSystems.read/0)

  def descriptions(uuids) do
    if Application.get_env(:secant_service, :held_descriptions),
      do: held(:describing, fn -> RecordedSystems.descriptions(uuids) end),
      else: RecordedSystems.descriptions(uuids)
  end

  defp held(what, fun) do
    send(Application.fetch_env!(:secant_service, __MODULE__), {what, self()})

    receive do
      :go -> fun.()
      :fail -> {:error, :unavailable}
    end
  end
end
