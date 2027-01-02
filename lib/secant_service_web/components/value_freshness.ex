defmodule SecantServiceWeb.Components.ValueFreshness do
  @moduledoc """
  Wraps live and historical SECoP value displays with freshness metadata,
  client-side relative age ticking, stale styling for read-only parameters,
  hover/focus timestamp and uncertainty details, and the `html[data-advanced]`
  inline detail seam.

  All mounted live instances share a single 1-second `setInterval` in the
  colocated `.ValueFreshness` hook, avoiding per-component timers and server
  re-renders per tick.
  """
  use Phoenix.Component

  alias SecantServiceWeb.ValueFreshness

  @hook_name "#{inspect(__MODULE__)}.ValueFreshness"

  @doc "The compiled colocated hook name for widgets that render their own root element."
  def hook_name, do: @hook_name

  @doc """
  Computes flat freshness display fields (`live?`, `ts_ms`, `ts_source`,
  `stale_attr`, `age_text`, `abs_text`, `e_text`, `tooltip`) for components
  that keep flat LiveView change tracking (such as `SystemView.Widgets`).
  """
  def prepare(opts) do
    freshness = Map.get(opts, :freshness) || %{ts_ms: nil, source: nil, e: nil, qualifiers: %{}}
    now_ms = Map.get(opts, :now_ms) || System.system_time(:millisecond)
    mode = Map.get(opts, :mode, :live)
    readonly = Map.get(opts, :readonly, false)
    threshold_ms = Map.get(opts, :threshold_ms, 60_000)
    datainfo = Map.get(opts, :datainfo)
    base_title = Map.get(opts, :base_title)
    live? = mode == :live
    ts_ms = freshness.ts_ms

    stale_attr =
      if live? and readonly and is_integer(ts_ms) do
        to_string(ValueFreshness.stale?(ts_ms, threshold_ms, true, now_ms))
      end

    abs_text =
      case ValueFreshness.format_utc(ts_ms) do
        nil -> nil
        s when freshness.source == :received_at -> s <> " (received)"
        s -> s
      end

    tooltip =
      ValueFreshness.tooltip_text(freshness, datainfo,
        base: base_title,
        mode: mode,
        now_ms: now_ms
      )

    %{
      live?: live?,
      ts_ms: ts_ms,
      ts_source: freshness.source && Atom.to_string(freshness.source),
      stale_attr: stale_attr,
      age_text: if(live?, do: ValueFreshness.format_age(ts_ms, now_ms)),
      age_visible?: live? and ValueFreshness.show_age?(ts_ms, threshold_ms, now_ms),
      abs_text: abs_text,
      e_text: ValueFreshness.format_e(freshness.e, datainfo),
      tooltip: tooltip
    }
  end

  attr :id, :string, required: true
  attr :freshness, :map, required: true
  attr :datainfo, :map, default: nil
  attr :readonly, :boolean, default: false
  attr :threshold_ms, :integer, default: 60_000
  attr :mode, :atom, default: :live, values: [:live, :historical]
  attr :show_age, :boolean, default: false
  attr :show_dev, :boolean, default: false
  attr :inline, :boolean, default: false
  attr :base_title, :string, default: nil
  attr :now_ms, :integer, default: nil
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
        tabindex={@tooltip && "0"}
        title={@tooltip}
        data-mode={@mode}
        data-ts-ms={@ts_ms}
        data-ts-source={@ts_source}
        data-threshold-ms={@live? && @threshold_ms}
        data-readonly={@live? && to_string(@readonly)}
        data-e={@e_text}
        data-base-title={@base_title}
        data-value-stale={@stale_attr}
        class={[@tooltip && "sc-freshness-focusable", @class]}
        style={@style}
        {@rest}
      >
        {render_slot(@inner_block)}
        <span
          :if={@live? and @show_age and @age_text != nil}
          data-freshness-age
          class={[
            "ml-1.5 font-sans text-xs font-normal text-muted tabular-nums whitespace-nowrap",
            not @age_visible? && "hidden"
          ]}
        >
          {@age_text}
        </span>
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
        tabindex={@tooltip && "0"}
        title={@tooltip}
        data-mode={@mode}
        data-ts-ms={@ts_ms}
        data-ts-source={@ts_source}
        data-threshold-ms={@live? && @threshold_ms}
        data-readonly={@live? && to_string(@readonly)}
        data-e={@e_text}
        data-base-title={@base_title}
        data-value-stale={@stale_attr}
        class={[@tooltip && "sc-freshness-focusable", @class]}
        style={@style}
        {@rest}
      >
        {render_slot(@inner_block)}
        <div
          :if={(@live? and @show_age) or (@show_dev and (@abs_text != nil or @e_text != nil))}
          class="mt-0.5 flex min-h-4 flex-wrap items-baseline gap-x-2 gap-y-0.5 text-xs leading-4 text-muted"
        >
          <span
            :if={@live? and @show_age and @age_text != nil}
            data-freshness-age
            class={["tabular-nums whitespace-nowrap", not @age_visible? && "hidden"]}
          >
            {@age_text}
          </span>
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
      const activeLive = new Map();
      let ticker = null;

      const pad = (n, w = 2) => String(n).padStart(w, "0");
      const zoneFormat = new Intl.DateTimeFormat(undefined, { timeZoneName: "short" });
      const zoneByOffset = new Map();
      const zone = (d) => {
        const offset = d.getTimezoneOffset();
        let z = zoneByOffset.get(offset);
        if (z === undefined) {
          z = zoneFormat.formatToParts(d).find((p) => p.type === "timeZoneName")?.value ?? "";
          zoneByOffset.set(offset, z);
        }
        return z;
      };

      const formatLocal = (tsMs) => {
        const d = new Date(tsMs);
        if (isNaN(d)) return null;
        const t =
          `${pad(d.getDate())}.${pad(d.getMonth() + 1)}.${d.getFullYear()} ` +
          `${pad(d.getHours())}:${pad(d.getMinutes())}:${pad(d.getSeconds())}`;
        const z = zone(d);
        return z ? `${t} ${z}` : t;
      };

      const formatAge = (elapsedMs) => {
        const s = Math.max(0, Math.floor(elapsedMs / 1000));
        if (s < 60) return `updated ${s} s ago`;
        if (s < 3600) return `updated ${Math.floor(s / 60)} min ago`;
        if (s < 86400) return `updated ${Math.floor(s / 3600)} h ago`;
        return `updated ${Math.floor(s / 86400)} d ago`;
      };

      const readState = (el) => {
        const rawTs = el.dataset.tsMs;
        const tsMs = rawTs ? Number(rawTs) : NaN;
        const isLive = el.dataset.mode !== "historical";
        const source = el.dataset.tsSource;
        const local = Number.isFinite(tsMs) ? formatLocal(tsMs) : null;
        const absText = local ? (source === "received_at" ? `${local} (received)` : local) : null;
        const thresholdMs = Number(el.dataset.thresholdMs);
        return {
          tsMs,
          isLive,
          absText,
          errText: el.dataset.e || null,
          baseTitle: el.dataset.baseTitle || null,
          thresholdMs: Number.isFinite(thresholdMs) && thresholdMs > 0 ? thresholdMs : 0,
          readonly: el.dataset.readonly === "true",
          isSvg: el.namespaceURI === "http://www.w3.org/2000/svg",
          ageEl: el.querySelector("[data-freshness-age]"),
          absEl: el.querySelector("[data-freshness-abs]"),
          titleEl: el.namespaceURI === "http://www.w3.org/2000/svg"
            ? el.querySelector("[data-freshness-title]")
            : null,
          lastAge: null,
          lastHidden: null,
          lastAbs: null,
          lastTip: null,
          lastStale: null,
        };
      };

      const refresh = (el, st, now) => {
        if (!Number.isFinite(st.tsMs)) return;

        const elapsedMs = st.isLive ? Math.max(0, now - st.tsMs) : 0;
        const age = st.isLive ? formatAge(elapsedMs) : null;
        const pastThreshold = st.isLive && st.thresholdMs > 0 ? elapsedMs > st.thresholdMs : false;

        if (st.ageEl && age) {
          if (st.lastAge !== age) {
            st.ageEl.textContent = age;
            st.lastAge = age;
          }
          const hidden = !pastThreshold;
          if (st.lastHidden !== hidden) {
            st.ageEl.classList.toggle("hidden", hidden);
            st.lastHidden = hidden;
          }
        }

        if (st.absEl && st.absText && st.lastAbs !== st.absText) {
          st.absEl.textContent = st.absText;
          st.lastAbs = st.absText;
        }

        const parts = [st.baseTitle, age, st.absText, st.errText].filter(Boolean);
        const tip = parts.join(" · ");

        if (tip && st.lastTip !== tip) {
          if (st.isSvg) {
            if (st.titleEl) st.titleEl.textContent = tip;
          } else {
            el.setAttribute("title", tip);
          }
          st.lastTip = tip;
        }

        if (st.isLive && st.readonly && st.thresholdMs > 0) {
          const stale = pastThreshold ? "true" : "false";
          if (st.lastStale !== stale) {
            el.dataset.valueStale = stale;
            st.lastStale = stale;
          }
        }
      };

      const ensureTicker = () => {
        if (ticker !== null || activeLive.size === 0) return;
        ticker = window.setInterval(() => {
          if (document.hidden) return;
          const now = Date.now();
          for (const [el, st] of activeLive) refresh(el, st, now);
        }, 1000);
      };

      const stopTickerIfEmpty = () => {
        if (activeLive.size === 0 && ticker !== null) {
          window.clearInterval(ticker);
          ticker = null;
        }
      };

      const syncRegistration = (el, st) => {
        if (st.isLive && Number.isFinite(st.tsMs)) {
          activeLive.set(el, st);
          ensureTicker();
        } else {
          activeLive.delete(el);
          stopTickerIfEmpty();
        }
      };

      export default {
        mounted() {
          const st = readState(this.el);
          refresh(this.el, st, Date.now());
          syncRegistration(this.el, st);
        },
        updated() {
          const st = readState(this.el);
          refresh(this.el, st, Date.now());
          syncRegistration(this.el, st);
        },
        destroyed() {
          activeLive.delete(this.el);
          stopTickerIfEmpty();
        },
      };
    </script>
    """
  end

  attr :id, :string, required: true
  attr :freshness, :map, required: true
  attr :datainfo, :map, default: nil
  attr :readonly, :boolean, default: false
  attr :threshold_ms, :integer, default: 60_000
  attr :mode, :atom, default: :live, values: [:live, :historical]
  attr :base_title, :string, default: nil
  attr :now_ms, :integer, default: nil
  attr :class, :any, default: nil
  attr :rest, :global, include: ~w(x y dx dy text-anchor dominant-baseline font-size)
  slot :inner_block, required: true

  @doc """
  Renders an SVG `<text>` element wired to the shared `.ValueFreshness` hook,
  with `<title>` hover details and `data-value-stale` in `:live` mode.
  """
  def freshness_svg_text(assigns) do
    assigns = prepare_assigns(assigns)

    ~H"""
    <text
      id={@id}
      phx-hook=".ValueFreshness"
      data-mode={@mode}
      data-ts-ms={@ts_ms}
      data-ts-source={@ts_source}
      data-threshold-ms={@live? && @threshold_ms}
      data-readonly={@live? && to_string(@readonly)}
      data-e={@e_text}
      data-base-title={@base_title}
      data-value-stale={@stale_attr}
      class={@class}
      {@rest}
    >
      <title :if={@tooltip} data-freshness-title>{@tooltip}</title>
      {render_slot(@inner_block)}
    </text>
    """
  end

  defp prepare_assigns(assigns) do
    prepared = prepare(assigns)
    assign(assigns, prepared)
  end
end
