# Proposal

## Why

A development database with 290 million readings takes 46 GB, and most of that is not readings (issue #114). It is data waiting days to be compressed, per-element summaries that nothing reads, and acquisition samples stored uncompressed. The service is not deployed in production yet, so the schema can still change cheaply.

Measured on that database (TimescaleDB 2.32.1):

| Where | Size | Why |
|---|---|---|
| `reading_numbers_1m` | 22 GB | 20 GB in one uncompressed chunk: it spans 10 days and is compressed 2 days after it ends. Of its rows, 81 % (0.2 % sample) are elements of arrays longer than 100, which no plot reads |
| `readings` | 20 GB | 17 GB in the three newest daily chunks, about 5 GB of it two indexes. The 34 compressed chunks take 3.7 GB |
| `reading_numbers_1h` | 1 GB | never compressed |
| `acquisition_channel_data` | 1.5 GB | samples stored uncompressed, and channels of up to 20 000 samples (58 % of them) stored twice |

The issue's first two options are done already: `inserted_at`/`updated_at` are gone and `t` is not stored again. Every one of the 290 million `qualifiers` is `{}`. But qualifiers other than `t` are not kept reliably: a custom qualifier named `_json` breaks reading the row back, a reading that differs from the last one only in its qualifiers is dropped, and the historical views ignore stored qualifiers.

## What Changes

- **Readings are compressed 2 hours after their day ends** instead of 24, checked every hour instead of every 12.
- **`readings` gets one index instead of two:** the primary key becomes `(parameter_id, timestamp, id)`, and the separate `(parameter_id, timestamp)` index goes.
- **Qualifiers:** `e` and every custom (`_`-prefixed) qualifier are recorded as sent and read back as sent, whatever their name or JSON type. A reading without any stores NULL. A reading that repeats the last one's time and value with other qualifiers is recorded. Historical system views show the recorded qualifiers.
- **The write buffer** now counts qualifiers. A full buffer is written at once; until now it dropped readings even while the database was reachable, e.g. when three waveforms of 350 000 points arrived within 10 s.
- **Reading aggregates:**
  - **BREAKING** (for the stored aggregates only): elements of arrays with a declared `maxlen` over 100 are no longer aggregated, only their length.
  - The results are stored as plain columns instead of `float8[]` keys.
  - The 1-minute views get 1-day chunks, compressed 6 hours after they end, and the 1-hour number view is compressed too.
- **Acquisition channel data** is stored byte-shuffled and zstd-compressed, losslessly. The thinned copy is left out when the cycle's stride is 1, as it would hold every sample.

### Out of scope

- **Dropping `id` from `readings`.** Two readings may share a timestamp, and `id` orders them in ten queries and in the aggregates. It takes about 8 % of the compressed readings on the development database.
- **A column of its own for `e`.** No node seen so far sends it, and compressed it was no smaller than in the JSON column.
- **Re-encoding acquisition data already stored.** Old rows stay readable as they are.
- **The disk size shown per parameter and session.** It adds up uncompressed row sizes and reads the whole history to do so; that needs its own change.
- **Qualifiers in the CSV and NeXus exports and in the history table.**
- **Recording the qualifiers of error reports.** Error reports are not recorded at all.
- **Retention:** nothing is deleted.

## Capabilities

### New Capabilities

- `reading-qualifiers`: which qualifiers are recorded with a reading, how they are read back, and when a repeated reading counts as new.

### Modified Capabilities

- `reading-aggregates`: arrays with a declared length over 100 only have their length aggregated.
- `acquisition-recording`: stored samples may be compressed as long as they read back identically, and the thinned copy is left out for short channels.
- `acquisition-data-plotting`: overview plots read the samples of channels that have no thinned copy because they are short.

## Impact

- **Database:** two migrations that change `readings` and its views in place, and one that adds a column to `acquisition_channel_data`. No recorded reading or sample is lost. The aggregates are dropped and rebuilt by their policies in the background.
- **Code:** `SecNodes.Reading` with its `Storage` and `AggregateViews`, `NodeDBWriter`, `PlotDB.Aggregates`, `AcquisitionData` and its `Decode`, `AcquisitionRecorder.Common`, `SystemView.History`.
- **Runtime:** acquisition data needs OTP 28 or newer for `:zstd`; the image and CI use 29.
- **Tools that read the database directly** must decode `acquisition_channel_data.data` according to its new `encoding` column.
