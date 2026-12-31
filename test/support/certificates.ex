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

  @doc "Like `self_signed/4`, but valid between the two dates. Only new versions of `openssl` can do that."
  def self_signed_between(dir, name, from, to) do
    paths = {cert, key_path} = {Path.join(dir, "#{name}.pem"), Path.join(dir, "#{name}.key")}

    %{cert: der, key: key} =
      :public_key.pkix_test_root_cert(String.to_charlist(name),
        validity: {Date.to_erl(from), Date.to_erl(to)},
        # P-256
        key: {:namedCurve, {1, 2, 840, 10_045, 3, 1, 7}}
      )

    entry = :public_key.pem_entry_encode(:ECPrivateKey, key)
    File.write!(cert, :public_key.pem_encode([{:Certificate, der, :not_encrypted}]))
    File.write!(key_path, :public_key.pem_encode([entry]))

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
