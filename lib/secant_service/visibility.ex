defmodule SecantService.Visibility do
  @moduledoc """
  The SECoP property `visibility` of modules, parameters and commands: whom the
  author of a node meant something for.

  SECoP 1.x has the words `user`, `advanced` and `expert`; SECoP 2.0 has a
  letter each for expert, advanced user and user (`www`, `ww-`, `w--`, with `r`
  for read only), where `-` hides it. Anything else, and nothing at all, is for
  everyone.
  """

  @doc "Whether something is meant for more than the ordinary user."
  @spec advanced?(%{optional(:visibility) => String.t() | nil} | String.t() | nil) :: boolean()
  def advanced?(%{visibility: visibility}), do: advanced?(visibility)
  def advanced?(<<_expert, _advanced, "-">>), do: true
  def advanced?(visibility), do: visibility in ["advanced", "expert"]
end
