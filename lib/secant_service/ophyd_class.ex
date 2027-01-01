defmodule SecantService.OphydClass do
  @moduledoc """
  The ophyd-async device class of a node, as Python source, generated from its
  describe message by the `secop-ophyd` Python package.

  Generated when somebody asks for it: it takes a while, and waits for other
  work in the shared Python interpreter (a NeXus export, a SECoP check).
  Sessions stored by earlier versions have it in `ophyd_class`.
  """

  alias SecantService.SecNodes.SecNode
  alias SecantService.Util

  require Logger

  @python """
  import json
  from secop_ophyd.GenNodeCode import GenNodeCode

  descr_str = descr.decode('utf-8') if isinstance(descr, bytes) else descr
  descr_dict = json.loads(descr_str)

  GenCode = GenNodeCode()

  GenCode.from_json_describe(json_data=descr_dict)

  GenCode.generate_code()
  """

  @spec node_class(SecNode.t()) :: {:ok, String.t()} | {:error, :no_description | :failed}
  def node_class(%SecNode{ophyd_class: class}) when is_binary(class), do: {:ok, class}

  def node_class(%SecNode{} = node) do
    case Util.describe_json(node) do
      nil -> {:error, :no_description}
      describe -> generate(describe)
    end
  end

  defp generate(describe) do
    {result, _globals} = SecantService.Python.eval_quietly(@python, %{"descr" => describe})
    {:ok, Pythonx.decode(result)}
  rescue
    e in Pythonx.Error ->
      Logger.error("Could not generate the ophyd class: #{Exception.message(e)}")
      {:error, :failed}
  end
end
