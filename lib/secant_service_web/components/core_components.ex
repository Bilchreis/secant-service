defmodule SecantServiceWeb.CoreComponents do
  @moduledoc """
  Provides core UI components.

  At first glance, this module may seem daunting, but its goal is to provide
  core building blocks for your application, such as modals, tables, and
  forms. The components consist mostly of markup and are well-documented
  with doc strings and declarative assigns. You may customize and style
  them in any way you want, based on your application growth and needs.

  The default components use Tailwind CSS, a utility-first CSS framework.
  See the [Tailwind CSS documentation](https://tailwindcss.com) to learn
  how to customize them or feel free to swap in another framework altogether.

  Icons are provided by [heroicons](https://heroicons.com). See `icon/1` for usage.
  """
  use Phoenix.Component

  alias Phoenix.HTML.Form
  alias Phoenix.LiveView.JS
  use Gettext, backend: SecantServiceWeb.Gettext

  @doc """
  Renders a modal.

  ## Examples

      <.modal id="confirm-modal">
        This is a modal.
      </.modal>

  JS commands may be passed to the `:on_cancel` to configure
  the closing/cancel event, for example:

      <.modal id="confirm" on_cancel={JS.navigate(~p"/posts")}>
        This is another modal.
      </.modal>


  """
  attr :title, :string, default: nil
  attr :id, :string, required: true
  attr :show, :boolean, default: false
  attr :on_cancel, JS, default: %JS{}
  slot :inner_block, required: true

  def modal(assigns) do
    ~H"""
    <script :type={Phoenix.LiveView.ColocatedHook} name=".Modal">
      export default {
        mounted() {
          this.onClose = () => {
            if (this.el.open) this.el.close();
          };
          this.onCancel = (e) => {
            e.preventDefault();
            const closeBtn = this.el.querySelector("[data-modal-close]");
            if (closeBtn) closeBtn.click();
            else if (this.el.open) this.el.close();
          };
          window.addEventListener("myapp:close-modal", this.onClose);
          this.el.addEventListener("cancel", this.onCancel);
          this.sync();
        },
        updated() {
          this.sync();
        },
        sync() {
          const wantOpen = this.el.dataset.show === "true";
          if (wantOpen && !this.el.open) {
            this.el.showModal();
          } else if (!wantOpen && this.el.open) {
            this.el.close();
          }
        },
        destroyed() {
          window.removeEventListener("myapp:close-modal", this.onClose);
          this.el.removeEventListener("cancel", this.onCancel);
          if (this.el.open) this.el.close();
        }
      }
    </script>
    <dialog
      id={@id}
      class="modal items-start justify-items-center overflow-y-auto pt-12 pb-8 sm:pt-16"
      data-show={to_string(@show)}
      phx-mounted={JS.ignore_attributes("open")}
      phx-hook=".Modal"
    >
      <div class="modal-box sc-popover w-full max-w-3xl overflow-visible border border-line bg-base-100">
        <button
          type="button"
          data-modal-close
          class="btn btn-sm btn-circle btn-ghost absolute right-3 top-3 text-muted hover:text-base-content"
          aria-label="Close"
          phx-click={@on_cancel |> JS.dispatch("myapp:close-modal")}
        >
          <.icon name="hero-x-mark" class="size-4" />
        </button>
        <div :if={@title not in [nil, ""]} class="modal-header mb-4 border-b border-line pb-3 pr-8">
          <h3 class="text-base font-bold tracking-tight">{@title}</h3>
        </div>
        {render_slot(@inner_block, @show)}
      </div>
      <div class="modal-backdrop">
        <button type="button" phx-click={@on_cancel |> JS.dispatch("myapp:close-modal")}>
          close
        </button>
      </div>
    </dialog>
    """
  end

  @doc """
  Renders flash notices.

  ## Examples

      <.flash kind={:info} flash={@flash} />
      <.flash kind={:info} phx-mounted={show("#flash")}>Welcome Back!</.flash>
  """
  attr :id, :string, doc: "the optional id of flash container"
  attr :flash, :map, default: %{}, doc: "the map of flash messages to display"
  attr :title, :string, default: nil
  attr :kind, :atom, values: [:info, :error], doc: "used for styling and flash lookup"
  attr :rest, :global, doc: "the arbitrary HTML attributes to add to the flash container"

  slot :inner_block, doc: "the optional inner block that renders the flash message"

  def flash(assigns) do
    assigns = assign_new(assigns, :id, fn -> "flash-#{assigns.kind}" end)

    ~H"""
    <div
      :if={msg = render_slot(@inner_block) || Phoenix.Flash.get(@flash, @kind)}
      id={@id}
      phx-click={JS.push("lv:clear-flash", value: %{key: @kind}) |> hide("##{@id}")}
      role="alert"
      class={[
        "sc-popover fixed top-[calc(var(--app-bar-h,3.25rem)+0.5rem)] right-3 z-50 w-80 sm:w-96 rounded-box border border-line border-l-4 bg-base-100 p-3.5 pr-9 text-base-content",
        @kind == :info && "border-l-st-idle-fill",
        @kind == :error && "border-l-st-error"
      ]}
      {@rest}
    >
      <p
        :if={@title}
        class={[
          "flex items-center gap-1.5 text-sm font-semibold leading-5",
          @kind == :info && "text-st-idle",
          @kind == :error && "text-st-error"
        ]}
      >
        <.icon :if={@kind == :info} name="hero-information-circle-mini" class="size-4 shrink-0" />
        <.icon :if={@kind == :error} name="hero-exclamation-circle-mini" class="size-4 shrink-0" />
        {@title}
      </p>
      <p class={["text-sm leading-5", @title && "mt-1.5"]}>{msg}</p>
      <button
        type="button"
        class="btn btn-ghost btn-xs btn-circle absolute top-2 right-2 text-muted hover:text-base-content"
        aria-label={gettext("close")}
      >
        <.icon name="hero-x-mark-solid" class="size-4" />
      </button>
    </div>
    """
  end

  @doc """
  Renders an input with label and error messages.

  A `Phoenix.HTML.FormField` may be passed as argument,
  which is used to retrieve the input name, id, and values.
  Otherwise all attributes may be passed explicitly.

  ## Types

  This function accepts all HTML input types, considering that:

    * You may also set `type="select"` to render a `<select>` tag

    * `type="checkbox"` is used exclusively to render boolean values

    * For live file uploads, see `Phoenix.Component.live_file_input/1`

  See https://developer.mozilla.org/en-US/docs/Web/HTML/Element/input
  for more information. Unsupported types, such as hidden and radio,
  are best written directly in your templates.

  ## Examples

      <.input field={@form[:email]} type="email" />
      <.input name="my-input" errors={["oh no!"]} />
  """
  attr :id, :any, default: nil
  attr :name, :any
  attr :label, :string, default: nil
  attr :value, :any

  attr :type, :string,
    default: "text",
    values: ~w(checkbox color date datetime-local email file month number password
               search select tel text textarea time url week)

  attr :field, Phoenix.HTML.FormField,
    doc: "a form field struct retrieved from the form, for example: @form[:email]"

  attr :errors, :list, default: []
  attr :checked, :boolean, doc: "the checked flag for checkbox inputs"
  attr :prompt, :string, default: nil, doc: "the prompt for select inputs"
  attr :options, :list, doc: "the options to pass to Phoenix.HTML.Form.options_for_select/2"
  attr :multiple, :boolean, default: false, doc: "the multiple flag for select inputs"
  attr :class, :string, default: nil, doc: "the input class to use over defaults"
  attr :error_class, :string, default: nil, doc: "the input error class to use over defaults"

  attr :rest, :global,
    include: ~w(accept autocomplete capture cols disabled form list max maxlength min minlength
                multiple pattern placeholder readonly required rows size step)

  def input(%{field: %Phoenix.HTML.FormField{} = field} = assigns) do
    errors = if Phoenix.Component.used_input?(field), do: field.errors, else: []

    assigns
    |> assign(field: nil, id: assigns.id || field.id)
    |> assign(:errors, Enum.map(errors, &translate_error(&1)))
    |> assign_new(:name, fn -> if assigns.multiple, do: field.name <> "[]", else: field.name end)
    |> assign_new(:value, fn -> field.value end)
    |> input()
  end

  def input(%{type: "checkbox"} = assigns) do
    assigns =
      assign_new(assigns, :checked, fn ->
        Form.normalize_value("checkbox", assigns[:value])
      end)

    ~H"""
    <div class="fieldset mb-2">
      <label>
        <input type="hidden" name={@name} value="false" disabled={@rest[:disabled]} />
        <span class="label">
          <input
            type="checkbox"
            id={@id}
            name={@name}
            value="true"
            checked={@checked}
            class={@class || "checkbox checkbox-sm"}
            {@rest}
          />{@label}
        </span>
      </label>
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  def input(%{type: "select"} = assigns) do
    ~H"""
    <div class="fieldset mb-2">
      <label>
        <span :if={@label} class="label mb-1">{@label}</span>
        <select
          id={@id}
          name={@name}
          class={[@class || "w-full select", @errors != [] && (@error_class || "select-error")]}
          multiple={@multiple}
          {@rest}
        >
          <option :if={@prompt} value="">{@prompt}</option>
          {Form.options_for_select(@options, @value)}
        </select>
      </label>
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  def input(%{type: "textarea"} = assigns) do
    ~H"""
    <div class="fieldset mb-2">
      <label>
        <span :if={@label} class="label mb-1">{@label}</span>
        <textarea
          id={@id}
          name={@name}
          class={[
            @class || "w-full textarea",
            @errors != [] && (@error_class || "textarea-error")
          ]}
          {@rest}
        >{Form.normalize_value("textarea", @value)}</textarea>
      </label>
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  # All other inputs text, datetime-local, url, password, etc. are handled here...
  def input(assigns) do
    ~H"""
    <div class="fieldset mb-2">
      <label>
        <span :if={@label} class="label mb-1">{@label}</span>
        <input
          type={@type}
          name={@name}
          id={@id}
          value={Form.normalize_value(@type, @value)}
          class={[
            @class || "w-full input",
            @errors != [] && (@error_class || "input-error")
          ]}
          {@rest}
        />
      </label>
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  @doc """
  Generates a generic error message.
  """
  slot :inner_block, required: true

  def error(assigns) do
    ~H"""
    <p class="mt-1.5 flex items-center gap-1.5 text-xs text-st-error">
      <.icon name="hero-exclamation-circle-mini" class="size-4 flex-none" />
      {render_slot(@inner_block)}
    </p>
    """
  end

  @doc """
  Renders a [Heroicon](https://heroicons.com).

  ## Examples

      <.icon name="hero-x-mark-solid" />
      <.icon name="hero-arrow-path" class="ml-1 size-3 animate-spin" />
  """
  attr :name, :string, required: true
  attr :class, :any, default: nil

  def icon(%{name: "hero-" <> _} = assigns) do
    ~H"""
    <span class={[@name, @class]} />
    """
  end

  @doc """
  The icon of SECoP systems. One spread over several nodes has the number of
  its `nodes` as a badge.
  """
  attr :nodes, :integer, default: nil
  attr :class, :any, default: "size-4"

  def system_icon(assigns) do
    ~H"""
    <span class="inline-flex shrink-0 items-center gap-0.5">
      <.icon name="hero-squares-2x2-micro" class={@class} />
      <span
        :if={@nodes}
        data-nodes={@nodes}
        title={"Spread over #{nodes(@nodes)}"}
        class="rounded-full border border-current px-1 text-[10px] leading-3 font-semibold tabular-nums"
      >
        {@nodes}<span class="sr-only">{if @nodes == 1, do: " node", else: " nodes"}</span>
      </span>
    </span>
    """
  end

  @doc "A number of nodes in words."
  def nodes(1), do: "1 node"
  def nodes(count), do: "#{count} nodes"

  ## JS Commands

  def show(js \\ %JS{}, selector) do
    JS.show(js,
      to: selector,
      time: 300,
      transition:
        {"transition-all transform ease-out duration-300",
         "opacity-0 translate-y-4 sm:translate-y-0 sm:scale-95",
         "opacity-100 translate-y-0 sm:scale-100"}
    )
  end

  def hide(js \\ %JS{}, selector) do
    JS.hide(js,
      to: selector,
      time: 200,
      transition:
        {"transition-all transform ease-in duration-200",
         "opacity-100 translate-y-0 sm:scale-100",
         "opacity-0 translate-y-4 sm:translate-y-0 sm:scale-95"}
    )
  end

  @doc """
  Translates an error message using gettext.
  """
  def translate_error({msg, opts}) do
    if count = opts[:count] do
      Gettext.dngettext(SecantServiceWeb.Gettext, "errors", msg, msg, count, opts)
    else
      Gettext.dgettext(SecantServiceWeb.Gettext, "errors", msg, opts)
    end
  end

  @doc """
  Translates the errors for a field from a keyword list of errors.
  """
  def translate_errors(errors, field) when is_list(errors) do
    for {^field, {msg, opts}} <- errors, do: translate_error({msg, opts})
  end

  def table_opts do
    [
      table_attrs: [
        class: "w-full table-fixed border-collapse"
      ],
      thead_th_attrs: [
        class:
          "border-b border-line bg-base-200/70 px-3 py-2.5 text-left text-[11px] font-semibold tracking-wider text-muted uppercase"
      ],
      tbody_tr_attrs: [
        class: "transition-colors hover:bg-base-200/50"
      ],
      tbody_td_attrs: [
        class: "border-b border-line/70 px-3 py-2.5 align-middle"
      ]
    ]
  end

  # the node list has many columns: keep them readable and scroll sideways on
  # narrow screens instead of letting cells overlap
  def browse_table_opts do
    Keyword.update!(table_opts(), :table_attrs, fn attrs ->
      Keyword.update!(
        attrs,
        :class,
        &(&1 <> " min-w-[38rem] [[data-dev]_&]:min-w-[57rem] xl:[[data-dev]_&]:min-w-[72rem]")
      )
    end)
    |> Keyword.put(
      :no_results_content,
      Phoenix.HTML.raw(
        ~s(<p class="px-3 py-10 text-center text-xs text-muted">No recordings here.</p>)
      )
    )
  end

  def node_browser_pagination_opts, do: pagination_opts()
  def history_pagination_opts, do: pagination_opts()

  defp pagination_opts do
    [
      page_links: {:ellipsis, 7},
      wrapper_attrs: [
        class:
          "flex flex-wrap items-center justify-center gap-2 border-t border-line/70 p-3 text-xs"
      ],
      previous_link_attrs: [
        class:
          "rounded-field border border-line bg-base-100 px-2.5 py-1 font-medium text-muted transition-colors hover:border-[var(--sc-line-strong)] hover:text-base-content"
      ],
      next_link_attrs: [
        class:
          "rounded-field border border-line bg-base-100 px-2.5 py-1 font-medium text-muted transition-colors hover:border-[var(--sc-line-strong)] hover:text-base-content"
      ],
      pagination_list_attrs: [
        class: "flex flex-wrap justify-center gap-1"
      ],
      previous_link_content: Phoenix.HTML.raw("Prev"),
      next_link_content: Phoenix.HTML.raw("Next"),
      current_link_attrs: [
        class:
          "rounded-field border border-primary bg-primary px-2.5 py-1 font-semibold text-primary-content shadow-[var(--sc-shadow-card)]"
      ],
      pagination_link_attrs: [
        class:
          "rounded-field border border-line bg-base-100 px-2.5 py-1 text-muted transition-colors hover:border-[var(--sc-line-strong)] hover:text-base-content"
      ]
    ]
  end
end
