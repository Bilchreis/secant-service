import * as echarts from "echarts";
import {
  ChartFlushDriver,
  ChartVisibilityObserver,
  escHtml,
  formatAxisNumber,
  isDarkTheme,
  readArrayMode,
  ThemeWatch,
} from "./common";
import { formatTime } from "../time.mjs";
import { indexTick, labelMap, labelOf } from "./labels.mjs";
import { HistoryWindow } from "./history_window";
import { Bands } from "./bands";
import { Arrays } from "./arrays";
import { ArrayLatest } from "./array_latest";
import { Live } from "./live";
import { Setpoints } from "./setpoints";
import { Gaps, regionPatches, regionSeries, seriesSymbols, stackedSeries, timeAxes } from "./gaps.mjs";
import { keepRanges, scopeVisualMap, sliderGrids, stretchGrids } from "./layout.mjs";
import { Cursor } from "./cursor.mjs";
import { CHART_PALETTE, paletteColor } from "./palette.mjs";
import { SessionIntervalPlot } from "./interval.mjs";
import { Readout } from "./readout";
import { ActivityStrip } from "./activity.mjs";

export const EChartsChart = {
  ...HistoryWindow,
  ...Bands,
  ...Arrays,
  ...ArrayLatest,
  ...Live,
  ...Setpoints,
  ...Gaps,
  ...ActivityStrip,
  ...Readout,
  ...Cursor,
  ...SessionIntervalPlot,

  mounted() {
    this._seriesData = {};
    this._rangeButtons = null;
    this._activeButton = null;
    this._pendingOption = null;
    this._arrayLen = null;
    this._arrayUnit = null;
    this._arrayName = null;
    this._arrayLatest = null;
    this._arrayMode = readArrayMode();
    this._heatCache = {};
    this._visualMapMin = null;
    this._visualMapMax = null;
    this._xAxisCount = 1;
    this._dataDirty = false;
    this._isVisible = true;

    ChartFlushDriver.register(this);
    ChartVisibilityObserver.observe(this.el, this);

    // Register handlers immediately — server may push data before rAF fires
    this.handleEvent(`echarts-data-${this.el.id}`, ({ option }) => {
      const { _rangeButtons, _activeButton, _arrayLen, _arrayUnit, _arrayName, _arrayLatest, _arrayTimes, _windowFetch, _envelope, _envelopes, _gaps, _activity, ...echartsOption } = option;
      this._resetGaps(_gaps);
      this._resetActivity(_activity);
      this._windowFetch = !!_windowFetch;
      this._resolution = _windowFetch || null;
      this._overview = null;
      this._detail = null;
      this._windowReq = 0;
      this._detailState = null;
      clearTimeout(this._windowTimer);
      this._envMeta = _envelope || null;
      this._overviewEnvelope = !!(_envelope && _envelope.on);
      this._overviewEnvelopes = this._envelopesBySeries(_envelopes);
      this._envGen = 0;
      this._reloadPending = false;
      this._bandCache = null;
      this._rangeButtons = _rangeButtons || null;
      this._activeButton = _activeButton != null ? _activeButton : null;
      this._arrayLen = _arrayLen != null ? _arrayLen : null;
      this._arrayUnit = _arrayUnit || null;
      this._arrayName = _arrayName || null;
      this._arrayLatest = _arrayLatest || null;
      this._arrayTimes = Array.isArray(_arrayTimes) ? _arrayTimes : null;
      this._scrubIndex = null; // null = follow the latest reading
      this._wantT = null;
      // a request for a system view's cursor belongs to the chart replaced
      if (this._releaseCursorReading) this._releaseCursorReading();
      this._beforeFirst = false;
      // the starting reading may not be in the database yet either: cache it
      // like a live one so "latest" on the slider finds it
      this._liveReadings = new Map();
      if (_arrayLatest && _arrayLatest.t != null) {
        const { unit: _u, ...info } = _arrayLatest;
        this._liveReadings.set(_arrayLatest.t, { ...info, data: (echartsOption.series?.[0]?.data) || [] });
      }

      this._seriesData = {};
      this._visualMapMin = null;
      this._visualMapMax = null;
      this._xAxisCount = Array.isArray(echartsOption.xAxis) ? echartsOption.xAxis.length : 1;
      // a custom plot on panels (grids placed by top and height)
      this._panelsPlot = !!echartsOption._panels;
      (echartsOption.series || []).forEach((s, i) => {
        this._seriesData[i] = s.data || [];
      });
      if (this._windowFetch) this._overview = { ...this._seriesData };
      // live plots: the time from which the buffers hold every reading
      // (the range shown at load, or all of them)
      const xAxis0 = Array.isArray(echartsOption.xAxis) ? echartsOption.xAxis[0] : echartsOption.xAxis;
      this._coveredFrom = xAxis0 && xAxis0.min != null ? xAxis0.min : -Infinity;
      // ... and from which those readings are not thinned out (a wider range
      // can come back thinned, see `fetch-chart-range`)
      this._rawFrom = this._coveredFrom;
      // a new chart: its time range slider starts closed
      const sliderBtn = document.getElementById(`rangeslider-btn-${this.el.id}`);
      if (sliderBtn) this.js().setAttribute(sliderBtn, "aria-pressed", "false");
      // Seed min/max from initial data and bake into the option (visualMap present = heatmap)
      if (echartsOption.visualMap && this._arrayLen != null) {
        this._trackHeatRange(this._seriesData[0] || []);
        if (this._visualMapMin !== null) {
          const vMax = this._visualMapMax === this._visualMapMin ? this._visualMapMax + 1 : this._visualMapMax;
          if (Array.isArray(echartsOption.visualMap)) {
            echartsOption.visualMap = echartsOption.visualMap.map((vm, i) =>
              i === 0 ? { ...vm, min: this._visualMapMin, max: vMax } : vm
            );
          } else {
            echartsOption.visualMap = { ...echartsOption.visualMap, min: this._visualMapMin, max: vMax };
          }
        }
      }

      if (this._chart) {
        this._applyInitialOption(echartsOption);
      } else {
        this._pendingOption = echartsOption;
      }
    });

    this._listenArrayLatest();
    this._listenLive();
    this._listenWindow();
    this._listenGaps();
    this._listenActivity();
    this._listenCursor();
    this._listenInterval();

    this._toggleRangeslider = (e) => {
      if (e.target.dataset.chartId !== this.el.id || !this._chart) return;
      this._setSlider(!this._hasSlider());
    };
    document.addEventListener("toggle-rangeslider", this._toggleRangeslider);

    this._onCloseModal = () => {
      if (this.el.closest("dialog")) {
        this._disposeChart();
      }
    };
    window.addEventListener("myapp:close-modal", this._onCloseModal);

    // Defer echarts.init until after paint so clientWidth/clientHeight are non-zero
    this._onThemeChange = () => this._rebuild({ reinit: true });
    ThemeWatch.add(this._onThemeChange);

    requestAnimationFrame(() => {
      if (!this.el) return;
      this._sized = this.el.clientWidth > 0;
      this._chart = this._initChart();

      this._resizeObserver = new ResizeObserver(() => {
        // out of sight (a page of a system view): it stays as it was drawn
        if (!this._chart || !this.el.clientWidth) return;
        this._chart.resize();
        if (!this._sized || (this._placed() && this._drawnHeight !== this.el.clientHeight)) {
          // it was drawn out of sight, and laid out for no width, or for
          // another height
          this._rebuild();
        }
        // the strip's marks are sized in pixels (./activity.mjs)
        this._refreshActivity();
      });
      this._resizeObserver.observe(this.el);

      // Apply option that arrived before the chart was ready
      if (this._pendingOption) {
        this._applyInitialOption(this._pendingOption);
        this._pendingOption = null;
      } else {
        // Normal path: request data now that chart is initialized
        this.pushEventTo(this.el, "request-chart-data", { id: this.el.id });
      }
    });
  },

  _initChart() {
    const chart = echarts.init(this.el, isDarkTheme() ? "dark" : null, { renderer: "canvas" });
    // zooming and panning (wheel, drag, box zoom, slider) and the reset tool;
    // in a system view also the width that follows its cursor (./cursor.mjs)
    const moved = () => {
      this._noteZoom();
      // the history view's session bar follows (./interval.mjs)
      this._noteInterval();
      this._onWindowMoved();
      // the strip's marks at the new zoom, and its detail (./activity.mjs;
      // after the event: ECharts takes no setOption while it dispatches)
      queueMicrotask(() => this._refreshActivity());
      if (!this._windowFetch) this._scheduleActivityFetch();
    };
    chart.on("datazoom", moved);
    chart.on("restore", () => {
      moved();
      // the reset tool restores the option as drawn, with the cursor of then
      this._restoreCursor();
    });
    return chart;
  },

  // The data of every drawn series, plus whether a line is sampled: not
  // while it shows bucket means (each one counts), as today otherwise.
  _seriesPatch() {
    const data = this._chartSeriesData();
    if (!this._envActive()) return this._withRegions(data.map((d, j) => this._dataPatch(d, j)));
    const map = this._seriesMap || [];
    return this._withRegions(
      data.map((d, j) => {
        const m = map[j];
        if (!m || m.band || !this._bandParent(m)) return this._dataPatch(d, j);
        return { ...this._dataPatch(d, j), sampling: this._sampling(d, this._hasBand(m.src)) };
      }),
    );
  },

  // A series patch with the gap regions' and the activity strip's patches
  // after it (by id), one per time axis
  _withRegions(patches) {
    const regions = this._gapsOn ? regionPatches(this._xAxisCount, this._gapRegions()) : [];
    return [...patches, ...regions, ...this._activityPatches()];
  },

  // The series that draw the gap regions, one per time axis (./gaps.mjs)
  _regionSeries(option) {
    const css = getComputedStyle(document.documentElement);
    const muted = css.getPropertyValue("--sc-muted").trim() || "#888";
    const fill = { color: muted, opacity: isDarkTheme() ? 0.12 : 0.08 };
    const edge = { color: muted, opacity: 0.6, width: 1, type: "dashed" };
    // the same in every state: a blurred series' marks would fade
    const area = { itemStyle: fill, emphasis: { itemStyle: fill }, blur: { itemStyle: fill } };
    const line = { lineStyle: edge, emphasis: { lineStyle: edge }, blur: { lineStyle: edge } };
    return regionSeries(option, this._gapRegions(), { area, line });
  },

  // exactly one reading with a value (a gap in an array is a null)
  _lone(data) {
    let n = 0;
    for (const p of data) {
      if (p != null && (!Array.isArray(p) || p[1] != null) && ++n > 1) return false;
    }
    return n === 1;
  },

  // The new data of drawn series `j`. Lines show no marker on their
  // readings, so a lone reading gets one, or it would not show at all
  // (array lines have no symbol, not even on hover: it gets one, and gets
  // its own back with the next reading).
  _dataPatch(data, j) {
    // a line with breaks is not sampled, and marks lone readings (./gaps.mjs)
    const gapPatch = this._gapPatch(data, j);
    if (gapPatch) return gapPatch;
    return this._dataPatchOf(data, this._symbols ? this._symbols[j] : undefined);
  },

  _dataPatchOf(data, symbol) {
    if (symbol === null) return { data };
    if (this._lone(data)) return { data, showSymbol: true, symbol: "circle" };
    return symbol ? { data, showSymbol: false, symbol } : { data, showSymbol: false };
  },

  // --- Rebuilding -----------------------------------------------------------

  // Draws the chart from scratch: on a new plot, when bands appear or go,
  // the array grew, Heatmap/Lines switched, or the theme changed (`reinit`:
  // a new ECharts instance in the new theme). Unless `fresh`, the view
  // stays: zoom, the legend's hidden series, the part of a colour scale and
  // an open time range slider.
  _rebuild({ reinit = false, fresh = false } = {}) {
    if (!this._chart || !this._lastOption) return;
    // out of sight it is laid out for no width: again once it has one
    this._sized = this.el.clientWidth > 0;
    const current = fresh ? {} : this._chart.getOption() || {};
    const shown = !fresh && this._windowFetch ? this._visibleWindow() : null;
    // a live chart has all of its data: the part of it on screen
    const part = !this._windowFetch && (current.dataZoom || [])[0];
    // a system view's plot spans its session, not only its readings
    // (in the history view too, ./interval.mjs)
    const full = (this._cursorOn() && this._cursorBounds()) || this._intervalBounds() || this._overviewExtent();
    const legend = (current.legend || [])[0];
    const selected = legend && legend.selected;
    const slider = (current.dataZoom || []).some((dz) => dz && dz.type === "slider");

    if (reinit) {
      this._chart.dispose();
      this._chart = this._initChart();
      this._heatTipBound = false;
    }
    this._heatCache = {};
    let option = this._themed(this._composeOption(this._lastOption));
    if (selected && option.legend && !Array.isArray(option.legend)) {
      option = { ...option, legend: { ...option.legend, selected } };
    }
    if (option.visualMap) option = { ...option, visualMap: keepRanges(option.visualMap, current.visualMap) };
    this._chart.setOption(option, { notMerge: true });
    // each drawn line's own marker, for _dataPatch, and which are stacked
    // areas (./gaps.mjs)
    this._symbols = seriesSymbols(option.series);
    this._stacked = stackedSeries(option.series);
    if (slider) this._setSlider(true);
    if (shown && full && (shown[0] > full[0] || shown[1] < full[1])) {
      // the same window again: nothing for the session bar to hear of
      this._ownInterval(() =>
        this._chart.dispatchAction({ type: "dataZoom", startValue: shown[0], endValue: shown[1] }),
      );
    }
    if (part && (part.start > 0 || part.end < 100)) {
      this._ownInterval(() =>
        this._chart.dispatchAction({ type: "dataZoom", start: part.start, end: part.end }),
      );
    }
    this._bindHeatTooltip();
    // the buffers as they are now (the option holds the data of the load),
    // with a heatmap's index axis and colour scale to match
    const patch = { series: this._seriesPatch() };
    if (this._isArrayPlot() && this._arrayMode !== "lines") Object.assign(patch, this._heatPatch());
    this._chart.setOption(patch);
    this._renderArrayModeButtons();
    this._renderEnvelopeToggle();
    this._renderResolution();
    this._renderEmpty();
    // a live chart's time window is where the next flush puts it
    this._dataDirty = true;
    this._flushBuffer();
  },

  _hasSlider() {
    return (((this._chart && this._chart.getOption()) || {}).dataZoom || []).some((dz) => dz && dz.type === "slider");
  },

  // Opens or closes the time range slider under the (last) time axis.
  _setSlider(on) {
    this._sliderOpen = on;
    // all time axes of a multi-grid (struct) plot move together
    const axes = this._xAxisCount > 1 ? [...Array(this._xAxisCount).keys()] : 0;
    const current = this._chart.getOption();
    const zooms = (current.dataZoom || [])
      .filter((dz) => dz && dz.type !== "slider")
      .map((dz) => ({ type: dz.type, xAxisIndex: axes, filterMode: dz.filterMode }));
    const filterMode = zooms.length ? zooms[0].filterMode : undefined;
    const update = {
      dataZoom: on ? [...zooms, { type: "slider", xAxisIndex: axes, bottom: 8, filterMode }] : zooms,
    };
    // make room below the time axis so the slider doesn't cover its labels:
    // a custom plot's panels (placed by top and height, one or several) all
    // move up (./layout.mjs), and back; a struct plot's titles and colour
    // scales sit by their grids, which stay
    if (this._panelsPlot) {
      if (on) {
        const grids = current.grid || [];
        const squeezed = sliderGrids(grids, this._chart.getHeight(), 40);
        if (squeezed) {
          this._sliderSaved = grids.map((g) => ({ top: g.top, height: g.height }));
          update.grid = squeezed.map((g) => ({ top: g.top, height: g.height }));
        }
      } else if (this._sliderSaved) {
        update.grid = this._sliderSaved;
        this._sliderSaved = null;
      }
    } else if (this._xAxisCount === 1) {
      const grid = (current.grid || [])[0] || {};
      if (on && this._gridBottom == null) this._gridBottom = typeof grid.bottom === "number" ? grid.bottom : 40;
      update.grid = { bottom: on ? this._gridBottom + 40 : (this._gridBottom ?? 40) };
      if (!on) this._gridBottom = null;
    }
    this._chart.setOption(update, { replaceMerge: ["dataZoom"] });
  },

  // "No readings" over a chart with nothing to draw yet.
  _renderEmpty() {
    const empty =
      !this._arrayLatest && Object.values(this._seriesData).every((d) => !d || d.length === 0);
    if (!empty) {
      if (this._emptyNote) this._emptyNote.style.display = "none";
      return;
    }
    if (!this._emptyNote || !this._emptyNote.isConnected) {
      this._emptyNote = document.createElement("div");
      this._emptyNote.className =
        "pointer-events-none absolute inset-0 flex items-center justify-center text-xs text-muted";
      this.el.style.position = this.el.style.position || "relative";
      this.el.appendChild(this._emptyNote);
    }
    this._emptyNote.textContent = this._rangeButtons ? "No readings in this range yet" : "No readings recorded";
    this._emptyNote.style.display = "";
  },

  // Page colours on top of the server-built option: transparent background,
  // theme text colour and the accent palette.
  _themed(option) {
    // time axes: drop labels that would overlap in narrow panels
    const fixAxis = (ax) =>
      ax && ax.type === "time"
        ? { ...ax, axisLabel: { hideOverlap: true, ...(ax.axisLabel || {}) } }
        : ax;
    // axis text, axis lines and grid lines in the page's muted and line colours
    const css = getComputedStyle(document.documentElement);
    const muted = css.getPropertyValue("--sc-muted").trim() || undefined;
    const line = css.getPropertyValue("--sc-line").trim() || undefined;
    const tint = (ax) =>
      ax && {
        ...ax,
        axisLabel: { color: muted, ...(ax.axisLabel || {}) },
        nameTextStyle: { color: muted, ...(ax.nameTextStyle || {}) },
        axisLine: { ...(ax.axisLine || {}), lineStyle: { color: line, ...((ax.axisLine || {}).lineStyle || {}) } },
        splitLine: { ...(ax.splitLine || {}), lineStyle: { color: line, ...((ax.splitLine || {}).lineStyle || {}) } },
      };
    const mapAxes = (a, f) => (Array.isArray(a) ? a.map(f) : f(a));
    const xAxis = mapAxes(option.xAxis, (ax) => tint(fixAxis(ax)));
    // array index axes: whole-number labels only (the axis runs -0.5 … n-0.5)
    const heatAxes = new Set(
      (option.series || []).filter((s) => s && s._arrayHeat).map((s) => s.yAxisIndex || 0),
    );
    // a system plot's labelled index (canvas text: the raw label)
    const indexLabels = option._indexLabels;
    const intLabels = (ax, i) =>
      heatAxes.has(i || 0)
        ? { ...ax, axisLabel: { ...(ax.axisLabel || {}), formatter: (v) => indexTick(indexLabels, v) } }
        : ax;
    const yAxis = Array.isArray(option.yAxis)
      ? option.yAxis.map((ax, i) => tint(intLabels(ax, i)))
      : option.yAxis && tint(intLabels(option.yAxis, 0));
    const inactive = isDarkTheme() ? "#6b6b70" : "#93a4af";
    const live = Array.isArray(this._rangeButtons);
    this._targetIdx = new Set();
    const series = (option.series || []).map((s, i) => {
      if (s && s._enumBand) return this._enumBand(s, live);
      if (s && s._arrayHeat) return this._arrayHeat(s, live, i);
      if (s && s._paletteSlot != null) s = { ...s, itemStyle: { color: paletteColor(s._paletteSlot) } };
      // a held line (a setpoint) runs to the end; a target is also muted
      if (s && (s._held || s._target)) {
        this._targetIdx.add(String(s._src != null ? s._src : i));
        const color = s._target && muted ? { lineStyle: { ...(s.lineStyle || {}), color: muted }, itemStyle: { ...(s.itemStyle || {}), color: muted } } : {};
        return { ...s, ...color, data: this._heldTarget(s.data || [], option.series) };
      }
      return s;
    });
    // a system plot's display labels (e.g. gas names): the legend shows
    // them (canvas text: raw), and tooltips escape them. Series keep their
    // names, so updates and hidden lines stay with the right line.
    this._labels = labelMap(option.series);
    const labelled = (l) => (this._labels ? { formatter: (name) => labelOf(this._labels, name), ...l } : l);
    const legend = mapAxes(
      option.legend,
      (l) => l && labelled({ inactiveColor: inactive, ...l, textStyle: { color: muted, ...(l.textStyle || {}) } }),
    );
    const tooltip =
      this._labels && option.tooltip && !option.tooltip.formatter
        ? { ...option.tooltip, formatter: (ps) => this._labelTooltip(ps) }
        : option.tooltip;
    // colour scale labels for array heatmaps
    const visualMap =
      heatAxes.size > 0 && option.visualMap
        ? mapAxes(option.visualMap, (vm) => vm && { formatter: formatAxisNumber, ...vm })
        : option.visualMap;
    return {
      color: CHART_PALETTE,
      ...option,
      ...(visualMap ? { visualMap } : {}),
      ...(xAxis ? { xAxis } : {}),
      ...(yAxis ? { yAxis } : {}),
      ...(legend ? { legend } : {}),
      ...(tooltip ? { tooltip } : {}),
      series,
      // no tweening: on every update the points would slide into place
      animation: false,
      backgroundColor: "transparent",
      textStyle: { fontFamily: "JetBrains Mono, ui-monospace, monospace", color: muted, ...(option.textStyle || {}) },
    };
  },

  // Axis tooltip of a number plot with display labels: each line once, by
  // its label (escaped: it comes from a reading).
  _labelTooltip(ps) {
    if (!ps || ps.length === 0) return "";
    const t = ps[0].value && ps[0].value[0];
    const seen = new Set();
    const rows = [];
    ps.forEach((p) => {
      if (p.seriesName == null || seen.has(p.seriesName) || !Array.isArray(p.value)) return;
      seen.add(p.seriesName);
      const v = p.value[1];
      // a stacked area's reading without a number there
      const text = v == null ? "—" : typeof v === "number" ? formatAxisNumber(v) : escHtml(String(v));
      rows.push(`<span style="color:${p.color}">●</span> ${escHtml(labelOf(this._labels, p.seriesName))} ${text}`);
    });
    return `<div>${escHtml(formatTime(t))}</div>${rows.join("<br>")}`;
  },

  // Enum states as continuous bands: each reading holds until the next one
  // (and, on live charts, until now). Colour comes from the point's itemStyle.
  _enumBand(series, live) {
    return {
      ...series,
      renderItem: (params, api) => {
        const i = params.dataIndexInside;
        const t0 = api.value(0);
        const y = api.value(1);
        const next = i + 1 < params.dataInsideLength ? api.value(0, i + 1) : live ? Date.now() : t0;
        const p0 = api.coord([t0, y]);
        const p1 = api.coord([next, y]);
        const band = api.size([0, 1])[1];
        const h = Math.max(6, Math.min(18, (band || 30) * 0.6));
        const rect = echarts.graphic.clipRectByRect(
          // +1 px overlap so neighbouring segments show no seam
          { x: p0[0], y: p0[1] - h / 2, width: Math.max(p1[0] - p0[0] + 1, 2), height: h },
          {
            x: params.coordSys.x,
            y: params.coordSys.y,
            width: params.coordSys.width,
            height: params.coordSys.height,
          },
        );
        return rect && { type: "rect", shape: rect, style: { fill: api.visual("color") } };
      },
    };
  },

  // The option to draw, with envelope bands where they are on, the gap
  // regions after every other series (./gaps.mjs), the acquisition activity
  // strip (./activity.mjs), and last a system view's time cursor
  // (./cursor.mjs).
  // Whether parts of the chart are placed in pixels (_stretched).
  _placed() {
    return this._panelsPlot || !!this._lastOption?.visualMap;
  },

  // The panels of a custom plot are placed for the height the server knows, and
  // a colour scale has one of its own: a system view may have made the chart
  // higher or lower.
  _stretched(option) {
    const height = (this._drawnHeight = this.el.clientHeight);
    const grid = this._panelsPlot && stretchGrids(option.grid, height);
    if (grid) return { ...option, grid };
    const scale = option.visualMap;
    // with its two labels; 140 px is ECharts' own
    if (height && height < 200 && scale && !Array.isArray(scale)) {
      return { ...option, visualMap: { ...scale, itemHeight: Math.min(scale.itemHeight ?? 140, Math.max(height - 70, 40)) } };
    }
    return option;
  },

  _composeOption(option) {
    const composed = this._withBands(this._composeBase(this._stretched(option)));
    // where the pointer finds a gap (./arrays.js) or the strip
    this._timeAxes = timeAxes(composed);
    if (!this._gapsOn && !this._activityOn) return this._withInterval(this._withCursor(composed));
    // the readout over a gap or the strip hides the axis tooltip by its class
    const visualMap = scopeVisualMap(composed.visualMap);
    const tooltip = composed.tooltip && { ...composed.tooltip, className: "sc-chart-tooltip" };
    return this._withInterval(this._withCursor({
      ...composed,
      ...(visualMap ? { visualMap } : {}),
      ...(tooltip ? { tooltip } : {}),
      series: [
        ...(composed.series || []),
        ...(this._gapsOn ? this._regionSeries(composed) : []),
        ...(this._activityOn ? this._activitySeries(composed) : []),
      ],
    }));
  },

  // The data of each drawn series, from the buffers: as buffered, or one
  // element of an array buffer (lines mode).
  // Also collects the gaps the plot shows, for their regions (./gaps.mjs).
  _chartSeriesData() {
    this._markBegin();
    // a heatmap's cells as drawn next; until then the readout finds none
    this._heatCache = {};
    const map = this._seriesMap;
    let out;
    if (!map) {
      out = Object.keys(this._seriesData).map((idx) => this._drawnData(idx));
    } else {
      const split = {};
      out = map.map(({ src, elem, band }) => {
        if (band) return this._bandData(src, band);
        if (elem == null) return this._drawnData(src);
        if (!split[src]) split[src] = this._splitArray(this._seriesData[src] || [], this._elementCount(src));
        // element lines break at gaps (./gaps.mjs)
        return this._elementLine(split[src][elem] || []);
      });
    }
    this._markEnd();
    return out;
  },

  _applyInitialOption(echartsOption) {
    this._lastOption = echartsOption;
    this._gridBottom = null;
    this._sliderOpen = false;
    this._sliderSaved = null;
    this._rebuild({ fresh: true });
    this._initCursor();
    this._initInterval();
    this._renderScrub();
    this._renderRangeButtons();
    // the browser's preference differs from the server's default
    if (this._envMeta && this._envFlag() !== this._overviewEnvelope) this._onEnvFlagChange();
  },

  _disposeChart() {
    if (this._chart) {
      this._chart.dispose();
      this._chart = null;
    }
  },

  // Timestamp of a buffered point, regardless of series data shape:
  // plain [ts, ...] arrays (line/scatter/heatmap) or enum's {value: [ts, y], ...} objects.
  _pointTs(point) {
    if (!point) return null;
    return Array.isArray(point) ? point[0] : (point.value ? point.value[0] : null);
  },

  _pointValue(point) {
    return Array.isArray(point) ? point[1] : point.value[1];
  },

  destroyed() {
    clearTimeout(this._windowTimer);
    clearTimeout(this._activityTimer);
    clearTimeout(this._cursorDeadline);
    ThemeWatch.remove(this._onThemeChange);
    ChartFlushDriver.unregister(this);
    ChartVisibilityObserver.unobserve(this.el);
    this._resizeObserver && this._resizeObserver.disconnect();
    document.removeEventListener("toggle-rangeslider", this._toggleRangeslider);
    window.removeEventListener("myapp:close-modal", this._onCloseModal);
    this._unlistenInterval();
    this._disposeChart();
  },
};
