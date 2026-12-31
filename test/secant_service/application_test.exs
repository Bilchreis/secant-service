defmodule SecantService.ApplicationTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  test "a service whose port is taken does not start, one whose port is free does" do
    for {family, ip} <- [{:inet, {127, 0, 0, 1}}, {:inet6, {0, 0, 0, 0, 0, 0, 0, 1}}] do
      {:ok, socket} = :gen_tcp.listen(0, [family, ip: ip])
      {:ok, port} = :inet.port(socket)

      log =
        capture_log(fn ->
          assert SecantService.Application.port_free(ip: ip, port: port) ==
                   {:error, {:port_in_use, port}}
        end)

      assert log =~ "Port #{port} is in use"

      :ok = :gen_tcp.close(socket)
      assert SecantService.Application.port_free(ip: ip, port: port) == :ok
    end
  end
end
