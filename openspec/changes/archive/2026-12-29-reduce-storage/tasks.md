# Tasks

## 1. Readings and qualifiers (first pull request)

- [x] 1.1 Make `parameter_id` part of `Reading`'s primary key, drop the custom index, change the columnstore policy to 2 hours, checked hourly, and hand-edit the generated migration to swap the key in place. Verify that `mix ash.codegen --check` passes and that `readings_hypertable_test` finds the key `(parameter_id, timestamp, id)`, no other index, and the policy's settings
- [x] 1.2 Verify the migration up, down and up again on a database with compressed chunks, continuous aggregates and readings sharing a timestamp: row counts and values are unchanged
- [x] 1.3 Store NULL for no qualifiers, wrap NULs under `$json`, and read NULL and `{}` back as empty. Verify with `reading_storage_test`: `e` as number and struct, custom qualifiers of every JSON type, an unknown name, a NUL in a name and in a value, and `_json`, `$json` and `__struct__` sent by the node, as string and as atom keys, `__struct__` also with null and true (only then does Elixir take the map for a struct)
- [x] 1.4 Include the qualifiers in the repeat check and in the buffer weight of `NodeDBWriter`. Verify with `node_db_writer_test`: changed `e` at the same time and value is stored; a resend is not, also after a restart of the writer, with a wrapped qualifier, and when the stored row has `{}`. Write a full buffer before dropping from it; verify that a reading larger than the buffer, and the one before it, are stored
- [x] 1.5 Carry recorded qualifiers into historical system views. Verify with a test that a past reading's `e` and custom qualifier are in the processed report and `t` is its timestamp
- [x] 1.6 Update the moduledocs of `Reading`, `Reading.Storage` and `NodeDBWriter`, and run `mix precommit`

## 2. Reading aggregates (second pull request)

- [x] 2.1 Limit element aggregates to a declared `maxlen` of 100 in the views and the member function, and answer `:not_aggregated` for states of longer arrays. Verify with `reading_aggregates_test` and `plot_db/aggregates_test`: maxlen 100 and 101, a short reading of a long array, the length of a long `double` array, unusable `maxlen` values (an array too) next to a healthy parameter, and the same for members. Fixtures that expect elements declare a `maxlen`
- [x] 2.2 Store the results as plain columns, in both tiers and in `PlotDB.Aggregates`. Verify that the existing expectations for ties, equal extremes, late readings, deletes and rollups still hold; only tests that read the old columns directly change
- [x] 2.3 Set the chunk intervals and compression policies of design decision 6. Extend the existing policy test, and verify with a test that compresses both tiers and refreshes a late reading into them
- [x] 2.4 Generate the migration and snapshot with `mix ash.codegen`, put the statements in order (drop the hourly views first) and verify it up, down and up again on a database with data
- [x] 2.5 Run `bench/history_plots.exs` before and after for the aggregates section, adapt its wide array and let it compress the hourly number view, and note size and query times in the pull request
- [x] 2.6 Update the "Aggregates" section of `Reading`'s moduledoc and run `mix precommit`

## 3. Acquisition channel data (third pull request)

- [x] 3.1 Add encoding and decoding of samples to `AcquisitionData.Decode`. Verify with tests that random and empty data (kept `raw`) and slowly changing data (`shuffle_zstd`) round-trip byte for byte at every element size
- [x] 3.2 Add the `encoding` column with its migration, encode in `AcquisitionRecorder.Common`, and leave `thin` out at stride 1. Verify that end-of-cycle and incremental recordings store encoded data and `byte_size` counts stored bytes, that storing a channel again with another encoding reads back right, and that `down` refuses while a row is encoded or a short channel has no thinned copy
- [x] 3.3 Read encoded, raw and older rows in `AcquisitionData`, in one query as before. Verify with tests for a short channel, a thinned channel, a full read, channels of different length, more than one dimension, and a row stored by the previous version
- [x] 3.4 Measure size and time on a real cycle of 4.2 million samples and note them in the pull request
- [x] 3.5 Update the moduledocs of `AcquisitionChannelData` and `Decode`, and run `mix precommit`
