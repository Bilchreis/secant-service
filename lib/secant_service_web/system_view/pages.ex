defmodule SecantServiceWeb.SystemView.Pages do
  @moduledoc """
  The pages of a system view (`SecantServiceWeb.SystemView`). A view with a body is
  one page without a key, a title or roles.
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

  @spec of(SystemView.t()) :: [page()] | nil
  def of(%SystemView{pages: [_ | _] = pages}),
    do: Enum.map(pages, &Map.merge(%{roles: []}, Map.take(&1, [:key, :title, :roles, :body])))

  def of(%SystemView{body: body}) when is_function(body, 1),
    do: [%{key: nil, title: nil, roles: [], body: body}]

  def of(%SystemView{}), do: nil

  @doc """
  The pages without those whose roles are all absent and optional. The first is
  always there.
  """
  @spec visible([page()], SystemView.Context.t()) :: [page()]
  def visible([first | rest], sys), do: [first | Enum.reject(rest, &absent?(&1, sys))]

  defp absent?(%{roles: []}, _sys), do: false

  defp absent?(%{roles: roles}, sys),
    do: Enum.all?(roles, &(Widgets.part_state(sys, &1) == :absent))

  @doc "The key of the page on screen: `wanted`, or that of the first if there is none such."
  @spec current([page()], String.t() | nil) :: String.t() | nil
  def current([first | _] = visible, wanted),
    do: if(Enum.any?(visible, &(&1.key == wanted)), do: wanted, else: first.key)

  @doc """
  Whether nothing of what the page is about is there although some of it should
  be: its panels may then show nothing at all.
  """
  @spec missing?(page(), SystemView.Context.t()) :: boolean()
  def missing?(%{roles: []}, _sys), do: false

  def missing?(%{roles: roles}, sys) do
    states = Enum.map(roles, &Widgets.part_state(sys, &1))
    :missing in states and Enum.all?(states, &(&1 in [:missing, :absent]))
  end

  @doc """
  The faults on `pages`, by key: the worst state, and the roles with a status of
  error or warning, errors first. A status that cannot be read is an error; that
  of a role whose node is not connected does not count.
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

  def query(nil), do: []
  def query(wanted), do: [page: wanted]

  def wanted(%{"page" => key}) when is_binary(key) and key != "", do: key
  def wanted(_params), do: nil
end
