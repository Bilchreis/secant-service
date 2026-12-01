defmodule SecantService.Python do
  @moduledoc "Runs Python code through Pythonx."

  @doc """
  `Pythonx.eval/3` with Python's stdout and stderr sent to /dev/null. The
  handle is closed afterwards, so repeated calls do not leak io processes.
  """
  def eval_quietly(code, globals) do
    null = File.open!("/dev/null", [:write])

    try do
      Pythonx.eval(code, globals, stdout_device: null, stderr_device: null)
    after
      File.close(null)
    end
  end
end
