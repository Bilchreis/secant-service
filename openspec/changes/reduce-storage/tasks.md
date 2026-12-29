# Tasks

## 1. Readings and qualifiers (first pull request)

- [ ] 1.1 Make `parameter_id` part of `Reading`'s primary key, drop the custom index, change the columnstore policy to 2 hours, checked hourly, and hand-edit the generated migration to swap the key in place. Verify that `mix ash.codegen --check` passes and that `readings_hypertable_test` finds the key `(parameter_id, timestamp, id)`, no other index, and the policy's settings
- [ ] 1.2 Verify the migration up, down and up again on a database with compressed chunks, continuous aggregates and readings sharing a timestamp: row counts and values are unchanged
- [ ] 1.3 Store NULL for no qualifiers, wrap NULs under `$json`, and read NULL and `{}` back as empty. Verify with `reading_storage_test`: `e` as number and struct, custom qualifiers of every JSON type, an unknown name, a NUL in a name and in a value, `_json` and `$json` sent by the node
- [ ] 1.4 Include the qualifiers in the repeat check and in the buffer weight of `NodeDBWriter`. Verify with `node_db_writer_test`: changed `e` at the same time and value is stored, a resend is not, also after a restart of the writer
- [ ] 1.5 Carry recorded qualifiers into historical system views. Verify with a test that a past reading's `e` and custom qualifier are in the processed report and `t` is its timestamp
- [ ] 1.6 Update the moduledocs of `Reading`, `Reading.Storage` and `NodeDBWriter`, and run `mix precommit`

## 2. Reading aggregates (second pull request)

- [ ] 2.1 Limit element aggregates to a declared `maxlen` of 100 in the views and the member function, and answer `:not_aggregated` for states of longer arrays. Verify with `reading_aggregates_test`: maxlen 100, 101 and 3600, a short reading of a long array, a missing and a non-numeric `maxlen` next to a healthy parameter, and the same for members
- [ ] 2.2 Store the results as plain columns, in both tiers and in `PlotDB.Aggregates`. Verify that the existing tests for ties, equal extremes, late readings, deletes and rollups pass unchanged
- [ ] 2.3 Set the chunk intervals and compression policies of design decision 6. Verify with a test that reads them back for every view, and one that compresses the views and refreshes a late reading into them
- [ ] 2.4 Write the migration (drop the hourly views first) and verify it up, down and up again on a database with data
- [ ] 2.5 Run `bench/history_plots.exs` before and after for the aggregates section, adapt its wide array, and note size and query times in the pull request
- [ ] 2.6 Update the "Aggregates" section of `Reading`'s moduledoc and run `mix precommit`

## 3. Acquisition channel data (third pull request)

- [ ] 3.1 Add encoding and decoding of samples to `AcquisitionData.Decode`. Verify with tests that every element size, both byte orders, NaN payloads, empty and incompressible data round-trip byte for byte
- [ ] 3.2 Add the `encoding` column with its migration, encode in `AcquisitionRecorder.Common`, and leave `thin` out at stride 1. Verify that end-of-cycle and incremental recordings store encoded data and `byte_size` counts stored bytes, and that `down` refuses while encoded rows exist
- [ ] 3.3 Read encoded, raw and older rows in `AcquisitionData`, in one query as before. Verify with tests for a short channel, a thinned channel, a full read, channels of different length, more than one dimension, and a row stored by the previous version
- [ ] 3.4 Measure size and time on a real cycle of 4.2 million samples and note them in the pull request
- [ ] 3.5 Update the moduledocs of `AcquisitionChannelData` and `Decode`, and run `mix precommit`
