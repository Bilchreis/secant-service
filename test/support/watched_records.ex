defmodule SecantService.WatchedRecords do
  @moduledoc "Test double for `DistributedSystems`: notifies `{:records, fun, args}` and fails named calls."
  alias SecantService.DistributedSystems

  def watch(pid, failing \\ []),
    do: SecantService.Generators.put_env(__MODULE__, {pid, failing})

  def load, do: call(:load, [])
  def remember(root, known), do: call(:remember, [root, known])
  def forget_node(root, name), do: call(:forget_node, [root, name])
  def forget(root), do: call(:forget, [root])

  defp call(function, args) do
    {pid, failing} = Application.fetch_env!(:secant_service, __MODULE__)
    send(pid, {:records, function, args})

    if function in failing,
      do: {:error, :database_is_off},
      else: apply(DistributedSystems, function, args)
  end
end
