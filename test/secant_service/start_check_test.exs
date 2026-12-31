defmodule SecantService.StartCheckTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog
  import SecantService.Certificates

  alias SecantService.StartCheck

  @moduletag :tmp_dir
  @loopback {127, 0, 0, 1}

  # the result of the check and what it logged
  defp run(endpoint, https \\ nil) do
    with_log(fn -> StartCheck.run(endpoint, https) end)
  end

  defp https(cert, key), do: [http: false, https: [ip: @loopback, certfile: cert, keyfile: key]]

  defp refused(endpoint) do
    assert {{:error, {:web_server, message}}, log} = run(endpoint)
    assert log =~ "The service can't start. " <> message
    message
  end

  describe "the port" do
    test "that is taken ends the start, a free one does not", %{tmp_dir: dir} do
      {cert, key} = self_signed(dir, "lab")

      for {family, ip} <- [{:inet, @loopback}, {:inet6, {0, 0, 0, 0, 0, 0, 0, 1}}],
          scheme <- [:http, :https] do
        {:ok, socket} = :gen_tcp.listen(0, [family, ip: ip])
        {:ok, port} = :inet.port(socket)
        endpoint = [{scheme, [ip: ip, port: port, certfile: cert, keyfile: key]}]

        assert refused(endpoint) =~ "Port #{port} is in use"

        :ok = :gen_tcp.close(socket)
        assert {:ok, ""} = run(endpoint)
      end
    end

    test "that can't be opened ends the start with the reason" do
      # an address of the documentation range, which no host has
      message = refused(https: [ip: {192, 0, 2, 1}, port: 4001])

      assert message =~ "Port 4001 can't be opened: can't assign requested address"
    end
  end

  describe "the certificate" do
    test "is accepted with every common kind of key", %{tmp_dir: dir} do
      for {name, kind} <- [ec: ec(), rsa: rsa(), ed25519: ed25519()] do
        {cert, key} = self_signed(dir, name, kind)
        assert {:ok, ""} = run(https(cert, key))
      end
    end

    test "is accepted with keys in the older formats", %{tmp_dir: dir} do
      {cert, key} = self_signed(dir, "rsa", rsa())
      openssl(["rsa", "-in", key, "-traditional", "-out", key <> ".old"])
      assert File.read!(key <> ".old") =~ "BEGIN RSA PRIVATE KEY"
      assert {:ok, ""} = run(https(cert, key <> ".old"))

      # with the block of parameters that `openssl ecparam -genkey` writes first
      key = Path.join(dir, "ec.key")
      cert = Path.join(dir, "ec.pem")
      openssl(~w(ecparam -name prime256v1 -genkey -out #{key}))
      openssl(~w(req -x509 -key #{key} -subj /CN=lab -out #{cert}))
      assert File.read!(key) =~ "BEGIN EC PARAMETERS"
      assert {:ok, ""} = run(https(cert, key))
    end

    test "can be followed by the one that signed it, not the other way round", %{tmp_dir: dir} do
      {ca, ca_key} = self_signed(dir, "authority", rsa())
      signed = ["-days", "10", "-CA", ca, "-CAkey", ca_key]
      {cert, key} = self_signed(dir, "lab", ec(), signed)

      chain = Path.join(dir, "chain.pem")
      File.write!(chain, File.read!(cert) <> File.read!(ca))
      assert {:ok, ""} = run(https(chain, key))

      File.write!(chain, File.read!(ca) <> File.read!(cert))
      assert refused(https(chain, key)) =~ "does not belong to the first certificate in #{chain}"
    end

    test "that is not set is named", %{tmp_dir: dir} do
      {cert, key} = self_signed(dir, "lab")

      assert refused(https: [ip: @loopback, certfile: cert]) =~ "SSL_KEY_PATH is not set"
      assert refused(https: [ip: @loopback, keyfile: key]) =~ "SSL_CERT_PATH is not set"
      assert refused(https: [ip: @loopback]) =~ "SSL_CERT_PATH is not set"
    end

    test "that is missing or can't be read ends the start", %{tmp_dir: dir} do
      {cert, key} = self_signed(dir, "lab")

      missing = Path.join(dir, "missing.pem")

      assert refused(https(missing, key)) =~
               "The certificate file #{missing} can't be read: no such file"

      File.chmod!(key, 0o000)
      assert refused(https(cert, key)) =~ "The key file #{key} can't be read: permission denied"
    end

    test "without usable content ends the start", %{tmp_dir: dir} do
      {cert, key} = self_signed(dir, "lab")

      for content <- [
            "",
            "text",
            "-----BEGIN CERTIFICATE-----\nAAAA\n-----END CERTIFICATE-----\n",
            "-----BEGIN PRIVATE KEY-----\nAAAA\n-----END PRIVATE KEY-----\n"
          ] do
        broken = Path.join(dir, "broken.pem")
        File.write!(broken, content)

        assert refused(https(broken, key)) =~ ~r/#{broken} (has no certificate|is damaged)/

        assert refused(https(cert, broken)) =~
                 ~r/#{broken} (has no private key|can't be read|is damaged)/
      end
    end

    test "with a damaged one after it ends the start", %{tmp_dir: dir} do
      {cert, key} = self_signed(dir, "lab")
      damaged = "-----BEGIN CERTIFICATE-----\nAAAA\n-----END CERTIFICATE-----\n"
      File.write!(cert, damaged, [:append])

      assert refused(https(cert, key)) =~ "Certificate number 2 in #{cert} is damaged"
    end

    test "warns when the next one does not begin on a new line", %{tmp_dir: dir} do
      {cert, key} = self_signed(dir, "lab")
      File.write!(cert, String.trim(File.read!(cert)) <> File.read!(cert))

      assert {:ok, log} = run(https(cert, key))
      assert log =~ "Only 1 of the 2 certificates in #{cert} can be read"
    end

    test "whose key has a password ends the start", %{tmp_dir: dir} do
      {cert, key} = self_signed(dir, "lab", rsa())
      locked = Path.join(dir, "locked.key")

      for args <- [["pkcs8", "-topk8"], ["rsa", "-aes256", "-traditional"]] do
        openssl(args ++ ["-in", key, "-passout", "pass:secret", "-out", locked])
        assert refused(https(cert, locked)) =~ "#{locked} is protected by a password"
      end
    end

    test "with the key of another one ends the start", %{tmp_dir: dir} do
      kinds = [ec: ec(), rsa: rsa(), ed25519: ed25519()]

      for {name, kind} <- kinds, {other, other_kind} <- kinds do
        {cert, _} = self_signed(dir, name, kind)
        {_, key} = self_signed(dir, "other-#{other}", other_kind)
        assert refused(https(cert, key)) =~ "does not belong to the first certificate"
      end
    end

    test "that has expired is used, with a warning", %{tmp_dir: dir} do
      {cert, key} = self_signed_between(dir, "lab", ~D[2020-01-01], ~D[2021-02-03])

      assert {:ok, log} = run(https(cert, key))
      assert log =~ "The certificate in #{cert} expired on 2021-02-03"
    end
  end

  test "HTTPS=off logs a warning" do
    assert {:ok, log} = run([http: [ip: @loopback]], :off)
    assert log =~ "HTTPS is off"
  end
end
