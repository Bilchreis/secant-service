defmodule SecantServiceWeb.SessionInterval.Bar do
  @moduledoc """
  The session bar: the whole recorded session with its gaps hatched, a brush
  over the session interval (`SecantServiceWeb.SessionInterval`), a
  date+time picker for each end and width presets.

  The server renders the structure once and the session, the interval and,
  in a system view, the chosen time as `data-*` attributes (Unix ms; gaps as
  JSON pairs). The colocated hook draws the brush and keeps the pickers in
  step; LiveView still patches the `data-*` attributes of the element it
  otherwise leaves alone. While a gesture runs (dragging, a held key) the
  hook draws its own interval and ignores the server's.

  - `mode="system"`: pushes `"interval"` at most every 100 ms while a gesture
    runs, then one `"interval_end"`; presets centre on the chosen time.
  - `mode="history"`: tells the page's plot at once, through the window
    event `session-interval` (`{from, to}`, or `null` for the whole session),
    and pushes one `"interval_end"` when a gesture ends. It follows the
    plot's own zooms (window event `session-interval:plot`) and pushes them,
    250 ms after the last, or at once on the next pointer press anywhere.

  Both push `%{"from" => ms, "to" => ms}`; the whole session is sent as its
  own start and end. A `"session-interval"` push from the server moves the
  brush and, in history mode, the plot. Its pure parts are in
  `assets/js/session_interval.mjs`.
  """
  use Phoenix.Component

  @presets [
    {"10m", "10 min", 10 * 60_000},
    {"1h", "1 h", 3_600_000},
    {"6h", "6 h", 6 * 3_600_000},
    {"1d", "1 d", 24 * 3_600_000}
  ]

  attr :id, :string, required: true
  attr :mode, :string, required: true, values: ~w(system history)
  attr :range, :map, required: true, doc: "%{start:, end:, gaps:} of the session, in Unix ms"
  attr :interval, :any, required: true, doc: "{from, to} in Unix ms, or nil for the whole session"
  attr :at, :integer, default: nil, doc: "the chosen time of a system view (Unix ms)"

  def bar(assigns) do
    {from, to} = SecantServiceWeb.SessionInterval.bounds(assigns.interval, assigns.range)
    length = assigns.range.end - assigns.range.start

    assigns =
      assigns
      |> assign(:from, from)
      |> assign(:to, to)
      |> assign(
        :presets,
        for({key, label, width} <- @presets, width < length, do: {key, label, width})
      )

    ~H"""
    <script :type={Phoenix.LiveView.ColocatedHook} name=".SessionBar">
      import {
        brushLayout, centreAt, fromLocalInput, isWhole, moveBrush, pickEnd,
        pickStart, presetInterval, resizeBrush, toLocalInput,
      } from "@/js/session_interval.mjs";
      import { gapLayout, timeAtPointer } from "@/js/system_timeline.mjs";

      const fmt = (t) =>
        new Date(t).toLocaleString(undefined, {
          year: "numeric", month: "short", day: "numeric",
          hour: "2-digit", minute: "2-digit", second: "2-digit",
        });

      // the brush's edges stay grabbable however narrow it is
      const EDGE_PX = 8;

      export default {
        mounted() {
          this.gesture = null;
          this.lastPush = 0;
          this.throttle = null;
          this.debounce = null;
          const q = (role) => this.el.querySelector(`[data-role="${role}"]`);
          this.track = q("track");
          this.gapLayer = q("gaps");
          this.brush = q("brush");
          this.cursor = q("cursor");
          this.fromInput = q("from");
          this.toInput = q("to");
          this.startLabel = q("start");
          this.endLabel = q("end");
          this.presets = [...this.el.querySelectorAll("[data-preset]")];

          this.read();
          this.local = { ...this.server };
          this.layout();
          this.draw();

          this.track.addEventListener("pointerdown", (e) => this.pointerDown(e));
          this.track.addEventListener("pointermove", (e) => this.gesture?.pointer && this.pointerMove(e));
          this.track.addEventListener("pointerup", () => this.gesture?.pointer && this.endGesture());
          this.track.addEventListener("pointercancel", () => this.gesture?.pointer && this.endGesture());
          this.track.addEventListener("keydown", (e) => this.keyDown(e));
          this.track.addEventListener("keyup", () => this.gesture?.key && this.endGesture());
          this.track.addEventListener("blur", () => this.gesture?.key && this.endGesture());

          // a typed time counts once the field is left or Enter pressed: the
          // browser reports every edited part of it (the hour before the
          // minutes), and each would move the interval
          for (const input of [this.fromInput, this.toInput]) {
            input.addEventListener("keydown", (e) => {
              if (e.key !== "Enter") return;
              e.preventDefault();
              this.pick(input);
            });
            // the field shows the interval again, as clamped or moved
            input.addEventListener("blur", () => {
              this.pick(input);
              this.draw();
            });
          }
          for (const button of this.presets) {
            button.addEventListener("click", () => {
              const width = button.dataset.preset === "" ? null : Number(button.dataset.preset);
              this.commit(presetInterval(width, { mode: this.mode, at: this.at, ...this.local, start: this.start, end: this.end }));
            });
          }

          // the server moved the interval (an acquisition picked, browser back)
          this.handleEvent("session-interval", ({ from, to }) => {
            if (this.gesture) return;
            this.local = from == null ? { from: this.start, to: this.end } : { from, to };
            this.draw();
            this.tellPlot();
          });

          if (this.mode === "history") {
            this.onPlot = (e) => {
              if (this.gesture) return;
              const w = e.detail;
              this.local = w ? this.inside(w) : { from: this.start, to: this.end };
              this.draw();
              clearTimeout(this.debounce);
              this.debounce = setTimeout(() => this.flush(), 250);
            };
            window.addEventListener("session-interval:plot", this.onPlot);
            // a plot zoom still waiting goes out before whatever the next press does
            this.onPress = () => this.flush();
            document.addEventListener("pointerdown", this.onPress, true);
          }
        },

        destroyed() {
          clearTimeout(this.throttle);
          clearTimeout(this.debounce);
          if (this.onPlot) window.removeEventListener("session-interval:plot", this.onPlot);
          if (this.onPress) document.removeEventListener("pointerdown", this.onPress, true);
        },

        updated() {
          const key = this.layoutKey;
          this.read();
          if (this.layoutKey !== key) this.layout();
          if (!this.gesture && !this.debounce) this.local = { ...this.server };
          this.draw();
        },

        read() {
          const d = this.el.dataset;
          this.mode = d.mode;
          this.start = Number(d.start);
          this.end = Number(d.end);
          this.at = d.at ? Number(d.at) : null;
          this.server = { from: Number(d.from), to: Number(d.to) };
          const gaps = d.gaps || "[]";
          if (gaps !== this.gapsJson) {
            this.gapsJson = gaps;
            this.gaps = JSON.parse(gaps);
          }
          this.layoutKey = d.start + "/" + d.end + "/" + gaps;
        },

        inside({ from, to }) {
          const f = Math.max(this.start, Math.min(from, this.end));
          const t = Math.max(f, Math.min(to, this.end));
          return t > f ? { from: f, to: t } : { from: this.start, to: this.end };
        },

        layout() {
          this.gapLayer.innerHTML = "";
          for (const { left, width } of gapLayout(this.gaps, this.start, this.end)) {
            const g = document.createElement("div");
            g.className = "absolute inset-y-0";
            g.style.background =
              "repeating-linear-gradient(135deg, transparent 0 3px, var(--color-line) 3px 6px)";
            g.style.left = left + "%";
            g.style.width = Math.max(width, 0.3) + "%";
            g.title = "not recorded";
            this.gapLayer.appendChild(g);
          }
          this.startLabel.textContent = fmt(this.start);
          this.endLabel.textContent = fmt(this.end);
          for (const input of [this.fromInput, this.toInput]) {
            input.min = toLocalInput(this.start);
            input.max = toLocalInput(this.end);
          }
          this.track.setAttribute("aria-valuemin", this.start);
          this.track.setAttribute("aria-valuemax", this.end);
        },

        draw() {
          const { from, to } = this.local;
          const { left, width } = brushLayout(from, to, this.start, this.end);
          this.brush.style.left = left + "%";
          this.brush.style.width = width + "%";
          if (this.cursor) {
            const show = this.at != null;
            this.cursor.hidden = !show;
            if (show) this.cursor.style.left = brushLayout(this.at, this.at, this.start, this.end).left + "%";
          }
          // a field being typed in keeps what is typed
          if (document.activeElement !== this.fromInput) this.fromInput.value = toLocalInput(from);
          if (document.activeElement !== this.toInput) this.toInput.value = toLocalInput(to);
          const whole = isWhole(from, to, this.start, this.end);
          for (const button of this.presets) {
            const active = button.dataset.preset === "" ? whole : !whole && Number(button.dataset.preset) === to - from;
            button.classList.toggle("btn-active", active);
            button.setAttribute("aria-pressed", String(active));
          }
          this.track.setAttribute("aria-valuetext", fmt(from) + " to " + fmt(to));
        },

        // --- gestures --------------------------------------------------------

        timeAt(clientX) {
          const box = this.track.getBoundingClientRect();
          return timeAtPointer(clientX, box.left, box.width, this.start, this.end);
        },

        pointerDown(e) {
          const box = this.track.getBoundingClientRect();
          const b = this.brush.getBoundingClientRect();
          const t = this.timeAt(e.clientX);
          const near = (x) => Math.abs(e.clientX - x) <= EDGE_PX;
          // on an edge (the nearer one when the brush is narrow), on the
          // brush, or elsewhere: centred there, then moved
          let kind;
          if (near(b.left) || near(b.right)) {
            kind = Math.abs(e.clientX - b.left) <= Math.abs(e.clientX - b.right) ? "from" : "to";
          } else if (e.clientX > b.left && e.clientX < b.right) {
            kind = "move";
          } else {
            this.local = centreAt(t, this.local.to - this.local.from, this.start, this.end);
            kind = "move";
          }
          this.track.setPointerCapture(e.pointerId);
          this.gesture = {
            pointer: true,
            kind,
            t0: t,
            from0: this.local.from,
            to0: this.local.to,
            // one pixel of the track in ms: the narrowest the brush gets
            minWidth: Math.max(1000, (this.end - this.start) / Math.max(1, box.width)),
          };
          this.step(this.local);
        },

        pointerMove(e) {
          const g = this.gesture;
          const t = this.timeAt(e.clientX);
          const next =
            g.kind === "move"
              ? moveBrush(g.from0, g.to0, t - g.t0, this.start, this.end)
              : resizeBrush(g.from0, g.to0, g.kind, t, this.start, this.end, g.minWidth);
          this.step(next);
        },

        keyDown(e) {
          const { from, to } = this.local;
          const w = to - from;
          const by = { ArrowLeft: -w / 10, ArrowRight: w / 10, ArrowDown: -w / 10, ArrowUp: w / 10, PageDown: -w, PageUp: w };
          let next;
          if (e.key in by) next = moveBrush(from, to, by[e.key], this.start, this.end);
          else if (e.key === "Home") next = moveBrush(from, to, this.start - from, this.start, this.end);
          else if (e.key === "End") next = moveBrush(from, to, this.end - to, this.start, this.end);
          else return;
          e.preventDefault();
          if (!this.gesture) this.gesture = { key: true };
          this.step(next);
        },

        // a step of a running gesture: drawn, the plot told, and in a system
        // view pushed at most every 100 ms (the last one always)
        step(next) {
          this.local = next;
          this.draw();
          this.tellPlot();
          if (this.mode !== "system") return;
          const now = Date.now();
          clearTimeout(this.throttle);
          if (now - this.lastPush >= 100) {
            this.lastPush = now;
            this.pushEvent("interval", this.local);
          } else {
            this.throttle = setTimeout(() => {
              this.lastPush = Date.now();
              this.pushEvent("interval", this.local);
            }, 100 - (now - this.lastPush));
          }
        },

        endGesture() {
          this.gesture = null;
          clearTimeout(this.throttle);
          this.pushEvent("interval_end", this.local);
        },

        // the time typed in a picker, unless it is the one shown (to the
        // second: Chrome gives 16:03:00 as 16:03)
        pick(input) {
          const shown = input === this.fromInput ? this.local.from : this.local.to;
          const t = fromLocalInput(input.value);
          if (t !== null && Math.floor(t / 1000) === Math.floor(shown / 1000)) return;
          const pickIt = input === this.fromInput ? pickStart : pickEnd;
          const next = pickIt(t, this.local.from, this.local.to, this.start, this.end);
          if (next.from === this.local.from && next.to === this.local.to) return;
          this.commit(next);
        },

        // a single change (a typed time, a preset)
        commit(next) {
          this.local = next;
          this.draw();
          this.tellPlot();
          clearTimeout(this.throttle);
          this.pushEvent("interval_end", this.local);
        },

        flush() {
          if (!this.debounce) return;
          clearTimeout(this.debounce);
          this.debounce = null;
          this.pushEvent("interval_end", this.local);
        },

        tellPlot() {
          if (this.mode !== "history") return;
          const { from, to } = this.local;
          const detail = isWhole(from, to, this.start, this.end) ? null : { from, to };
          window.dispatchEvent(new CustomEvent("session-interval", { detail }));
        },
      };
    </script>
    <div
      id={@id}
      phx-hook=".SessionBar"
      phx-update="ignore"
      data-mode={@mode}
      data-start={@range.start}
      data-end={@range.end}
      data-gaps={Jason.encode!(@range.gaps)}
      data-from={@from}
      data-to={@to}
      data-at={@at}
    >
      <div class="flex flex-col gap-1.5">
        <div class="flex flex-wrap items-center gap-2">
          <label class="input input-sm w-auto gap-1.5 font-mono text-xs">
            <span class="label text-[11px]">from</span>
            <input
              id={"#{@id}-from"}
              data-role="from"
              type="datetime-local"
              step="1"
              aria-label="Start of the interval"
            />
          </label>
          <label class="input input-sm w-auto gap-1.5 font-mono text-xs">
            <span class="label text-[11px]">to</span>
            <input
              id={"#{@id}-to"}
              data-role="to"
              type="datetime-local"
              step="1"
              aria-label="End of the interval"
            />
          </label>
          <span class="flex-1"></span>
          <div class="join" id={"#{@id}-presets"}>
            <button
              :for={{key, label, width} <- @presets}
              id={"#{@id}-preset-#{key}"}
              type="button"
              data-preset={width}
              class="btn btn-xs join-item"
            >
              {label}
            </button>
            <button
              id={"#{@id}-preset-all"}
              type="button"
              data-preset=""
              class="btn btn-xs join-item"
            >
              all
            </button>
          </div>
        </div>
        <div
          id={"#{@id}-track"}
          data-role="track"
          role="slider"
          tabindex="0"
          aria-label="Interval"
          class="sc-well relative h-4 cursor-pointer touch-none select-none rounded-field border outline-none focus-visible:ring-2 focus-visible:ring-primary"
        >
          <div data-role="gaps" class="absolute inset-0 overflow-hidden rounded"></div>
          <div
            id={"#{@id}-brush"}
            data-role="brush"
            class="absolute inset-y-0 min-w-0.5 cursor-grab rounded-sm border border-primary bg-primary/25 transition-colors hover:bg-primary/35 active:cursor-grabbing"
          >
            <span class="absolute inset-y-0 -left-1 w-2 cursor-ew-resize"></span>
            <span class="absolute inset-y-0 -right-1 w-2 cursor-ew-resize"></span>
          </div>
          <div
            :if={@mode == "system"}
            data-role="cursor"
            class="pointer-events-none absolute inset-y-[-2px] w-0.5 -translate-x-1/2 rounded-full bg-primary"
          >
          </div>
        </div>
        <div class="flex justify-between font-mono text-[11px] text-muted">
          <span data-role="start"></span>
          <span data-role="end"></span>
        </div>
      </div>
    </div>
    """
  end
end
