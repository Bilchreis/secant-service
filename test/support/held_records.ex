defmodule SecantService.HeldRecords do
  @moduledoc "Test double for `DistributedSystems`: `load/0` sends `{:loading, pid}` and waits for `:go`."
  def load do
    send(Application.fetch_env!(:secant_service, __MODULE__), {:loading, self()})
    receive do: (:go -> SecantService.DistributedSystems.load())
  end
end
