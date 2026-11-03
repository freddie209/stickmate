#ifndef STICKMATE_CANALYSIS_H
#define STICKMATE_CANALYSIS_H

#ifdef __cplusplus
extern "C" {
#endif

/// Result of analysing one track.
typedef struct {
    /// Constant BPM estimate, or 0 if none found.
    double bpm;
    /// Time (seconds) of the first beat in the fitted grid.
    double firstBeatSeconds;
    /// libkeyfinder key index 0–23 (A major = 0, A minor = 1, …), 24 = silence, -1 = failed.
    int keyIndex;
    /// Number of beats the tracker found (0 = BPM unreliable).
    int beatCount;
} sm_analysis_result;

/// Analyses mono float samples. Thread-safe; can be called on several tracks in parallel.
sm_analysis_result sm_analyse_mono(const float *samples, long sampleCount, int sampleRate);

/// Raw beat positions (seconds) found by the tracker. Writes at most `capacity` values and
/// returns how many beats there were in total. Used for tests and beat-grid fitting.
long sm_detect_beats(const float *samples, long sampleCount, int sampleRate, double *outBeats, long capacity);

#ifdef __cplusplus
}
#endif

#endif
