# Proposal

## Why

The recorder assumed that every channel of an AcquisitionController gets one sample per record, and cut all channels of a cycle to the shortest one so that they stay aligned by index. That assumption doesn't hold. nodebook's potentiostat now has waveform channels (`waveform_index`, `waveform_potential`, `waveform_current`, `waveform_time`) that get a sample only for impedance points, and none during a CA. The cut then stored every channel of a CA, `t` and `potential` included, with 0 samples, and its acquisition plots showed nothing.

secant can't tell from a node's description which channels get a sample per record, so it must not assume that channels have the same number of samples.

## What Changes

- **Each channel keeps its samples.** Finalising a cycle joins every channel's samples as recorded, without cutting the others to the shortest.
- **The sample count is the most any channel has.** A cycle's sample count no longer requires equal lengths, so a cycle whose sparse channels are empty still counts as having data.
- **Pairing by index needs equal lengths in a complete cycle.** Reading rows of a complete cycle (finalised, or awaiting the finaliser) pairs channels only when their lengths match, and otherwise reports them as not aligned. Plotting `potential` over `t` is not affected by a shorter waveform channel.
- **Incomplete cycles are still cut when read.** Channels of an unfinished or incomplete cycle may lack their latest samples, so reads of them cut at the shortest requested channel, as the finaliser's cut did before. Thinned copies are cut only when all were thinned with one stride.
- **Progress of any channel is recorded.** A lagging channel catching up updates the open cycle and its plots, even when the sample count stays.

### Out of scope

- Pairing a sparse channel's samples with their records through an index channel such as `waveform_index`.
- Plotting multi-dimensional waveform channels.
