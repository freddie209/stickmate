// Stickmate analysis bridge: qm-dsp (beats/BPM, as used by Mixxx) + libkeyfinder (key).
// Licensed GPL-3.0 like the rest of Stickmate.

#include "CAnalysis.h"

#include "dsp/onsets/DetectionFunction.h"
#include "dsp/tempotracking/TempoTrackV2.h"
#include "keyfinder/keyfinder.h"

#include <algorithm>
#include <cmath>
#include <vector>

namespace {

int nextPowerOfTwo(int v) {
    int p = 1;
    while (p < v) p <<= 1;
    return p;
}

std::vector<double> detectBeats(const float *samples, long count, int sampleRate) {
    std::vector<double> beatsSec;
    if (count <= 0 || sampleRate <= 0) return beatsSec;

    // Same settings as Mixxx's Queen Mary beat analyser.
    const int stepSize = (int)std::lround(sampleRate * 0.01161);
    const int windowSize = nextPowerOfTwo(sampleRate / 50);

    DFConfig cfg;
    cfg.DFType = DF_COMPLEXSD;
    cfg.stepSize = stepSize;
    cfg.frameLength = windowSize;
    cfg.dbRise = 3;
    cfg.adaptiveWhitening = false;
    cfg.whiteningRelaxCoeff = -1;
    cfg.whiteningFloor = -1;
    DetectionFunction df(cfg);

    std::vector<double> frame(windowSize, 0.0);
    std::vector<double> results;
    results.reserve(count / stepSize + 1);
    // Frames centred like Mixxx: start with half a window of silence.
    for (long start = -windowSize / 2; start + windowSize / 2 < count; start += stepSize) {
        for (int i = 0; i < windowSize; i++) {
            long idx = start + i;
            frame[i] = (idx >= 0 && idx < count) ? samples[idx] : 0.0;
        }
        results.push_back(df.processTimeDomain(frame.data()));
    }

    int nonZero = (int)results.size();
    while (nonZero > 0 && results[nonZero - 1] <= 0.0) --nonZero;
    if (nonZero < 8) return beatsSec;

    std::vector<double> dfv, period, tempi, beats;
    for (int i = 2; i < nonZero; i++) { dfv.push_back(results[i]); period.push_back(0.0); }

    TempoTrackV2 tt((float)sampleRate, stepSize);
    tt.calculateBeatPeriod(dfv, period, tempi);
    tt.calculateBeats(dfv, period, beats);

    for (double b : beats) {
        // +2 for the skipped frames; each df value describes the centre of its frame.
        double frameIndex = b + 2;
        beatsSec.push_back(frameIndex * stepSize / (double)sampleRate);
    }
    return beatsSec;
}

/// Fits a constant tempo to the beat list. DJ music is almost always constant tempo,
/// so a straight line through the beats gives a much steadier BPM than averaging gaps.
void fitGrid(const std::vector<double> &beats, double &bpm, double &firstBeat) {
    bpm = 0; firstBeat = 0;
    if (beats.size() < 8) return;

    std::vector<double> gaps;
    for (size_t i = 1; i < beats.size(); i++) gaps.push_back(beats[i] - beats[i - 1]);
    std::vector<double> sorted = gaps;
    std::nth_element(sorted.begin(), sorted.begin() + sorted.size() / 2, sorted.end());
    double median = sorted[sorted.size() / 2];
    if (median <= 0) return;

    // Beat times are quantised to the analysis hop (~11.6 ms), so single gaps jitter between two
    // values. The mean of the "normal" gaps (within 15% of the median) is a far better estimate.
    double sum = 0; int count = 0;
    for (double g : gaps) if (std::fabs(g - median) < median * 0.15) { sum += g; count++; }
    double period = count > 0 ? sum / count : median;
    double origin = beats[0];

    // Least-squares fit of beat time = origin + n * period, using only beats that sit on the grid.
    // Two passes: the second uses the refined period, so beat numbering stays right on long tracks.
    for (int pass = 0; pass < 2; pass++) {
        double sumN = 0, sumT = 0, sumNN = 0, sumNT = 0; int used = 0;
        for (double t : beats) {
            double n = std::round((t - origin) / period);
            double predicted = origin + n * period;
            if (std::fabs(t - predicted) > period * 0.2) continue;
            sumN += n; sumT += t; sumNN += n * n; sumNT += n * t; used++;
        }
        if (used < 8) break;
        double denom = used * sumNN - sumN * sumN;
        if (denom == 0) break;
        double slope = (used * sumNT - sumN * sumT) / denom;
        double intercept = (sumT - slope * sumN) / used;
        if (slope <= 0 || std::fabs(slope - period) > period * 0.05) break;
        period = slope; origin = intercept;
    }

    bpm = 60.0 / period;
    // Fold into the usual DJ range.
    while (bpm < 78.0) { bpm *= 2.0; }
    while (bpm >= 180.0) { bpm /= 2.0; }
    // Snap: most produced tracks sit on a whole BPM; otherwise keep 0.01 precision (rekordbox style).
    double whole = std::round(bpm);
    if (std::fabs(bpm - whole) < 0.06) bpm = whole;
    else bpm = std::round(bpm * 100.0) / 100.0;

    double p = 60.0 / bpm;
    while (origin - p >= 0) origin -= p;
    while (origin < 0) origin += p;
    firstBeat = origin;
}

int detectKey(const float *samples, long count, int sampleRate) {
    try {
        KeyFinder::KeyFinder kf;
        KeyFinder::Workspace ws;
        const long chunk = (long)sampleRate * 10;
        for (long start = 0; start < count; start += chunk) {
            long n = std::min(chunk, count - start);
            KeyFinder::AudioData a;
            a.setFrameRate((unsigned)sampleRate);
            a.setChannels(1);
            a.addToSampleCount((unsigned)n);
            for (long i = 0; i < n; i++) a.setSample((unsigned)i, samples[start + i]);
            kf.progressiveChromagram(a, ws);
        }
        kf.finalChromagram(ws);
        return (int)kf.keyOfChromagram(ws);
    } catch (...) {
        return -1;
    }
}

} // namespace

extern "C" sm_analysis_result sm_analyse_mono(const float *samples, long sampleCount, int sampleRate) {
    sm_analysis_result r{0, 0, -1, 0};
    try {
        std::vector<double> beats = detectBeats(samples, sampleCount, sampleRate);
        r.beatCount = (int)beats.size();
        fitGrid(beats, r.bpm, r.firstBeatSeconds);
    } catch (...) {
        r.bpm = 0;
    }
    r.keyIndex = detectKey(samples, sampleCount, sampleRate);
    return r;
}

extern "C" long sm_detect_beats(const float *samples, long sampleCount, int sampleRate, double *outBeats, long capacity) {
    std::vector<double> beats;
    try { beats = detectBeats(samples, sampleCount, sampleRate); } catch (...) { return 0; }
    long n = std::min<long>(capacity, (long)beats.size());
    for (long i = 0; i < n; i++) outBeats[i] = beats[i];
    return (long)beats.size();
}
