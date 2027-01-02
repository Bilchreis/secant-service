defmodule SecantService.EnumColour do
  @moduledoc """
  The colour of an enum member, by its code: the same on cards, in the
  inspector and in plots.
  """

  # Neutral hues come first and the status-like ones (green, yellow, orange,
  # red) last, so the common codes 0..3 don't read as alarms. The hexes are
  # Tailwind's 500.
  @hues [
    slate: "#64748b",
    blue: "#3b82f6",
    teal: "#14b8a6",
    purple: "#a855f7",
    pink: "#ec4899",
    cyan: "#06b6d4",
    lime: "#84cc16",
    indigo: "#6366f1",
    fuchsia: "#d946ef",
    sky: "#0ea5e9",
    violet: "#8b5cf6",
    emerald: "#10b981",
    zinc: "#71717a",
    stone: "#78716c",
    green: "#22c55e",
    yellow: "#eab308",
    orange: "#f97316",
    amber: "#f59e0b",
    red: "#ef4444",
    rose: "#f43f5e"
  ]

  @doc "The Tailwind hue of a code, which may be negative."
  def hue(code), do: code |> entry() |> elem(0)

  @doc "The colour of a code for a plot."
  def hex(code), do: code |> entry() |> elem(1)

  defp entry(code), do: Enum.at(@hues, Integer.mod(code, length(@hues)))
end
