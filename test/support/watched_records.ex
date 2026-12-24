defmodule SecantService.WatchedRecords do
  @moduledoc """
  `SecantService.DistributedSystems` for tests: tells the test about every
  call, as `{:records, function, args}`, and fails those the test names.
  """
  alias SecantService.DistributedSystems

  def watch(pid, failing \\ []),
    do: Application.put_env(:secant_service, __MODULE__, {pid, failing})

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
