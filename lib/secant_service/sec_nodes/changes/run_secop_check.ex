defmodule SecantService.SecNodes.Changes.RunSecopCheck do
  @moduledoc """
  Checks the stored description of a sec node and stores the result in
  `check_result`, then broadcasts it on `SecantService.Topics.secop_checks/0`
  as `{:secop_check, uuid, check_result}`.

  When the checker marks a failure as retryable (a remote `schemata`
  repository that timed out or answered 429 or 5xx), the action fails so its
  job is retried, unless `final?: true` (the last attempt): then that failure
  is stored as the result. Any other result is stored right away.
  """

  use Ash.Resource.Change
  require Logger

  alias SecantService.SecopCheck

  @impl true
  def change(changeset, opts, _context) do
    changeset
    |> Ash.Changeset.before_action(fn changeset -> check(changeset, opts[:final?]) end)
    |> Ash.Changeset.after_action(fn _changeset, node ->
      Phoenix.PubSub.broadcast(
        SecantService.PubSub,
        SecantService.Topics.secop_checks(),
        {:secop_check, node.uuid, node.check_result}
      )

      {:ok, node}
    end)
  end

  defp check(changeset, final?) do
    node = changeset.data
    describe_str = node.describe_message_raw || Jason.encode!(node.describe_message)

    case SecopCheck.run(describe_str, node.secop_version) do
      {:transient, %{"result" => diags}} when not final? ->
        message = Enum.find_value(diags, & &1["message"])
        Logger.info("SECoP check of #{node.equipment_id} will be retried: #{message}")
        Ash.Changeset.add_error(changeset, "SECoP check will be retried: #{message}")

      {_status, result} ->
        Ash.Changeset.force_change_attribute(changeset, :check_result, result)
    end
  end
end
