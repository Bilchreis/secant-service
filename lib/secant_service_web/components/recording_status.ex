defmodule SecantServiceWeb.RecordingStatus do
  @moduledoc """
  Says that this copy of the service does not record, and why
  (`SecantService.RecordingLock.status/0`). It then has no nodes, and none can
  be connected.
  """
  use SecantServiceWeb, :html

  alias SecantService.RecordingLock

  attr :status, :any, required: true, doc: "`t:SecantService.RecordingLock.status/0`"

  def recording_notice(assigns) do
    ~H"""
    <div
      :if={@status != :recording}
      id="not-recording"
      role="status"
      class="mb-4 flex items-start gap-2.5 rounded-box border border-st-busy/50 bg-st-busy/10 px-4 py-2.5 text-sm"
    >
      <.icon name="hero-pause-circle" class="size-5 shrink-0 text-st-busy" />
      <span>
        <strong>{reason(@status)}</strong>
        {explanation(@status)} Recordings can be viewed as usual. Nodes can't be connected or scanned for here.
      </span>
    </div>
    """
  end

  @doc "Why this copy does not record, as a sentence."
  @spec reason(RecordingLock.status()) :: String.t()
  def reason({:waiting, :other_copy}),
    do: "Another copy of the service is recording into this database."

  def reason({:waiting, :database}), do: "Not recording: the database can't be reached."
  def reason({:waiting, :soon}), do: "Recording is about to start."
  # it changed meanwhile
  def reason(:recording), do: "Recording has just started."

  defp explanation({:waiting, :other_copy}),
    do: "This one takes over by itself when the other has ended."

  defp explanation({:waiting, :database}), do: "Recording starts by itself once it is back."
  defp explanation(_status), do: "This can take up to a minute."

  @doc "The same in a few words, for the pulse."
  @spec short(RecordingLock.status()) :: String.t()
  def short({:waiting, :other_copy}), do: "Another copy records"
  def short({:waiting, :database}), do: "Database away"
  def short(_status), do: "Starting"
end
