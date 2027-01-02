defmodule SecantService.FinaliserJobs do
  @moduledoc "Helpers for `AcquisitionRecorder.Finaliser` Oban jobs in tests (where Oban does not auto-run)."

  import Ecto.Query, only: [from: 2]

  alias SecantService.AcquisitionRecorder.Finaliser
  alias SecantService.Repo

  @queue :acquisition_finaliser

  @doc "Waits until the jobs handed over so far are stored."
  def stored do
    for pid <- Task.Supervisor.children(SecantService.TaskSupervisor), handover?(pid) do
      ref = Process.monitor(pid)
      receive do: ({:DOWN, ^ref, :process, ^pid, _reason} -> :ok)
    end

    :ok
  end

  # filter to Finaliser tasks; other tests may leave long-lived tasks under TaskSupervisor
  defp handover?(pid) do
    with {:dictionary, dictionary} <- Process.info(pid, :dictionary) do
      case dictionary[:"$initial_call"] do
        {module, _name, _arity} -> module == Finaliser
        # task just started; retry until $initial_call is populated
        nil -> handover?(pid)
      end
    end
  end

  @doc "The cycles that wait for their job."
  def waiting do
    stored()

    Repo.all(
      from(j in Oban.Job,
        where: j.queue == ^to_string(@queue) and j.state == "available",
        where: fragment("? \\? 'cycle_id'", j.args),
        select: j.args["cycle_id"],
        order_by: j.id
      )
    )
  end

  @doc "Runs the jobs that wait, in this process."
  def run do
    stored()
    Oban.drain_queue(queue: @queue, with_recursion: true)
  end

  @doc "Sweeps as the cron job does, without running the jobs it creates."
  def sweep do
    :ok = Finaliser.perform(%Oban.Job{args: %{}})
    waiting()
  end
end
