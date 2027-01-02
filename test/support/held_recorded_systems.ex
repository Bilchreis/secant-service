defmodule SecantService.HeldRecordedSystems do
  @moduledoc """
  Test double for `SecantService.RecordedSystems`: `read/0` blocks on `:go`/`:fail`
  after sending `{:reading, pid}` (and `descriptions/1` with `{:describing, pid}`
  when `:held_descriptions` is set).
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
