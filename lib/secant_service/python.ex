defmodule SecantService.Python do
  @moduledoc "Runs Python code through Pythonx."

  @doc "`Pythonx.eval/3` without Python's stdout and stderr."
  def eval_quietly(code, globals) do
    null = File.open!("/dev/null", [:write])

    try do
      Pythonx.eval(code, globals, stdout_device: null, stderr_device: null)
    after
      File.close(null)
    end
  end
end
