defmodule SecantService.HeldRecordedSystems do
  @moduledoc """
  `SecantService.RecordedSystems` for tests: a `read/0` that tells the test, as
  `{:reading, pid}`, and ends once that is sent `:go`, or fails on `:fail`.
  """
  alias SecantService.RecordedSystems

  def read do
    send(Application.fetch_env!(:secant_service, __MODULE__), {:reading, self()})

    receive do
      :go -> RecordedSystems.read()
      :fail -> {:error, :unavailable}
    end
  end

  defdelegate descriptions(uuids), to: RecordedSystems
end
