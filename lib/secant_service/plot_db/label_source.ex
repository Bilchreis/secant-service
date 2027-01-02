defmodule SecantService.PlotDB.LabelSource do
  @moduledoc """
  Where a label comes from: the value at `path` (struct members) in the latest
  reading of the module's parameter `param` (nil: the trace's own).

  For a trace that picks elements, and for an array plot, the path leads to an
  array, which is read at the element's index. `template` is optional; its `{}`
  takes the value, e.g. `"m/z {}"`.
  """

  defstruct param: nil, path: [], template: nil

  @type t :: %__MODULE__{
          param: String.t() | nil,
          path: [String.t()],
          template: String.t() | nil
        }

  @doc """
  The text of a label value: a non-empty string as it is, a number in its
  shortest form (28.0 → "28"), put into the template's `{}`. nil for anything
  else.
  """
  def text(value, template \\ nil) do
    case raw_text(value) do
      nil -> nil
      text when is_binary(template) -> String.replace(template, "{}", text)
      text -> text
    end
  end

  defp raw_text(value) when is_binary(value) and value != "", do: value
  defp raw_text(value) when is_integer(value), do: Integer.to_string(value)

  defp raw_text(value) when is_float(value) do
    if value == Float.round(value) and abs(value) < 1.0e15,
      do: value |> trunc() |> Integer.to_string(),
      else: :erlang.float_to_binary(value, [:short])
  end

  defp raw_text(_value), do: nil
end
