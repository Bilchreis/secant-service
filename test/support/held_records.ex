defmodule SecantService.HeldRecords do
  @moduledoc """
  `SecantService.DistributedSystems` for tests: a `load/0` that tells the test,
  as `{:loading, pid}`, and ends once that is sent `:go`.
  """
  def load do
    send(Application.fetch_env!(:secant_service, __MODULE__), {:loading, self()})
    receive do: (:go -> SecantService.DistributedSystems.load())
  end
end
