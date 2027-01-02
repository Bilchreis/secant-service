// Live plots: the range buttons and the buffers that the flush driver draws.
// Methods of the EChartsChart hook.

import {
  maxArrayPoints,
  maxPoints,
} from "./common";
import { movedAPixel, sharedExtent } from "./layout.mjs";

export const Live = {
  _listenLive() {
    // Older readings for a range that got wider: those before `to`, where the
    // buffers started when they were asked for, and before a series' first
    // buffered reading (a setpoint keeps the one in force).
    this.handleEvent(`prepend-chart-data-${this.el.id}`, ({ req, seriesUpdates, arrayLen, from, to, aggregated, bucket_ms, gaps, activity }) => {
      this._addGaps({ gaps });
      this._addActivity(activity);
      if (req !== this._rangeReq) return;
      // the thinned readings this reply replaces
      if (this._rangeTrim != null) this._trimBuffers(this._rangeTrim);
      this._rangeTrim = null;
      // A thinned range: its gaps are judged at its bucket width. Each series takes
      // the readings before its own first one; the widest such part counts, and
      // replaces the widths of ranges that lie wholly inside it.
      if (this._liveRanges) {
        const lo = from == null ? -Infinity : from;
        const hi = Math.max(
          lo,
          ...(seriesUpdates || []).map(({ seriesIndex }) => {
            const buffer = this._seriesData[seriesIndex] || [];
            const first = buffer.length ? this._pointTs(buffer[0]) : null;
            return first != null && first < to ? first : to;
          }),
        );
        this._liveRanges = this._liveRanges.filter((r) => !(r.from >= lo && r.to <= hi));
        if (aggregated && bucket_ms) this._liveRanges.push({ from: lo, to: hi, bucket_ms });
      }
      (seriesUpdates || []).forEach(({ seriesIndex, data }) => {
        const buffer = this._seriesData[seriesIndex] || [];
        const first = buffer.length ? this._pointTs(buffer[0]) : null;
        const cutoff = first != null && first < to ? first : to;
        const older = data.filter((p) => this._pointTs(p) < cutoff);
        this._seriesData[seriesIndex] = [...older, ...buffer];
        if (this._arrayLen != null && seriesIndex === 0) this._trackHeatRange(older);
      });
      this._coveredFrom = Math.min(this._coveredFrom, from == null ? -Infinity : from);
      if (!aggregated && this._rawFrom <= to) this._rawFrom = this._coveredFrom;
      this._growArrayLen(arrayLen);
      this._dataDirty = true;
    });

    // a click on the same button asks again
    this.handleEvent(`range-chart-error-${this.el.id}`, ({ req }) => {
      if (req === this._rangeReq) this._rangeFailed = true;
    });

    this.handleEvent(`extend-chart-${this.el.id}`, ({ seriesUpdates, arrayLen, snapshot }) => {
      if (snapshot) {
        this._onLatestReading(snapshot);
        return;
      }
      (seriesUpdates || []).forEach(({ seriesIndex, data }) => {
        if (!this._seriesData[seriesIndex]) this._seriesData[seriesIndex] = [];
        this._seriesData[seriesIndex].push(...data);
        if (this._arrayLen != null && seriesIndex === 0) this._trackHeatRange(data);
      });
      this._growArrayLen(arrayLen);
      this._dataDirty = true;
    });

    // in place, so that the active range button and the user's zoom stay
    this.handleEvent(`replace-chart-data-${this.el.id}`, ({ seriesUpdates, activity }) => {
      (seriesUpdates || []).forEach(({ seriesIndex, data }) => {
        this._seriesData[seriesIndex] = data || [];
      });
      this._addActivity(activity);
      this._dataDirty = true;
    });
  },

  _renderRangeButtons() {
    const buttonsEl = document.getElementById(`range-buttons-${this.el.id}`);
    if (!buttonsEl) return;
    if (!this._rangeButtons) {
      // e.g. a heatmap that switched to the latest-reading plot
      buttonsEl.innerHTML = "";
      return;
    }

    buttonsEl.innerHTML = "";
    this._rangeButtons.forEach((btn, index) => {
      const el = document.createElement("button");
      el.textContent = btn.label;
      el.type = "button";
      el.title = btn.step === "all" ? "Every reading" : `The last ${btn.label}`;
      el.setAttribute("aria-pressed", String(index === this._activeButton));
      el.addEventListener("click", () => {
        // the range shown already, unless fetching it failed: then this is the retry
        if (index === this._activeButton && !this._rangeFailed) return;
        this._rangeFailed = false;
        this._activeButton = index;
        buttonsEl.querySelectorAll("button").forEach((b, i) => {
          b.setAttribute("aria-pressed", String(i === index));
        });

        const now = Date.now();
        const { xMin: newXMin, xMax: newXMax } = this._computeRange(btn, now);

        // a reply to an earlier click is for another range
        this._rangeReq = (this._rangeReq || 0) + 1;
        this._rangeTrim = null;
        // wider than the range of which the buffers hold every reading
        if (newXMin === null ? this._coveredFrom > -Infinity : newXMin < this._rawFrom) {
          // thinned readings inside the new range are fetched again, and dropped
          // only when the reply comes, so that a failed fetch leaves them
          if (newXMin !== null && this._rawFrom > this._coveredFrom) this._rangeTrim = this._rawFrom;
          const start = this._rangeTrim ?? this._coveredFrom;
          const to = Number.isFinite(start) ? start : now;
          this.pushEventTo(this.el, "fetch-chart-range", { from: newXMin, to: Math.ceil(to), req: this._rangeReq });
        } else if (newXMin !== null) {
          this.pushEventTo(this.el, "cancel-chart-range", {});
          this._trimBuffers(newXMin);
        }

        if (newXMin !== null) {
          this._chart.setOption({ xAxis: this._xAxisPatch({ min: newXMin, max: newXMax }) });
        } else {
          this._chart.setOption({ xAxis: this._xAxisPatch({ min: null, max: null }) });
        }
        this._dataDirty = true;
      });
      buttonsEl.appendChild(el);
    });
  },

  // a setpoint keeps the reading before the window that is still in force
  _trimBefore(idx, xMin) {
    const d = this._seriesData[idx];
    if (d.length === 0 || this._pointTs(d[0]) >= xMin) return;
    let cutoff = d.findIndex((p) => this._pointTs(p) >= xMin);
    if (cutoff === -1) cutoff = d.length;
    if (this._targetIdx && this._targetIdx.has(String(idx))) cutoff -= 1;
    if (cutoff > 0) this._seriesData[idx] = d.slice(cutoff);
  },

  _computeRange(btn, now) {
    if (btn.step === "all") return { xMin: null, xMax: null };
    const msMap = { minute: 60_000, hour: 3_600_000, day: 86_400_000 };
    const windowMs = (msMap[btn.step] || 0) * (btn.count || 1);
    return { xMin: now - windowMs, xMax: now };
  },

  // Several time axes showing "all" share the extent of all readings: ECharts would
  // fit each to those of its own grid.
  _xAxisPatch(update) {
    if (this._xAxisCount <= 1) return update;
    let shared = update;
    if (update.min == null && update.max == null) {
      const extent = sharedExtent(Object.values(this._seriesData || {}), (p) => this._pointTs(p), Date.now());
      if (extent) shared = { min: extent[0], max: extent[1] };
    }
    return Array.from({ length: this._xAxisCount }, () => shared);
  },

  // `xMin` is null for "all", which drops the oldest beyond the point cap.
  _trimBuffers(xMin) {
    if (xMin !== null) {
      Object.keys(this._seriesData).forEach((idx) => this._trimBefore(idx, xMin));
      this._coveredFrom = Math.max(this._coveredFrom, xMin);
    } else {
      Object.keys(this._seriesData).forEach((idx) => {
        const d = this._seriesData[idx];
        const cap = this._isArrayPlot() ? maxArrayPoints : maxPoints;
        if (d.length > cap) {
          this._seriesData[idx] = d.slice(d.length - cap);
          this._coveredFrom = Math.max(this._coveredFrom, this._pointTs(this._seriesData[idx][0]));
        }
      });
    }
    this._rawFrom = Math.max(this._rawFrom, this._coveredFrom);
  },

  _flushBuffer() {
    if (!this._chart || !this._rangeButtons) return;

    const now = Date.now();
    const btn = this._activeButton != null ? this._rangeButtons[this._activeButton] : null;
    const range = btn ? this._computeRange(btn, now) : { xMin: null, xMax: null };

    // off screen too, so that a hidden chart's buffers stay bounded
    if (this._dataDirty) this._trimBuffers(range.xMin);
    if (!this._isVisible || document.hidden) return;

    // Without new data the time axis still moves on, but a long range takes several
    // ticks to move by a pixel. With the slider open a pixel can be a much shorter
    // time.
    if (!this._dataDirty && !this._sliderOpen && !movedAPixel(this._slid, range, this._chart.getWidth())) return;
    this._slid = range;
    const patch = {};
    if (range.xMin !== null) patch.xAxis = this._xAxisPatch({ min: range.xMin, max: range.xMax });
    // also after a rebuild: the option has the range of the load
    else if (this._xAxisCount > 1 || (btn && this._dataDirty)) patch.xAxis = this._xAxisPatch({ min: null, max: null });

    // an ECharts re-diff over up to maxPoints per series is the expensive part
    if (this._dataDirty) {
      this._dataDirty = false;
      if (this._isArrayPlot() && this._arrayMode === "lines" && this._linesCount !== this._arrayLen) {
        this._rebuild();
        return;
      }
      patch.series = this._withRegions(this._chartSeriesData().map((data, j) => this._dataPatch(data, j)));
      if (this._isArrayPlot() && this._arrayMode !== "lines") Object.assign(patch, this._heatPatch());
      this._renderEmpty();
    } else if (this._targetIdx && this._targetIdx.size > 0) {
      // the held setpoint still has to reach "now"
      patch.series = this._targetSeriesPatch();
    }

    if (Object.keys(patch).length === 0) return;

    try {
      this._chart.setOption(patch);
    } catch (error) {
      console.error("ECharts flush error:", error);
    }
  },
};
