defmodule SecantService.SecNodes.SecopCheckTriggerTest do
  @moduledoc "The SECoP check runs in the background, after the node is stored."
  use SecantService.DataCase, async: false
  use Oban.Testing, repo: SecantService.Repo

  alias SecantService.{DescribeMessageTransformer, NodeFixtures, SecNodes}
  alias SecantService.SecNodes.SecNode
  alias SecantService.SecNodes.SecNode.AshOban.Worker.RunSecopCheck

  defp store_node(extra \\ %{}) do
    raw = Map.merge(NodeFixtures.raw_description("eq", %{"cryo" => ["value"]}), extra)

    {:ok, node} =
      {~c"127.0.0.1", 1}
      |> NodeFixtures.node_state(raw)
      |> Map.put(:idn, %SecantClient.IDN{version: "v1.0"})
      |> DescribeMessageTransformer.transform()
      |> SecNodes.upsert_sec_node()

    node
  end

  defp args(node), do: %{"primary_key" => %{"uuid" => node.uuid}}

  defp check_result(node), do: SecNodes.get_sec_node_background_results!(node.uuid).check_result

  setup do
    Phoenix.PubSub.subscribe(SecantService.PubSub, SecantService.Topics.secop_checks())
    :ok
  end

  test "a stored node is queued for its check, which stores and broadcasts the result" do
    node = store_node()

    assert node.check_result == nil
    assert_enqueued(worker: RunSecopCheck, args: args(node))

    AshOban.Test.schedule_and_run_triggers({SecNode, :run_secop_check})

    uuid = node.uuid
    assert %{"version" => "1.0", "result" => [_ | _]} = check_result(node)
    assert_receive {:secop_check, ^uuid, %{"version" => "1.0"}}
  end

  test "a remote repository that does not load is retried, and stored after the last attempt" do
    node = store_node(%{schemata: ["http://127.0.0.1:1/schema/repo.yaml"]})

    # the worker raises, so Oban retries the job
    assert_raise Ash.Error.Invalid, ~r/SECoP check will be retried/, fn ->
      perform_job(RunSecopCheck, args(node), attempt: 1, max_attempts: 5)
    end

    assert check_result(node) == nil
    refute_received {:secop_check, _uuid, _result}

    perform_job(RunSecopCheck, args(node), attempt: 5, max_attempts: 5)

    assert %{"result" => diags} = check_result(node)
    assert Enum.any?(diags, &(&1["message"] =~ "could not load repository YAML from http://"))
    uuid = node.uuid
    assert_receive {:secop_check, ^uuid, %{"result" => _}}
  end
end
