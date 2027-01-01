defmodule SecantServiceWeb.ExportController do
  @moduledoc """
  Downloads of recorded data for analysis outside SECAnT.

  `GET /export/parameter/:id` returns every recorded value of one parameter
  as CSV (UTC ISO 8601 timestamp, value). Optional `from`/`to` query
  parameters (Unix milliseconds) restrict the time range. Non-scalar values
  are written as JSON in the value column.

  `GET /export/node/:uuid` returns everything recorded for one SEC node as a
  NeXus (HDF5) file, see `SecantService.NexusExport`. It takes the same
  `from`/`to` parameters.

  `GET /export/node/:uuid/ophyd` returns the ophyd-async device class of the
  node as Python source, see `SecantService.OphydClass`.
  """
  use SecantServiceWeb, :controller

  import Ecto.Query, only: [from: 2]

  alias SecantService.NexusExport
  alias SecantService.OphydClass
  alias SecantService.Repo
  alias SecantService.SecNodes
  alias SecantService.SecNodes.Parameter
  alias SecantService.SecNodes.Reading
  alias SecantService.SecNodes.Reading.Storage
  alias SecantService.SecNodes.SecNode

  # Calendar.ISO valid DateTime range in Unix milliseconds (0001-01-01..9999-12-31)
  @min_unix_ms -62_135_596_800_000
  @max_unix_ms 253_402_300_799_999
  @csv_chunk_rows 500

  def parameter(conn, %{"id" => id} = params) do
    with {id, ""} <- Integer.parse(id),
         %Parameter{} = parameter <- get_parameter(id),
         {:ok, range} <- time_range(params) do
      conn =
        conn
        |> put_resp_content_type("text/csv")
        |> put_resp_header("x-content-type-options", "nosniff")
        |> put_resp_header(
          "content-disposition",
          ~s(attachment; filename="#{filename(parameter)}")
        )
        |> send_chunked(200)

      stream_csv(conn, parameter, range)
    else
      {:error, :invalid_time} -> send_resp(conn, 400, "invalid time range")
      _ -> send_resp(conn, 404, "parameter not found")
    end
  end

  def node(conn, %{"uuid" => uuid} = params) do
    with {:ok, %SecNode{} = node} <- SecNodes.get_sec_node(uuid, not_found_error?: false),
         {:ok, range} <- time_range(params),
         {:ok, file} <- NexusExport.node_file(node, range) do
      conn
      |> put_resp_content_type("application/x-hdf5", nil)
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_header(
        "content-disposition",
        ~s(attachment; filename="#{node_filename(node)}")
      )
      |> send_resp(200, file)
    else
      {:error, :invalid_time} -> send_resp(conn, 400, "invalid time range")
      {:error, :failed} -> send_resp(conn, 500, "NeXus export failed")
      {:error, :no_description} -> send_resp(conn, 404, "node has no describe message")
      _ -> send_resp(conn, 404, "node not found")
    end
  end

  def ophyd(conn, %{"uuid" => uuid}) do
    with {:ok, %SecNode{} = node} <- SecNodes.get_sec_node(uuid, not_found_error?: false),
         {:ok, source} <- OphydClass.node_class(node) do
      filename = node |> node_parts() |> join_filename(".py")

      conn
      |> put_resp_content_type("text/x-python")
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_header("content-disposition", ~s(attachment; filename="#{filename}"))
      |> send_resp(200, source)
    else
      {:error, :failed} -> send_resp(conn, 500, "could not generate the ophyd class")
      {:error, :no_description} -> send_resp(conn, 404, "node has no describe message")
      _ -> send_resp(conn, 404, "node not found")
    end
  end

  defp get_parameter(id) do
    case SecNodes.get_parameter(id, not_found_error?: false) do
      {:ok, parameter} -> parameter
      _ -> nil
    end
  end

  defp time_range(params) do
    with {:ok, range} <- put_time(%{}, :start_timestamp, params["from"]) do
      put_time(range, :end_timestamp, params["to"])
    end
  end

  defp put_time(args, _key, value) when value in [nil, ""], do: {:ok, args}

  defp put_time(args, key, ms) when is_binary(ms) do
    with {ms, ""} <- Integer.parse(ms),
         true <- ms in @min_unix_ms..@max_unix_ms,
         {:ok, dt} <- DateTime.from_unix(ms, :millisecond) do
      {:ok, Map.put(args, key, dt)}
    else
      _ -> {:error, :invalid_time}
    end
  end

  defp put_time(_args, _key, _), do: {:error, :invalid_time}

  defp stream_csv(conn, parameter, range) do
    unit = parameter.datainfo["unit"]
    value_header = if unit in [nil, ""], do: parameter.name, else: "#{parameter.name} [#{unit}]"
    header = ["timestamp_utc,", csv_field(value_header), "\n"]

    case chunk(conn, header) do
      {:ok, conn} ->
        query = csv_query(parameter, range)

        {:ok, conn} =
          Repo.transaction(
            fn ->
              query
              |> Repo.stream(max_rows: @csv_chunk_rows)
              |> Stream.chunk_every(@csv_chunk_rows)
              |> Enum.reduce_while(conn, fn rows, conn ->
                data = Enum.map(rows, &csv_row/1)

                case chunk(conn, data) do
                  {:ok, conn} -> {:cont, conn}
                  {:error, _reason} -> {:halt, conn}
                end
              end)
            end,
            timeout: :infinity
          )

        conn

      {:error, _reason} ->
        conn
    end
  end

  defp csv_query(parameter, range) do
    col = Storage.column(parameter)
    select_cols = Enum.uniq([:timestamp, col, :value_json])

    base =
      from r in Reading,
        where: r.parameter_id == ^parameter.id,
        order_by: [asc: r.timestamp, asc: r.id],
        select: struct(r, ^select_cols)

    base =
      case range[:start_timestamp] do
        nil -> base
        start_ts -> from r in base, where: r.timestamp >= ^start_ts
      end

    case range[:end_timestamp] do
      nil -> base
      end_ts -> from r in base, where: r.timestamp <= ^end_ts
    end
  end

  defp csv_row(pv) do
    [timestamp(pv.timestamp), ",", csv_field(Storage.raw_value(pv)), "\n"]
  end

  defp filename(parameter) do
    node_parts(parameter.module.sec_node)
    |> Kernel.++([parameter.module.name, parameter.name])
    |> join_filename(".csv")
  end

  defp node_filename(node), do: node |> node_parts() |> join_filename(".nxs")

  defp node_parts(node) do
    [node.equipment_id || "node", node.uuid |> to_string() |> String.slice(0, 8)]
  end

  defp join_filename(parts, extension) do
    Enum.map_join(parts, "_", &String.replace(to_string(&1), ~r/[^\w.-]+/, "-")) <> extension
  end

  defp timestamp(%DateTime{} = ts), do: DateTime.to_iso8601(ts)
  defp timestamp(%NaiveDateTime{} = ts), do: NaiveDateTime.to_iso8601(ts) <> "Z"

  defp csv_field(value) when is_number(value), do: to_string(value)
  defp csv_field(value) when is_boolean(value), do: to_string(value)
  defp csv_field(nil), do: ""
  defp csv_field(value) when is_binary(value), do: quote_csv(value)
  defp csv_field(value), do: value |> Jason.encode!() |> quote_csv()

  defp quote_csv(text), do: ~s(") <> String.replace(text, ~s("), ~s("")) <> ~s(")
end
