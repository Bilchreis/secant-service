defmodule SecantService.SecNodes.Changes.RunSecopCheck do
  @moduledoc """
  Checks the stored description of a session, stores the result in `check_result`, and
  announces it on `SecantService.Topics.secop_checks/0`.

  After a transient failure (`SecantService.SecopCheck.run/2`) the action fails, so that
  its job is repeated. With `final?: true` (the last attempt) that failure is stored as
  the result.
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
