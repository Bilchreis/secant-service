# Proposal

## Why

A SECoP AcquisitionChannel's `value` is only a reduced live preview of an acquisition; the
scientific record is what its optional `get_data` command returns. secant-service records every
`value` it sees but never calls `get_data`, so for acquisition nodes such as the nodebook
potentiostat it keeps the preview and loses the data. nodebook clears its buffers at the next
`go`, so data not fetched by then is gone.

## What Changes

- Detect acquisition controllers whose channels offer a `get_data` command returning a `matrix`
  or a numeric `ArrayOf` (double or int members). nodebook returns `ArrayOf` until frappy
  implements `matrix`; both are first-class. frappy 0.20.8 exports the command as
  `_get_data`, which counts as `get_data`.
- Track acquisition **cycles** per controller from its recorded `status` readings: a cycle opens
  when the status enters BUSY (except the Preparing sub-state) and ends when it leaves BUSY for
  any state other than Prepared. A `hold` (status PREPARED) therefore does not end a cycle; a
  later `go` continues it.
- At the end of each cycle, call `get_data` once on every qualifying channel and store the
  result. The service always does this by itself, for every node that qualifies. There is no
  per-node setting. After a reconnect, or after the services restart, a cycle that ended but
  was not fetched gets one catch-up fetch, as long as the controller is not BUSY again.
  Sessions opened from the database are never fetched.
- Store cycles and their data outside the readings hypertable, in two new tables:
  `acquisition_cycles` (session, controller, start and end, end status, sample count, flags
  for truncated and complete) and `acquisition_channel_data` (one row per channel per cycle:
  datainfo snapshot, element type, lengths, unit, and the data as `bytea`, plus a thinned copy
  of about 20 000 points for plots).
- Normalise `ArrayOf` results to `"<f8"`/`"<i8"` little-endian blobs on arrival, so the switch
  to `matrix` needs no migration.
- Mark a cycle **truncated** when a channel's length reached its `maxlen` (the node may have
  dropped its oldest samples), and **complete** when every qualifying channel was stored.
- Pair channels of one controller by index when they are 1-D and equally long in the cycle,
  and provide a reader that returns aligned rows `[[t_us, v1 … vn], …]`, the shape of
  `SecantService.PlotDB.XY.aligned/2`, with `t = cycle start + t channel value`.
- Session page (`/browse/node/:uuid`): list the session's acquisition cycles. Sessions'
  disk size includes their acquisition data.
- Fetch through secant_client's existing `execute_command/4` and its 5 s command timeout. A
  `get_data` that times out on every attempt leaves that channel out and the cycle incomplete.
  The reply time for a full buffer is measured first; it decides whether a per-request timeout
  in secant_client is needed as a follow-up.

## Out of scope

- Incremental or chunked fetching during a cycle (needs a SECoP RFC for an offset argument;
  `roi` must not be used for it, since it also changes what `value` reduces over).
- Periodic re-fetches while BUSY. One fetch per cycle is accepted until incremental fetching
  exists.
- A per-node on/off setting for fetching.
- Export of cycle data (NeXus or files) and any download UI.
- Plotting cycle data, and the integration with the x–y widget (change `add-xy-plot-widget`).
  Only the reader shape is kept compatible.
- Alignment by shared matrix dimension names, and thinning of N-dimensional matrices.
- `scaled` element types, `binning`/`axes` of RFC 106, and matrix `compression`.
- Changes to nodebook or frappy. A nodebook follow-up should declare each channel's
  `max_points` as the `maxlen` of its `get_data` result. Until then, nodebook cycles that
  dropped samples are not marked truncated.
- Changes to secant_client. A per-request command timeout is deferred until the `get_data`
  reply time for a full buffer has been measured.

## Capabilities

### New Capabilities
- `acquisition-recording`: detecting acquisition channels with `get_data`, tracking cycles
  from controller status, fetching and storing the full data with its metadata, truncation
  and completeness, and reading channels back aligned by index.
- `acquisition-cycle-browser`: listing a session's recorded acquisition cycles in the data
  browser.

### Modified Capabilities
<!-- none: no existing spec covers recording or the data browser -->

## Impact

- New Ash resources in `SecantService.SecNodes`: `AcquisitionCycle` and
  `AcquisitionChannelData`, with a migration that adds two plain tables. The readings
  hypertable is unchanged.
- New per-session process `SecantService.AcquisitionRecorder`, a child of
  `SecantService.NodeServices`. Builds on `SecantService.Acquisition` (detection) and the
  `NodeValues`/pubsub value updates.
- New module for decoding and normalising `get_data` results (`matrix` and `ArrayOf`), next to
  `SecantService.NodeControl.validate_matrix/2`.
- `SecNode.disk_size_bytes` adds the acquisition data size.
- `NodeBrowserLive.Index`: cycles section.
- No dependency changes. secant_client's 5 s command timeout limits how large a buffer can
  be fetched.
- Node load: one `get_data` per channel per cycle. A full nodebook buffer (1 000 000 points)
  is roughly 20 MB of JSON per channel on the node's connection.
