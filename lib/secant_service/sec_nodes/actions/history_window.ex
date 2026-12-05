defmodule SecantService.SecNodes.Actions.HistoryWindow do
  @moduledoc """
  Runs the `:history_window` and `:history_resolution` actions of
  `SecantService.SecNodes.Parameter`. The queries are in
  `SecantService.PlotDB.History`.
  """

  use Ash.Resource.Actions.Implementation

  alias Ash.Error.Changes.InvalidArgument
  alias Ash.Error.Invalid
  alias SecantService.PlotDB.History
  alias SecantService.SecNodes.Parameter

  @impl true
  def run(input, _opts, context) do
    %{parameter_id: id} = args = input.arguments
    opts = args |> Map.take([:max_raw, :max_buckets]) |> Enum.reject(&is_nil(elem(&1, 1)))

    with {:ok, parameter} <- Ash.get(Parameter, id, scope: context),
         :ok <- thinnable(parameter) do
      from_ms = Map.get(args, :from_ms)
      to_ms = Map.get(args, :to_ms)

      case input.action.name do
        :history_window ->
          opts = if Map.get(args, :envelope) == true, do: [{:envelope, true} | opts], else: opts
          {:ok, History.window(parameter, from_ms, to_ms, opts)}

        :history_resolution ->
          {:ok, History.resolution(parameter, from_ms, to_ms, opts)}
      end
    end
  end

  defp thinnable(parameter) do
    if History.thinnable?(parameter) do
      :ok
    else
      {:error,
       Invalid.exception(
         errors: [
           InvalidArgument.exception(
             field: :parameter_id,
             message:
               "has no values a plot draws (numbers, enums, numeric arrays or structs of them)"
           )
         ]
       )}
    end
  end
end
