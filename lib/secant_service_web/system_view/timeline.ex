defmodule SecantServiceWeb.SystemView.Timeline do
  @moduledoc """
  The timeline of a historical system view: the session's range with its
  recording gaps and a cursor at the chosen time, to drag, click or move with
  the keyboard.

  The server renders the range, the gaps and the chosen time as `data-*`
  attributes (Unix ms; gaps as JSON pairs); the colocated hook draws the
  track from them and keeps them up to date, since LiveView still patches
  `data-*` attributes of an element it otherwise leaves alone. While the
  cursor is dragged or moved with keys the hook pushes `"scrub"` at most
  every 50 ms with `%{"at" => ms}`, then one `"scrub_end"` when the pointer
  or key is released. It ignores the server's cursor meanwhile, and formats
  times in the browser's locale. Its pure parts are in `assets/js/system_timeline.mjs`.
  """
  use Phoenix.Component

  attr :id, :string, required: true
  attr :range, :map, required: true, doc: "%{start:, end:, gaps:} in Unix ms"
  attr :at, :integer, required: true, doc: "the chosen time (Unix ms)"
  attr :in_gap, :boolean, default: false

  def timeline(assigns) do
    ~H"""
    <script :type={Phoenix.LiveView.ColocatedHook} name=".SystemTimeline">
      import { fractionAt, gapLayout, keyStep, timeAtPointer } from "@/js/system_timeline.mjs";
      import { moveCursor } from "@/js/charts/follow.mjs";

      const PUSH_MS = 50;

      const fmt = (t) =>
        new Date(t).toLocaleString(undefined, {
          year: "numeric", month: "short", day: "numeric",
          hour: "2-digit", minute: "2-digit", second: "2-digit",
        });

      export default {
        mounted() {
          this.dragging = false;
          this.keying = false;
          this.lastPush = 0;
          this.pending = null;
          this.read();
          this.build();
          this.draw(this.at);

          this.track.addEventListener("pointerdown", (e) => {
            this.dragging = true;
            this.track.setPointerCapture(e.pointerId);
            this.move(e.clientX);
          });
          this.track.addEventListener("pointermove", (e) => this.dragging && this.move(e.clientX));
          const end = () => {
            if (!this.dragging) return;
            this.dragging = false;
            clearTimeout(this.pending);
            moveCursor(this.local, true);
            this.pushEvent("scrub_end", { at: this.local });
          };
          this.track.addEventListener("pointerup", end);
          this.track.addEventListener("pointercancel", end);
          // a held key repeats: throttled like a drag, ended on release
          this.track.addEventListener("keydown", (e) => {
            const t = keyStep(e.key, this.local ?? this.at, this.start, this.end);
            if (t === null) return;
            e.preventDefault();
            this.keying = true;
            this.draw(t);
            this.local = t;
            this.scrub(t);
          });
          const keyEnd = () => {
            if (!this.keying) return;
            this.keying = false;
            clearTimeout(this.pending);
            moveCursor(this.local, true);
            this.pushEvent("scrub_end", { at: this.local });
          };
          this.track.addEventListener("keyup", keyEnd);
          this.track.addEventListener("blur", keyEnd);
        },

        destroyed() {
          clearTimeout(this.pending);
          if (this.dragging || this.keying) moveCursor(this.local, true);
        },

        // a playback tick moves only the cursor: the gaps are laid out
        // again only when the range or the gaps changed
        updated() {
          const layout = this.layoutKey;
          this.read();
          if (this.layoutKey !== layout) this.layoutGaps();
          if (!this.dragging && !this.keying) this.draw(this.at);
        },

        read() {
          const d = this.el.dataset;
          this.start = Number(d.start);
          this.end = Number(d.end);
          this.at = Number(d.at);
          this.inGap = d.inGap === "true";
          const gaps = d.gaps || "[]";
          if (gaps !== this.gapsJson) {
            this.gapsJson = gaps;
            this.gaps = JSON.parse(gaps);
          }
          this.layoutKey = d.start + "/" + d.end + "/" + gaps;
        },

        build() {
          this.el.innerHTML = "";
          const wrap = document.createElement("div");
          wrap.className = "flex flex-col gap-1.5";

          this.track = document.createElement("div");
          this.track.className =
            "relative h-7 cursor-pointer touch-none rounded-md bg-base-300 outline-none focus-visible:ring-2 focus-visible:ring-primary";
          this.track.tabIndex = 0;
          this.track.setAttribute("role", "slider");
          this.track.setAttribute("aria-label", "Time");

          this.gapLayer = document.createElement("div");
          this.gapLayer.className = "absolute inset-0 overflow-hidden rounded-md";
          this.track.appendChild(this.gapLayer);

          this.fill = document.createElement("div");
          this.fill.className = "absolute inset-y-0 left-0 rounded-l-md bg-primary/15";
          this.track.appendChild(this.fill);

          this.cursor = document.createElement("div");
          this.cursor.className =
            "absolute inset-y-[-3px] w-1 -translate-x-1/2 rounded-full bg-primary shadow";
          this.track.appendChild(this.cursor);

          const labels = document.createElement("div");
          labels.className = "flex justify-between font-mono text-[11px] text-muted";
          this.startLabel = document.createElement("span");
          this.atLabel = document.createElement("span");
          this.atLabel.className = "font-semibold text-base-content";
          this.endLabel = document.createElement("span");
          labels.append(this.startLabel, this.atLabel, this.endLabel);

          wrap.append(this.track, labels);
          this.el.appendChild(wrap);
          this.layoutGaps();
        },

        layoutGaps() {
          this.gapLayer.innerHTML = "";
          for (const { left, width } of gapLayout(this.gaps, this.start, this.end)) {
            const g = document.createElement("div");
            g.className = "absolute inset-y-0";
            g.style.background =
              "repeating-linear-gradient(135deg, transparent 0 4px, var(--color-line) 4px 8px)";
            g.style.left = left + "%";
            g.style.width = Math.max(width, 0.3) + "%";
            g.title = "not recorded";
            this.gapLayer.appendChild(g);
          }
          this.startLabel.textContent = fmt(this.start);
          this.endLabel.textContent = fmt(this.end);
          this.track.setAttribute("aria-valuemin", this.start);
          this.track.setAttribute("aria-valuemax", this.end);
        },

        draw(t) {
          const pct = fractionAt(t, this.start, this.end) * 100;
          this.cursor.style.left = pct + "%";
          this.fill.style.width = pct + "%";
          this.atLabel.textContent = fmt(t);
          this.track.setAttribute("aria-valuenow", t);
          this.track.setAttribute(
            "aria-valuetext",
            fmt(t) + (t === this.at && this.inGap ? " (not recorded)" : "")
          );
          if (!this.dragging && !this.keying) this.local = t;
        },

        move(clientX) {
          const box = this.track.getBoundingClientRect();
          const t = timeAtPointer(clientX, box.left, box.width, this.start, this.end);
          this.draw(t);
          this.local = t;
          this.scrub(t);
        },

        // "scrub" at most every 50 ms, the last time always sent
        scrub(t) {
          moveCursor(t);
          const now = Date.now();
          clearTimeout(this.pending);
          if (now - this.lastPush >= PUSH_MS) {
            this.lastPush = now;
            this.pushEvent("scrub", { at: t });
          } else {
            this.pending = setTimeout(() => {
              this.lastPush = Date.now();
              this.pushEvent("scrub", { at: this.local });
            }, PUSH_MS - (now - this.lastPush));
          }
        },
      };
    </script>
    <div
      id={@id}
      phx-hook=".SystemTimeline"
      phx-update="ignore"
      data-start={@range.start}
      data-end={@range.end}
      data-at={@at}
      data-gaps={Jason.encode!(@range.gaps)}
      data-in-gap={to_string(@in_gap)}
    >
    </div>
    """
  end
end
