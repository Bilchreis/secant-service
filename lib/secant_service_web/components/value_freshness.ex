defmodule SecantServiceWeb.Components.ValueFreshness do
  @moduledoc """
  Wraps live and historical SECoP value displays with freshness metadata,
  client-side relative age ticking, stale styling for read-only parameters,
  hover/focus timestamp and uncertainty details, and the `html[data-advanced]`
  inline detail seam.

  The server sends the reading's time, threshold and uncertainty as `data-*`
  attributes. The age, the stale mark and the tooltip are made from them in the
  browser alone (`assets/js/value_freshness.mjs`), as they change with its clock.

  All mounted live instances share a single 1-second `setInterval` in the
  colocated `.ValueFreshness` hook, avoiding per-component timers and server
  re-renders per tick.
  """
  use Phoenix.Component

  alias SecantServiceWeb.Components.LocalTime
  alias SecantServiceWeb.ValueFreshness

  @hook_name "#{inspect(__MODULE__)}.ValueFreshness"

  @doc "The compiled colocated hook name for widgets that render their own root element."
  def hook_name, do: @hook_name

  @doc """
  The display fields of a reading for components that keep flat LiveView change
  tracking (such as `SystemView.Widgets`): `ts_ms`, `ts_source`,
  `threshold_ms` and `readonly_attr` (live only), `e_text`, `abs_text` (in UTC)
  and `details?`, whether there is anything to show on hover.
  """
  def prepare(opts) do
    %{freshness: %{ts_ms: ts_ms, source: source, e: e}, mode: mode} = opts
    live? = mode == :live
    e_text = ValueFreshness.format_e(e, opts[:datainfo])

    %{
      ts_ms: ts_ms,
      ts_source: source,
      threshold_ms: if(live?, do: opts[:threshold_ms]),
      readonly_attr: if(live?, do: to_string(opts.readonly)),
      e_text: e_text,
      abs_text: ts_ms && LocalTime.utc_text(ts_ms, :second),
      details?: opts[:base_title] not in [nil, ""] or ts_ms != nil or e_text != nil
    }
  end

  attr :id, :string, required: true
  attr :freshness, :map, required: true
  attr :datainfo, :map, default: nil
  attr :readonly, :boolean, default: false
  attr :threshold_ms, :integer, default: nil
  attr :mode, :atom, default: :live, values: [:live, :historical]
  attr :show_age, :boolean, default: false
  attr :show_dev, :boolean, default: false
  attr :inline, :boolean, default: false
  attr :base_title, :string, default: nil
  attr :class, :any, default: nil
  attr :style, :string, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  @doc """
  Renders an HTML wrapper (`<div>` by default, or `<span>` when `inline={true}`)
  with freshness attributes, optional inline age (`"updated X s ago"`), and
  optional hidden-by-default `.sc-adv inline-flex` metadata.
  """
  def freshness_wrap(assigns) do
    assigns = prepare_assigns(assigns)

    ~H"""
    <%= if @inline do %>
      <span
        id={@id}
        phx-hook=".ValueFreshness"
        tabindex={@details? && "0"}
        data-mode={@mode}
        data-ts-ms={@ts_ms}
        data-ts-source={@ts_source}
        data-threshold-ms={@threshold_ms}
        data-readonly={@readonly_attr}
        data-e={@e_text}
        data-base-title={@base_title}
        class={[@details? && "sc-freshness-focusable", @class]}
        style={@style}
        {@rest}
      >
        {render_slot(@inner_block)}
        <span
          :if={@mode == :live and @show_age and @ts_ms != nil}
          data-freshness-age
          class="ml-1.5 font-sans text-xs font-normal text-muted tabular-nums whitespace-nowrap empty:hidden"
        ></span>
        <span
          :if={@show_dev and (@abs_text != nil or @e_text != nil)}
          class="sc-adv inline-flex ml-1.5 items-center gap-1.5 font-mono text-xs font-normal text-muted"
        >
          <span :if={@abs_text} data-freshness-abs>{@abs_text}</span>
          <span :if={@e_text} data-freshness-e>{@e_text}</span>
        </span>
      </span>
    <% else %>
      <div
        id={@id}
        phx-hook=".ValueFreshness"
        tabindex={@details? && "0"}
        data-mode={@mode}
        data-ts-ms={@ts_ms}
        data-ts-source={@ts_source}
        data-threshold-ms={@threshold_ms}
        data-readonly={@readonly_attr}
        data-e={@e_text}
        data-base-title={@base_title}
        class={[@details? && "sc-freshness-focusable", @class]}
        style={@style}
        {@rest}
      >
        {render_slot(@inner_block)}
        <div
          :if={(@mode == :live and @show_age) or (@show_dev and (@abs_text != nil or @e_text != nil))}
          class="mt-0.5 flex min-h-4 flex-wrap items-baseline gap-x-2 gap-y-0.5 text-xs leading-4 text-muted"
        >
          <span
            :if={@mode == :live and @show_age and @ts_ms != nil}
            data-freshness-age
            class="tabular-nums whitespace-nowrap empty:hidden"
          ></span>
          <span
            :if={@show_dev and (@abs_text != nil or @e_text != nil)}
            class="sc-adv inline-flex items-center gap-1.5 font-mono"
          >
            <span :if={@abs_text} data-freshness-abs>{@abs_text}</span>
            <span :if={@e_text} data-freshness-e>{@e_text}</span>
          </span>
        </div>
      </div>
    <% end %>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".ValueFreshness">
      import { freshness, timeText, tooltipText } from "@/js/value_freshness.mjs";

      const activeLive = new Set();
      let ticker = null;
      let hovered = null;

      // a drawing has no tooltip but a <title> element
      const isDrawing = (el) => el.namespaceURI === "http://www.w3.org/2000/svg";

      const fill = (el, part, text) => {
        const shown = el.querySelector(`[data-freshness-${part}]`);
        if (shown && shown.textContent !== text) shown.textContent = text;
      };

      const refreshTooltip = (el, now) => {
        const text = tooltipText(el.dataset, now);
        if (isDrawing(el)) fill(el, "title", text ?? "");
        else if (text) el.title = text;
        else el.removeAttribute("title");
      };

      // Runs every second for each live value of the page: it writes only what
      // changed, and the tooltip only where the pointer or the focus is.
      const refresh = (el, now) => {
        const { age, stale } = freshness(el.dataset, now);
        fill(el, "age", age);
        if (stale === null) delete el.dataset.valueStale;
        else if (el.dataset.valueStale !== String(stale)) el.dataset.valueStale = stale;
        if (el === hovered || isDrawing(el)) refreshTooltip(el, now);
      };

      const ensureTicker = () => {
        if (ticker !== null || activeLive.size === 0) return;
        ticker = window.setInterval(() => {
          if (document.hidden) return;
          const now = Date.now();
          for (const el of activeLive) refresh(el, now);
        }, 1000);
      };

      const stopTickerIfEmpty = () => {
        if (activeLive.size === 0 && ticker !== null) {
          window.clearInterval(ticker);
          ticker = null;
        }
      };

      const show = (el) => {
        const time = timeText(el.dataset);
        if (time) fill(el, "abs", time);
        refresh(el, Date.now());

        if (time && el.dataset.mode !== "historical") {
          activeLive.add(el);
          ensureTicker();
        } else {
          activeLive.delete(el);
          stopTickerIfEmpty();
        }
      };

      export default {
        mounted() {
          const { el } = this;
          const enter = () => {
            hovered = el;
            refreshTooltip(el, Date.now());
          };
          const leave = () => {
            if (hovered === el) hovered = null;
          };
          el.addEventListener("pointerenter", enter);
          el.addEventListener("focusin", enter);
          el.addEventListener("pointerleave", leave);
          el.addEventListener("focusout", leave);
          show(el);
        },
        updated() {
          show(this.el);
        },
        destroyed() {
          if (hovered === this.el) hovered = null;
          activeLive.delete(this.el);
          stopTickerIfEmpty();
        },
      };
    </script>
    """
  end

  defp prepare_assigns(assigns) do
    assign(assigns, prepare(assigns))
  end
end
