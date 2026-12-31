defmodule SecantService.RuntimeConfigTest do
  @moduledoc "The production configuration of the web server, for the settings of an installation."
  # the settings are environment variables of the whole VM
  use ExUnit.Case, async: false

  import SecantService.Certificates

  @required %{
    "DATABASE_URL" => "ecto://user:pass@localhost/db",
    "SECRET_KEY_BASE" => String.duplicate("s", 64),
    "TOKEN_SIGNING_SECRET" => "secret",
    "PORT" => "4001"
  }
  @names ~w(HTTPS SSL_CERT_PATH SSL_KEY_PATH PHX_HOST PHX_SERVER LOG_LEVEL SECANT_SYSTEMS_DIR) ++
           Map.keys(@required)

  setup do
    before = Map.new(@names, &{&1, System.get_env(&1)})
    on_exit(fn -> put_env(before) end)
  end

  defp put_env(settings) do
    for {name, value} <- settings do
      if value, do: System.put_env(name, value), else: System.delete_env(name)
    end
  end

  # config/prod.exs with config/runtime.exs on top, as a release does it
  defp config(settings) do
    @names |> Map.new(&{&1, nil}) |> Map.merge(@required) |> Map.merge(settings) |> put_env()

    "config/prod.exs"
    |> Config.Reader.read!(env: :prod)
    |> Config.Reader.merge(Config.Reader.read!("config/runtime.exs", env: :prod))
    |> Keyword.fetch!(:secant_service)
  end

  defp endpoint(settings), do: config(settings)[SecantServiceWeb.Endpoint]

  test "serves only HTTPS by default, also for commands that have no certificate" do
    for settings <- [
          %{},
          %{"HTTPS" => "on"},
          %{"HTTPS" => "", "SSL_CERT_PATH" => "", "SSL_KEY_PATH" => ""}
        ] do
      endpoint = endpoint(settings)

      assert endpoint[:http] == false
      assert endpoint[:https][:port] == 4001
      assert endpoint[:https][:ip] == {0, 0, 0, 0, 0, 0, 0, 0}
      assert endpoint[:url][:port] == 4001
      refute Keyword.has_key?(endpoint[:https], :certfile)
      refute Keyword.has_key?(endpoint[:https], :keyfile)
      refute config(settings)[:https] == :off
    end
  end

  test "uses the certificate of the operator" do
    https =
      endpoint(%{"SSL_CERT_PATH" => "/tls/cert.pem", "SSL_KEY_PATH" => "/tls/key.pem"})[:https]

    assert https[:certfile] == "/tls/cert.pem"
    assert https[:keyfile] == "/tls/key.pem"
  end

  test "refuses only one of the two paths" do
    for name <- ~w(SSL_CERT_PATH SSL_KEY_PATH) do
      assert_raise RuntimeError, ~r/SSL_CERT_PATH and SSL_KEY_PATH must be set both/, fn ->
        config(%{name => "/tls/file.pem"})
      end
    end
  end

  test "refuses a path that is not absolute" do
    for name <- ~w(SSL_CERT_PATH SSL_KEY_PATH) do
      assert_raise RuntimeError, ~r/#{name} must be an absolute path, got: "tls\/file.pem"/, fn ->
        config(%{name => "tls/file.pem"})
      end
    end
  end

  test "serves only plain HTTP with HTTPS=off, whatever the paths are" do
    settings = %{"HTTPS" => "off", "SSL_CERT_PATH" => "tls/cert.pem"}
    endpoint = endpoint(settings)

    assert endpoint[:http][:port] == 4001
    assert endpoint[:url][:scheme] == "http"
    refute endpoint[:https]
    assert config(settings)[:https] == :off
  end

  test "refuses a port that does not exist" do
    for port <- ["", "0", "65536", "-1", "4001x"] do
      assert_raise RuntimeError,
                   "PORT must be a number from 1 to 65535, got: #{inspect(port)}",
                   fn ->
                     config(%{"PORT" => port})
                   end
    end
  end

  test "refuses any other value of HTTPS" do
    for value <- ~w(false ON 0) do
      assert_raise RuntimeError, "HTTPS must be on or off, got: #{inspect(value)}", fn ->
        config(%{"HTTPS" => value})
      end
    end
  end

  describe "a server with these settings" do
    # the listener of the endpoint on a free port of the loopback interface
    defp start_server(options, scheme, shutdown_timeout) do
      thousand_island =
        Keyword.put(options[:thousand_island_options], :shutdown_timeout, shutdown_timeout)

      server =
        {Bandit,
         Keyword.merge(options,
           scheme: scheme,
           plug: fn conn, _ -> Plug.Conn.send_resp(conn, 200, "content") end,
           ip: {127, 0, 0, 1},
           port: 0,
           startup_log: false,
           thousand_island_options: thousand_island
         )}
        |> Supervisor.child_spec(id: :server)
        |> start_supervised!()

      {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
      port
    end

    # as a browser opens connections in advance: encrypted, but without a request
    defp connect(:https, port) do
      {:ok, socket} = :ssl.connect({127, 0, 0, 1}, port, verify: :verify_none, active: false)
      socket
    end

    defp connect(:http, port) do
      {:ok, socket} = :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false])
      socket
    end

    @tag :tmp_dir
    test "answers over HTTPS and gives a plain HTTP request no content", %{tmp_dir: dir} do
      {cert, key} = self_signed(dir, "localhost")
      https = endpoint(%{"SSL_CERT_PATH" => cert, "SSL_KEY_PATH" => key})[:https]
      port = start_server(https, :https, 1_000)

      assert Req.get!("https://localhost:#{port}/",
               connect_options: [transport_opts: [verify: :verify_none]]
             ).body == "content"

      socket = connect(:http, port)
      :ok = :gen_tcp.send(socket, "GET / HTTP/1.1\r\nhost: localhost\r\n\r\n")

      answer = receive_all(socket)
      refute answer =~ "HTTP/"
      refute answer =~ "content"
    end

    @tag :tmp_dir
    test "waits once for all connections that have sent nothing", %{tmp_dir: dir} do
      {cert, key} = self_signed(dir, "localhost")
      https = endpoint(%{"SSL_CERT_PATH" => cert, "SSL_KEY_PATH" => key})[:https]
      http = endpoint(%{"HTTPS" => "off"})[:http]

      for {options, scheme} <- [{https, :https}, {http, :http}] do
        port = start_server(options, scheme, 1_000)

        sockets = for _ <- 1..5, do: connect(scheme, port)
        # accepted in order: when this one is answered, the others are connected
        assert Req.get!("#{scheme}://localhost:#{port}/",
                 connect_options: [transport_opts: [verify: :verify_none]]
               ).body == "content"

        for socket <- sockets, do: assert(waiting?(scheme, socket))
        {time, :ok} = :timer.tc(fn -> stop_supervised(:server) end, :millisecond)
        # one after the other they would take 5 s
        assert time < 3_000
      end
    end

    # still open, and nothing has been received
    defp waiting?(:https, socket), do: :ssl.recv(socket, 0, 0) == {:error, :timeout}
    defp waiting?(:http, socket), do: :gen_tcp.recv(socket, 0, 0) == {:error, :timeout}

    defp receive_all(socket, received \\ "") do
      case :gen_tcp.recv(socket, 0, 5_000) do
        {:ok, data} -> receive_all(socket, received <> data)
        {:error, reason} when reason in [:closed, :econnreset] -> received
      end
    end
  end
end
