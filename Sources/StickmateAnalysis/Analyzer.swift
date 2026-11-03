import CAnalysis
import Foundation

/// BPM + key + beat grid for one track.
public struct AnalysisResult: Sendable, Equatable {
    public var bpm: Double?
    public var firstBeatSeconds: Double?
    /// libkeyfinder key index (0–23), nil if silent/failed.
    public var keyFinderIndex: Int?
}

/// Runs the bundled qm-dsp + libkeyfinder analysis on mono samples.
public enum Analyzer {
    public static func analyse(monoSamples: [Float], sampleRate: Int) -> AnalysisResult {
        let r = monoSamples.withUnsafeBufferPointer { buf in
            sm_analyse_mono(buf.baseAddress, buf.count, Int32(sampleRate))
        }
        let bpm: Double? = (r.bpm > 0 && r.beatCount >= 8) ? r.bpm : nil
        let key: Int? = (0..<24).contains(Int(r.keyIndex)) ? Int(r.keyIndex) : nil
        return AnalysisResult(bpm: bpm, firstBeatSeconds: bpm == nil ? nil : r.firstBeatSeconds, keyFinderIndex: key)
    }

    public static func beats(monoSamples: [Float], sampleRate: Int) -> [Double] {
        var out = [Double](repeating: 0, count: max(16, monoSamples.count / sampleRate * 4))
        let n = monoSamples.withUnsafeBufferPointer { buf in
            out.withUnsafeMutableBufferPointer { o in
                sm_detect_beats(buf.baseAddress, buf.count, Int32(sampleRate), o.baseAddress, o.count)
            }
        }
        return Array(out.prefix(min(n, out.count)))
    }
}
