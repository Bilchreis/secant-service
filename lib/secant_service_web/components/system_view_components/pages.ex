defmodule SecantServiceWeb.SystemViewComponents.Pages do
  @moduledoc """
  The pages of a system view and their tabs, for the live and the historical
  view (`SecantServiceWeb.SystemView.Pages` says which there are).

  All of them are rendered and one is shown, so that what was typed or edited
  in a page is still there after a look at another. What an update sends is
  what changed: the pages are iterated over what the view declares, and the
  page on screen, the faults and the missing parts are derived apart from it.

  A page never needs more than the window: `FitPage` (`assets/js/fit_page.mjs`)
  shows one that is higher at a smaller scale.
  """
  use Phoenix.Component

  import SecantServiceWeb.CoreComponents
  import SecantServiceWeb.SystemView.Widgets, only: [derive: 3]

  alias SecantServiceWeb.SystemView
  alias SecantServiceWeb.SystemView.Pages

  attr :pages, :list, required: true, doc: "every page of the view"
  attr :sys, :map, required: true
  attr :wanted, :string, default: nil, doc: "the page the address asks for"
  attr :base, :string, required: true, doc: "the address of the view, without a query"
  attr :query, :list, default: [], doc: "what the address has besides the page"

  @doc "The tabs of a view with more than one page; nothing for others."
  def page_tabs(assigns) do
    assigns =
      derive(assigns, [:pages, :wanted], fn a ->
        visible = Pages.visible(a.pages, a.sys)

        tabbed = if match?([_, _ | _], visible), do: visible, else: []
        faults = Pages.faults(tabbed, a.sys)

        %{
          # with its fault, so that a new one sends its tab only
          tabs: Enum.map(tabbed, &{&1.key, &1.title, faults[&1.key]}),
          first: hd(visible).key,
          current: Pages.current(visible, a.wanted)
        }
      end)

    ~H"""
    <nav :if={@tabs != []} id="view-tabs" class="sv-tabs" aria-label="Pages">
      <.link
        :for={{key, title, fault} <- @tabs}
        :key={key}
        id={"view-tab-" <> key}
        patch={address(@base, @query, key != @first && key)}
        aria-current={key == @current && "page"}
        title={fault_title(fault)}
        class="sv-tab"
      >
        {title}<.fault_mark :if={fault} state={fault.state} />
      </.link>
    </nav>
    """
  end

  attr :state, :atom, required: true

  defp fault_mark(assigns) do
    ~H"""
    <span
      data-fault={@state}
      class={["flex", if(@state == :error, do: "text-st-error", else: "text-st-warn")]}
    >
      <.icon
        name={
          if(@state == :error,
            do: "hero-x-circle-micro",
            else: "hero-exclamation-triangle-micro"
          )
        }
        class="size-4"
      />
      <span class="sr-only"> ({@state})</span>
    </span>
    """
  end

  defp fault_title(nil), do: nil

  defp fault_title(%{state: state, roles: roles}),
    do: "#{if(state == :error, do: "Error", else: "Warning")}: #{Enum.join(roles, ", ")}"

  defp address(base, query, key) do
    case query ++ Pages.query(key || nil) do
      [] -> base
      query -> base <> "?" <> URI.encode_query(query)
    end
  end

  attr :pages, :list, required: true, doc: "every page of the view"
  attr :sys, :map, required: true
  attr :wanted, :string, default: nil, doc: "the page the address asks for"

  @doc """
  The pages of the view, each in a section of its own, one of them on screen;
  the body of a view without pages in a section as well.
  """
  def view_pages(assigns) do
    assigns =
      derive(assigns, [:pages, :wanted], fn a ->
        visible = Pages.visible(a.pages, a.sys)

        %{
          visible: visible,
          current: Pages.current(visible, a.wanted),
          # the first page shows its drawing without them, and the header
          # names what is missing
          missing: for(page <- tl(visible), Pages.missing?(page, a.sys), do: page.key)
        }
      end)

    ~H"""
    <section
      :for={page <- @visible}
      :key={page.key}
      id={"view-page-#{page.key || "only"}"}
      class={[
        "sv-body rounded-box border border-line bg-base-100 p-4",
        page.key && "sv-view-page"
      ]}
      aria-label={page.title}
      hidden={page.key != @current}
      phx-hook="FitPage"
    >
      <div class="sv-page-content">
        <p :if={page.key in @missing} data-page-missing class="mb-3 text-sm text-muted">
          This part of the system is missing: no module provides it.
        </p>
        <.page_body body={page.body} sys={@sys} />
      </div>
    </section>
    """
  end

  attr :body, :any, required: true
  attr :sys, :map, required: true

  # a body, fetched from its definition when the page loads (a definitions
  # load re-mounts the page), with the context
  defp page_body(assigns) do
    ~H"""
    {@body.(SystemView.body_assigns(assigns))}
    """
  end
end
