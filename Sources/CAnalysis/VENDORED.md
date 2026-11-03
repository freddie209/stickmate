# Vendored analysis code

- `keyfinder/` — libkeyfinder (https://github.com/mixxxdj/libkeyfinder) at 941e517, GPL-3.0.
  Change: `fftadapter.cpp` uses kissfft instead of FFTW so no extra library is needed.
- `qm-dsp/` — Queen Mary DSP library (https://github.com/c4dm/qm-dsp) at e34a3cc, GPL-2.0-or-later.
  Only the files needed for onset detection + TempoTrackV2 are included (the same beat tracker Mixxx uses).
- `shim.cpp` — Stickmate's C bridge (GPL-3.0).
