defmodule SecantServiceWeb.SystemView.Pages do
  @moduledoc """
  The pages of a system view (`SecantServiceWeb.SystemView`): which of them a
  system has, which is on screen, and the faults their tabs mark.

  A view with a body is one page without a key, a title or roles, so the live
  and the historical view show both kinds the same way.
  """

  alias SecantService.Systems
  alias SecantServiceWeb.SystemView
  alias SecantServiceWeb.SystemView.Widgets

  @type page :: %{
          key: String.t() | nil,
          title: String.t() | nil,
          roles: [SystemView.role_path()],
          body: (map() -> Phoenix.LiveView.Rendered.t())
        }

  @type fault :: %{state: :error | :warning, roles: [SystemView.role_path()]}

  @doc "The pages of `view`, in order; nil when it gives neither pages nor a body."
  @spec of(SystemView.t()) :: [page()] | nil
  def of(%SystemView{pages: [_ | _] = pages}),
    do: Enum.map(pages, &Map.merge(%{roles: []}, Map.take(&1, [:key, :title, :roles, :body])))

  def of(%SystemView{body: body}) when is_function(body, 1),
    do: [%{key: nil, title: nil, roles: [], body: body}]

  def of(%SystemView{}), do: nil

  @doc """
  The pages that the system on screen has: all but those of parts that a
  setup may be without and this one is. The first is always there.
  """
  @spec visible([page()], SystemView.Context.t()) :: [page()]
  def visible([first | rest], sys), do: [first | Enum.reject(rest, &absent?(&1, sys))]

  defp absent?(%{roles: []}, _sys), do: false

  defp absent?(%{roles: roles}, sys),
    do: Enum.all?(roles, &(Widgets.part_state(sys, &1) == :absent))

  @doc "The key of the page on screen: the one that is `wanted`, or the first if there is none."
  @spec current([page()], String.t() | nil) :: String.t() | nil
  def current([first | _] = visible, wanted),
    do: if(Enum.any?(visible, &(&1.key == wanted)), do: wanted, else: first.key)

  @doc """
  Whether nothing of what the page is about is there although some of it
  should be: its panels may then show nothing at all.
  """
  @spec missing?(page(), SystemView.Context.t()) :: boolean()
  def missing?(%{roles: []}, _sys), do: false

  def missing?(%{roles: roles}, sys) do
    states = Enum.map(roles, &Widgets.part_state(sys, &1))
    :missing in states and Enum.all?(states, &(&1 in [:missing, :absent]))
  end

  @doc """
  The faults on `pages`, by key: the worst state, and the roles that have a
  status of error or warning, errors first. A status that cannot be read is an
  error. The status of a role whose node is not connected does not count.
  """
  @spec faults([page()], SystemView.Context.t()) :: %{String.t() => fault()}
  def faults([], _sys), do: %{}

  def faults(pages, sys) do
    states =
      for {role, params} <- sys.reads,
          "status" in params,
          state = Widgets.status_state(sys, role),
          state in [:error, :warning],
          do: {role, state}

    for %{roles: [_ | _]} = page <- pages,
        found = for({role, state} <- states, about?(page, role), do: {state, role}),
        found != [],
        into: %{},
        do: {page.key, fault(found)}
  end

  defp about?(%{roles: roles}, role),
    do: Enum.any?(roles, &(role == &1 or String.starts_with?(role, &1 <> ".")))

  defp fault(found) do
    # :error sorts before :warning
    [{state, _role} | _] =
      sorted = Enum.sort_by(found, fn {state, role} -> {state, Systems.natural_key(role)} end)

    %{state: state, roles: Enum.map(sorted, &elem(&1, 1))}
  end

  @doc "The query of an address for the page `wanted`, which is none for the first."
  def query(nil), do: []
  def query(wanted), do: [page: wanted]

  @doc "The page that the `params` of an address ask for."
  def wanted(%{"page" => key}) when is_binary(key) and key != "", do: key
  def wanted(_params), do: nil
end
