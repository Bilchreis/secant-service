defmodule SecantService.ServerScriptTest do
  @moduledoc """
  Runs `bin/server` as in a release, with a `secant_service` that only prints
  the settings it gets, and a `hostname` with the answers of the test.
  """
  use ExUnit.Case, async: true

  import SecantService.Certificates, only: [openssl: 1]

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    app = Path.join(dir, "app")
    File.mkdir_p!(Path.join(dir, "path"))
    File.mkdir_p!(Path.join(app, "bin"))

    for script <- ["server", "self_signed_certificate"],
        do: File.cp!("rel/overlays/bin/#{script}", Path.join([app, "bin", script]))

    script(Path.join([app, "bin", "secant_service"]), """
    echo "$1 server=$PHX_SERVER https=${HTTPS-unset} \
    cert=${SSL_CERT_PATH-unset} key=${SSL_KEY_PATH-unset}"
    """)

    hostname(dir, "beamline", "192.168.1.20 10.0.0.7 fd00::1 ")
    %{app: app, tls: Path.join(app, "tls"), made: Path.join(app, "tls/self-signed")}
  end

  defp script(path, content) do
    File.write!(path, "#!/bin/sh\n" <> content)
    File.chmod!(path, 0o755)
  end

  defp hostname(dir, name, addresses) do
    script(Path.join(dir, "path/hostname"), """
    if [ "${1:-}" = -I ]; then echo "#{addresses}"; else echo "#{name}"; fi
    """)
  end

  defp server(%{tmp_dir: dir, app: app}, env \\ []) do
    unset = for name <- ~w(HTTPS SSL_CERT_PATH SSL_KEY_PATH), do: {name, nil}
    path = {"PATH", Path.join(dir, "path") <> ":" <> System.get_env("PATH")}

    System.cmd(Path.join(app, "bin/server"), [],
      env: unset ++ [path | env],
      stderr_to_stdout: true
    )
  end

  defp text(made), do: openssl(["x509", "-noout", "-text", "-in", Path.join(made, "cert.pem")])

  test "makes a certificate and starts the service with it", %{made: made} = context do
    assert {output, 0} = server(context)

    assert output =~
             "start server=true https=unset cert=#{made}/cert.pem key=#{made}/key.pem"

    text = text(made)

    assert text =~
             "DNS:beamline, DNS:beamline.local, DNS:localhost, IP Address:127.0.0.1, " <>
               "IP Address:192.168.1.20, IP Address:10.0.0.7\n"

    assert text =~ "CA:FALSE"
    refute text =~ "CA:TRUE"
    assert text =~ "TLS Web Server Authentication"
    assert text =~ "prime256v1"

    # valid in nine years
    openssl(~w(x509 -noout -checkend #{9 * 365 * 86_400} -in #{made}/cert.pem))

    # only for the user the service runs as
    for {file, mode} <- [{made, 0o700}, {"#{made}/key.pem", 0o600}],
        do: assert(Bitwise.band(File.stat!(file).mode, 0o777) == mode)

    assert SecantService.StartCheck.run(
             https: [
               ip: {127, 0, 0, 1},
               certfile: "#{made}/cert.pem",
               keyfile: "#{made}/key.pem"
             ]
           ) == :ok
  end

  test "uses the short name with .local, and names of any length", context do
    domain = String.duplicate("a-long-domain.", 6) <> "example"
    hostname(context.tmp_dir, "beamline.#{domain}", "")

    assert {_, 0} = server(context)

    assert text(context.made) =~
             "DNS:beamline.#{domain}, DNS:beamline.local, DNS:localhost, IP Address:127.0.0.1\n"
  end

  test "leaves out a host name that openssl can't take", context do
    for name <- ["", "a,b", "a$b", "a#b"] do
      hostname(context.tmp_dir, String.replace(name, "$", "\\$"), "192.168.1.20")
      assert {_, 0} = server(context)

      assert text(context.made) =~
               " DNS:localhost, IP Address:127.0.0.1, IP Address:192.168.1.20\n"

      File.rm_rf!(context.made)
    end
  end

  test "keeps the certificate, also when the names have changed", %{made: made} = context do
    # what a start that was killed has left
    leftover = Path.join(context.tls, ".new.killed")
    File.mkdir_p!(leftover)
    File.write!(Path.join(leftover, "key.pem"), "half a k")

    assert {_, 0} = server(context)
    files = for file <- ~w(cert.pem key.pem), do: File.read!(Path.join(made, file))

    hostname(context.tmp_dir, "renamed", "192.168.1.99")
    assert {output, 0} = server(context)

    refute output =~ "Made a"
    assert files == for(file <- ~w(cert.pem key.pem), do: File.read!(Path.join(made, file)))
  end

  test "names the directory it can't write", %{tls: tls} = context do
    File.mkdir_p!(tls)
    File.chmod!(tls, 0o500)

    assert {output, 1} = server(context)
    assert output =~ "it has to store its certificate in #{tls}"
    refute output =~ "server=true"
  end

  test "leaves nothing behind when openssl fails", %{tmp_dir: dir, tls: tls} = context do
    script(Path.join(dir, "path/openssl"), "echo no entropy; exit 1\n")

    assert {output, 1} = server(context)
    assert output =~ "no entropy"
    refute output =~ "server=true"
    assert File.ls!(tls) == []
  end

  test "makes none when it is not needed or the settings are wrong", %{tls: tls} = context do
    for env <- [
          [{"HTTPS", "off"}],
          [{"HTTPS", "false"}],
          [{"SSL_CERT_PATH", "/own/cert.pem"}],
          [{"SSL_KEY_PATH", "/own/key.pem"}],
          [{"SSL_CERT_PATH", "/own/cert.pem"}, {"SSL_KEY_PATH", "/own/key.pem"}]
        ] do
      assert {output, 0} = server(context, env)
      refute File.exists?(tls)

      settings = Map.new(env)

      assert output =~
               "https=#{settings["HTTPS"] || "unset"} cert=#{settings["SSL_CERT_PATH"] || "unset"} " <>
                 "key=#{settings["SSL_KEY_PATH"] || "unset"}"
    end
  end

  test "an empty setting counts as not set", %{made: made} = context do
    env = for name <- ~w(HTTPS SSL_CERT_PATH SSL_KEY_PATH), do: {name, ""}

    assert {output, 0} = server(context, env)
    assert output =~ "cert=#{made}/cert.pem"
  end
end
