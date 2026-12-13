# Tasks

## 1. Recording

- [x] 1.1 `Finaliser.store_and_finish/4`: join each channel's chunks as recorded, without cutting at the shortest channel; thin every one-dimensional channel with the cycle's common stride.
- [x] 1.2 `Common.summary/3` and `Incremental.apply_progress/2`: the sample count is the most samples any channel has (the last entry of a matrix's lengths).
- [x] 1.3 `Incremental.apply_progress/2`: record and announce the open cycle when any channel's position changed, not only the sample count.

## 2. Reading

- [x] 2.1 `AcquisitionData`: pair channels of a complete cycle only at equal lengths; cut channels of an incomplete finalised cycle at the shortest requested one, and only when their thinned copies share one stride.
- [x] 2.2 `AcquisitionData`: a complete cycle awaiting the finaliser, read from chunks, is not cut either.
- [x] 2.3 `AcquisitionData`: when the chunks are gone, read the finalised cycle again for its `complete`.

## 3. Checks

- [x] 3.1 Tests: a channel without samples next to full ones in the finaliser; unequal lengths at end of cycle; a 2-D matrix's sample count; an early-ended cycle keeping every channel's samples; a lagging channel announced; complete, incomplete and pending reads; thinned copies of different strides.
- [x] 3.2 Against the simulated potentiostat (nodebook with waveform channels): a CA shot is stored with all its samples and empty waveform channels; a run with a hold stores all samples.
