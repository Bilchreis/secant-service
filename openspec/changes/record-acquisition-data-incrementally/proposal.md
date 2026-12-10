# Proposal

## Why

`record-acquisition-data` fetches a cycle's data once, with `get_data`, after the controller leaves BUSY. It listed incremental fetching and fetching while BUSY as out of scope, and its design names the gaps this leaves (#239):
- Nothing of a running acquisition is in the database until it ends.
- After a disconnect while BUSY, the recorder can't tell whether the node still holds the same acquisition or another client's `go` has replaced it.
- `prepare` during a run ends the node's acquisition (BUSY → PREPARING → PREPARED) without passing IDLE, so the cycle stays open.

nodebook SEC nodes now offer `_get_data_since(start)` on `_BufferedAcquisitionChannel`s. It returns the samples from `start` on (at most `_max_chunk`, as a SECoP `matrix`), with the acquisition's id, `total` and `complete`.

## What Changes

- **Detection:** a controller whose recordable channels all have `_get_data_since` (interface class `_BufferedAcquisitionChannel`, an `int` argument, a struct result with a `matrix` `data` member) is fetched incrementally. Other controllers keep the fetch at cycle end.
- **Polling:** while such a cycle is open, and once it has ended, the recorder polls each channel every 2 s, following the node's client loop: it fetches again at once while a reply was cut at `_max_chunk`, and ignores late replies.
- **Storage:** each reply is appended to a new table `acquisition_channel_chunks`. When the cycle is finalised, the chunks of each channel are joined into its `acquisition_channel_data` row and deleted.
- **Cycle identity:** the cycle stores the node's `acquisition` id. A different id ends the cycle with the samples fetched so far, marked incomplete; an open cycle's controller then gets a cycle for the new acquisition.
- **End of cycle:** a cycle is finalised when every channel reports `complete` and has given its last sample. An open cycle whose node is complete while the controller is not BUSY (prepare during a run) ends at the current status.
- **Progress:** the open cycle's `sample_count` grows with each poll and is broadcast as before, so the session page shows it.
- **Time origin:** `aligned_rows/3` counts `t` from the cycle's `acquisition` id when it has one.
- **Fixes in the shared code:**
  - `truncated` compares only the sample (last) dimension of a matrix with its `maxlen`, so array-sample channels are no longer always truncated.
  - All one-dimensional channels of a cycle are thinned with one stride, so thinned copies stay paired by index when their lengths differ.

### Out of scope

- A live plot of a running cycle's samples (the chunks are not read for plots).
- Recording an acquisition the recorder never saw start, beyond the one that replaced an open cycle.
- Backing off the poll interval while `total` does not grow.
- A separate UI marker for a missed tail: such a cycle is `complete: false`, shown as "incomplete".
- Channels of one controller that mix `_get_data_since` and plain `get_data`: such a controller is fetched at cycle end only.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `acquisition-recording`: "Fetch at cycle end" allows `_get_data_since` while BUSY; new requirements cover incremental fetching, cycle identity, the end of an incremental cycle, and the time origin. "Truncated and complete cycles" and "Thinned copy" change as above.

The capability is introduced by `record-acquisition-data`. That change is merged but not yet archived, so it must be archived first; this delta modifies its spec.
