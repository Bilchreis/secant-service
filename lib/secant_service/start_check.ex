defmodule SecantService.StartCheck do
  @moduledoc """
  Checks whether the web server will be able to start, before anything else does.

  The web server starts last. If it failed only then, the service would already
  have connected to the nodes and recorded, and every restart would cut the
  recordings again. So a port that can't be opened, or a certificate that can't
  be used, ends the start here.
  """
  require Logger
  require Record

  @public_key_hrl "public_key/include/public_key.hrl"

  Record.defrecordp(
    :otp_certificate,
    :OTPCertificate,
    Record.extract(:OTPCertificate, from_lib: @public_key_hrl)
  )

  Record.defrecordp(
    :tbs,
    :OTPTBSCertificate,
    Record.extract(:OTPTBSCertificate, from_lib: @public_key_hrl)
  )

  Record.defrecordp(
    :key_info,
    :OTPSubjectPublicKeyInfo,
    Record.extract(:OTPSubjectPublicKeyInfo, from_lib: @public_key_hrl)
  )

  Record.defrecordp(
    :algorithm,
    :PublicKeyAlgorithm,
    Record.extract(:PublicKeyAlgorithm, from_lib: @public_key_hrl)
  )

  @key_types [
    :RSAPrivateKey,
    :DSAPrivateKey,
    :ECPrivateKey,
    :PrivateKeyInfo,
    :EncryptedPrivateKeyInfo
  ]

  @doc """
  Checks the ports and the certificate in the settings of the endpoint. Logs why
  the web server can't start with them, and warns when `HTTPS=off` was set.
  """
  @spec run(keyword(), :off | nil) :: :ok | {:error, {:web_server, String.t()}}
  def run(endpoint, https \\ nil) do
    if https == :off do
      Logger.warning(
        "HTTPS is off: pages and data are sent unencrypted. " <>
          "Remove HTTPS=off from the settings to turn it on."
      )
    end

    with :ok <- check(endpoint, :http), :ok <- check(endpoint, :https) do
      :ok
    else
      {:error, message} ->
        Logger.error("The service can't start. " <> message)
        {:error, {:web_server, message}}
    end
  end

  defp check(endpoint, scheme) do
    case {endpoint[scheme], scheme} do
      {off, _} when off in [nil, false] -> :ok
      {options, :http} -> port(options)
      {options, :https} -> with :ok <- port(options), do: certificate(options)
    end
  end

  defp port(options) do
    port = options[:port] || 0
    ip = Keyword.get(options, :ip, {0, 0, 0, 0})
    family = if tuple_size(ip) == 8, do: :inet6, else: :inet

    # as the web server does: the port of one that has just ended is free
    case :gen_tcp.listen(port, [family, ip: ip, reuseaddr: true]) do
      {:ok, socket} ->
        :gen_tcp.close(socket)

      {:error, :eaddrinuse} ->
        {:error, "Port #{port} is in use. Is the service running already?"}

      {:error, reason} ->
        {:error, "Port #{port} can't be opened: #{:inet.format_error(reason)}."}
    end
  end

  defp certificate(options) do
    with {:ok, cert_path} <- path(options[:certfile], "SSL_CERT_PATH"),
         {:ok, key_path} <- path(options[:keyfile], "SSL_KEY_PATH"),
         {:ok, cert_entries} <- pem_entries(cert_path, "certificate"),
         {:ok, key_entries} <- pem_entries(key_path, "key"),
         {:ok, [tbs | _]} <- certificates(cert_entries, cert_path),
         {:ok, key} <- private_key(key_entries, key_path),
         :ok <- pair(tbs, key, cert_path, key_path) do
      warn_if_expired(tbs, cert_path)
    end
  end

  defp path(nil, setting) do
    {:error,
     "#{setting} is not set. HTTPS needs both SSL_CERT_PATH and SSL_KEY_PATH. " <>
       "With neither, bin/server makes a self-signed certificate."}
  end

  defp path(path, _setting), do: {:ok, path}

  # the paths are settings of the operator
  # sobelow_skip ["Traversal.FileModule"]
  defp pem_entries(path, what) do
    with {:ok, content} <- File.read(path),
         entries when is_list(entries) <- decode(fn -> :public_key.pem_decode(content) end) do
      {:ok, warn_if_skipped(entries, content, path)}
    else
      nil ->
        {:error, "The #{what} file #{path} is damaged or incomplete."}

      {:error, reason} ->
        {:error, "The #{what} file #{path} can't be read: #{:file.format_error(reason)}."}
    end
  end

  # Two files joined where the first has no line break at its end: Erlang skips
  # the second one without an error. The service works, but browsers may miss an
  # intermediate certificate.
  defp warn_if_skipped(entries, content, path) do
    in_file = length(String.split(content, ~r/-----BEGIN [A-Z ]*CERTIFICATE-----/)) - 1
    read = Enum.count(entries, &match?({:Certificate, _der, _cipher}, &1))

    if in_file > read do
      Logger.warning(
        "Only #{read} of the #{in_file} certificates in #{path} can be read. " <>
          "Each has to begin on a new line, with -----BEGIN CERTIFICATE-----."
      )
    end

    entries
  end

  # All of them, as the web server sends all: browsers refuse the connection if
  # one is damaged, also one that is not the service's own.
  defp certificates(entries, path) do
    certificates =
      for {:Certificate, der, :not_encrypted} <- entries,
          do: decode(fn -> :public_key.pkix_decode_cert(der, :otp) end)

    damaged = Enum.find_index(certificates, &is_nil/1)

    cond do
      certificates == [] ->
        {:error, "The file #{path} has no certificate in PEM format."}

      damaged ->
        {:error, "Certificate number #{damaged + 1} in #{path} is damaged."}

      true ->
        {:ok, for(otp_certificate(tbsCertificate: tbs) <- certificates, do: tbs)}
    end
  end

  defp private_key(entries, path) do
    case Enum.filter(entries, &(elem(&1, 0) in @key_types)) do
      [{_type, _der, :not_encrypted} = entry] ->
        decode_key(entry, path)

      [_encrypted] ->
        {:error, "The key in #{path} is protected by a password. The service needs one without."}

      [] ->
        {:error, "The file #{path} has no private key in PEM format."}

      _ ->
        {:error, "The file #{path} has more than one private key."}
    end
  end

  defp decode_key(entry, path) do
    case decode(fn -> :public_key.pem_entry_decode(entry) end) do
      nil -> {:error, "The key in #{path} can't be read. Its content is damaged."}
      key -> {:ok, key}
    end
  end

  # what the web server sends first is the first certificate of the file
  defp pair(tbs, key, cert_path, key_path) do
    message = "secant-service"
    digest = digest(key)
    public_key = public_key(tbs(tbs, :subjectPublicKeyInfo))

    belongs? =
      decode(fn ->
        signature = :public_key.sign(message, digest, key)
        :public_key.verify(message, digest, signature, public_key)
      end)

    if belongs? do
      :ok
    else
      {:error,
       "The key in #{key_path} does not belong to the first certificate in #{cert_path}. " <>
         "Intermediate certificates have to come after the one of the service."}
    end
  end

  defp digest({:ECPrivateKey, _version, _key, {:namedCurve, curve}, _public, _attributes})
       when curve in [{1, 3, 101, 112}, {1, 3, 101, 113}],
       do: :none

  # an RSA key that is only for PSS
  defp digest({key, _params}) when is_tuple(key), do: :sha256

  defp digest(key) when elem(key, 0) in [:RSAPrivateKey, :DSAPrivateKey, :ECPrivateKey],
    do: :sha256

  defp digest(_key), do: :none

  defp public_key(key_info(algorithm: algorithm, subjectPublicKey: key)) do
    case {key, algorithm} do
      # Ed25519 and Ed448 have no parameters, the curve is the algorithm
      {{:ECPoint, _}, algorithm(algorithm: curve, parameters: :asn1_NOVALUE)} ->
        {key, {:namedCurve, curve}}

      {{:ECPoint, _}, algorithm(parameters: parameters)} ->
        {key, parameters}

      {_, algorithm(parameters: {:params, parameters})} ->
        {key, parameters}

      _ ->
        key
    end
  end

  # An expired one is still used: it comes on its own after months, and the
  # recordings must not end with it.
  defp warn_if_expired(tbs, path) do
    {:Validity, _not_before, not_after} = tbs(tbs, :validity)
    expiry = decode(fn -> date_time(not_after) end)

    if expiry && DateTime.before?(expiry, DateTime.utc_now()) do
      Logger.warning(
        "The certificate in #{path} expired on #{DateTime.to_date(expiry)}. " <>
          "Browsers warn about it and scripts refuse it."
      )
    end

    :ok
  end

  # RFC 5280: two digits from 50 on are 19xx; always UTC, with seconds
  defp date_time({:utcTime, [y1, y2 | _] = time}) do
    century = if [y1, y2] >= ~c"50", do: ~c"19", else: ~c"20"
    date_time({:generalTime, century ++ time})
  end

  defp date_time({:generalTime, time}) do
    <<year::binary-4, month::binary-2, day::binary-2, hour::binary-2, minute::binary-2,
      second::binary-2, "Z">> = List.to_string(time)

    {:ok, date_time, 0} =
      DateTime.from_iso8601("#{year}-#{month}-#{day}T#{hour}:#{minute}:#{second}Z")

    date_time
  end

  # the functions of :public_key raise on content they can't decode
  defp decode(fun) do
    fun.()
  rescue
    _ -> nil
  end
end
