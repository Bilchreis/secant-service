defmodule SecantService.Certificates do
  @moduledoc "Certificate files for tests, made with `openssl`."

  @doc """
  Writes a certificate and its key to `dir` and returns their paths. `key` are
  the arguments of `openssl req -newkey`, `extra` more of its arguments.
  """
  def self_signed(dir, name, key \\ ec(), extra \\ ["-days", "10"]) do
    paths = {cert, key_path} = {Path.join(dir, "#{name}.pem"), Path.join(dir, "#{name}.key")}

    openssl(
      ["req", "-x509", "-newkey"] ++
        key ++
        ["-nodes", "-subj", "/CN=#{name}", "-keyout", key_path, "-out", cert] ++ extra
    )

    paths
  end

  def ec, do: ["ec", "-pkeyopt", "ec_paramgen_curve:P-256"]
  def rsa, do: ["rsa:2048"]
  def ed25519, do: ["ed25519"]

  def openssl(args) do
    case System.cmd("openssl", args, stderr_to_stdout: true) do
      {output, 0} -> output
      {output, status} -> raise "openssl #{Enum.join(args, " ")} ended with #{status}: #{output}"
    end
  end
end
