defmodule SecantService.Certificates do
  @moduledoc "Certificate files for tests, made with `openssl`."

  @doc "Writes a certificate and its key to `dir` and returns their paths."
  def self_signed(dir, name) do
    paths = {cert, key} = {Path.join(dir, "#{name}.pem"), Path.join(dir, "#{name}.key")}

    openssl(
      ~w(req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 10) ++
        ["-subj", "/CN=#{name}", "-keyout", key, "-out", cert]
    )

    paths
  end

  def openssl(args) do
    case System.cmd("openssl", args, stderr_to_stdout: true) do
      {output, 0} -> output
      {output, status} -> raise "openssl #{Enum.join(args, " ")} ended with #{status}: #{output}"
    end
  end
end
