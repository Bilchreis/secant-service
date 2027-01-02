// Pointer hover readout for canvas heatmaps, marked recording-gap regions and
// the acquisition activity strip.
// Methods of the EChartsChart hook (see ./echarts_chart.js).

import { formatAxisNumber, formatBucket } from "./common";
import { formatTime } from "../time.mjs";
import { gapAt, gapText } from "./gaps.mjs";
import { activityText } from "./activity.mjs";
import { indexText } from "./labels.mjs";

export const Readout = {
  _bindHeatTooltip() {
    if (this._heatTipBound || !this._chart) return;
    this._heatTipBound = true;
    this._hoverSeries = null;

    const retip = (p) => {
      const ev = p.event && p.event.event;
      if (!ev) return;
      this._chart.dispatchAction({ type: "hideTip" });
      this._chart.dispatchAction({ type: "showTip", x: ev.offsetX, y: ev.offsetY });
    };

    this._chart.on("mouseover", { seriesType: "line" }, (p) => {
      this._hoverSeries = p.seriesIndex;
      retip(p);
    });
    this._chart.on("mouseout", { seriesType: "line" }, (p) => {
      this._hoverSeries = null;
      retip(p);
    });

    const zr = this._chart.getZr();
    zr.on("mousemove", (e) => {
      this._pointer = { x: e.offsetX, y: e.offsetY };
      this._showReadout();
    });
    zr.on("globalout", () => {
      this._pointer = null;
      if (this._heatTip) this._heatTip.style.display = "none";
    });
    this._chart.on("finished", () => this._pointer && this._showReadout());
  },

  _showReadout() {
    const p = this._pointer;
    // the strip first: it lies over the readings at the top of the grid
    const strip = p && this._activityAtPixel(p.x, p.y);
    const hit = p && !strip && this._heatCellAt(p.x, p.y);
    const gap = p && !strip && !hit && this._gapAtPixel(p.x, p.y);
    this.el.classList.toggle("gap-hover", !!(gap || strip));

    if (!strip && !hit && !gap) {
      if (this._heatTip) this._heatTip.style.display = "none";
      return;
    }

    if (!this._heatTip || !this._heatTip.isConnected) {
      this._heatTip = document.createElement("div");
      this._heatTip.className =
        "pointer-events-none absolute z-10 rounded border border-line bg-base-100 px-2 py-1 font-mono text-[11px] whitespace-pre-wrap shadow-sm";
      this.el.style.position = this.el.style.position || "relative";
      this.el.appendChild(this._heatTip);
    }

    if (strip) {
      this._heatTip.textContent = activityText(strip, Date.now(), { time: formatTime, duration: formatBucket });
    } else if (hit) {
      const time = formatTime(hit.t);
      const unit = this._arrayUnit ? ` ${this._arrayUnit}` : "";
      const value = typeof hit.v === "number" ? formatAxisNumber(hit.v) : hit.v;
      const index = indexText(this._indexLabels, hit.i);
      this._heatTip.textContent = `${time}  ${index}  ${value}${unit}${hit.label ? `  ${hit.label}` : ""}`;
    } else {
      this._heatTip.textContent = gapText(gap, Date.now(), { time: formatTime, duration: formatBucket });
    }

    this._heatTip.style.display = "";
    this._heatTip.style.maxWidth = `${Math.max(120, this.el.clientWidth - 8)}px`;
    this._heatTip.style.left = "0px";
    const left = Math.min(p.x + 12, this.el.clientWidth - this._heatTip.offsetWidth - 4);
    this._heatTip.style.left = `${Math.max(0, left)}px`;
    // below the strip, which it would hide; above the pointer elsewhere
    const above = strip ? p.y + 14 : p.y - 30;
    const top = Math.min(above, this.el.clientHeight - this._heatTip.offsetHeight - 4);
    this._heatTip.style.top = `${Math.max(0, top)}px`;
  },

  _gapAtPixel(x, y) {
    const regions = this._gapsOn ? this._gapRegions() : [];
    if (regions.length === 0) return null;
    const axes = this._timeAxes || [{ xAxisIndex: 0, gridIndex: 0 }];
    const axis = axes.find(({ gridIndex }) => this._chart.containPixel({ gridIndex }, [x, y]));
    if (!axis) return null;
    const t = this._chart.convertFromPixel({ xAxisIndex: axis.xAxisIndex }, x);
    return Number.isFinite(t) ? gapAt(t, regions) : null;
  },
};
