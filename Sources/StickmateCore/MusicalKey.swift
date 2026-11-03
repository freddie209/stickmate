import Foundation

/// A musical key, stored as Camelot number (1–12) + mode (A = minor, B = major).
public struct MusicalKey: Hashable, Codable, Sendable, CustomStringConvertible {
    public let number: Int      // 1...12
    public let isMajor: Bool    // B = major, A = minor

    public init?(camelotNumber: Int, isMajor: Bool) {
        guard (1...12).contains(camelotNumber) else { return nil }
        self.number = camelotNumber
        self.isMajor = isMajor
    }

    /// Camelot notation, e.g. "8A".
    public var camelot: String { "\(number)\(isMajor ? "B" : "A")" }
    public var description: String { camelot }

    // Index = Camelot number - 1.
    static let minorNames = ["G#m", "D#m", "A#m", "Fm", "Cm", "Gm", "Dm", "Am", "Em", "Bm", "F#m", "C#m"]
    static let majorNames = ["B", "F#", "C#", "G#", "D#", "A#", "F", "C", "G", "D", "A", "E"]
    // Flat spellings that rekordbox / Traktor commonly use.
    static let minorFlat = ["Abm", "Ebm", "Bbm", "Fm", "Cm", "Gm", "Dm", "Am", "Em", "Bm", "F#m", "Dbm"]
    static let majorFlat = ["B", "Gb", "Db", "Ab", "Eb", "Bb", "F", "C", "G", "D", "A", "E"]

    /// Standard musical name ("Am", "F#"), the form written to the TKEY tag (rekordbox reads it).
    public var musicalName: String {
        isMajor ? Self.majorNames[number - 1] : Self.minorNames[number - 1]
    }

    /// Parses "8A", "Am", "A minor", "Abm", "C#", "Db major", "Ebmin" …
    public init?(parsing raw: String) {
        let s = raw.trimmingCharacters(in: .whitespaces)
        if let m = s.range(of: #"^(\d{1,2})\s*([ABab])$"#, options: .regularExpression) {
            let str = String(s[m])
            let num = Int(str.dropLast().trimmingCharacters(in: .whitespaces)) ?? 0
            self.init(camelotNumber: num, isMajor: str.last!.uppercased() == "B")
            return
        }
        var lower = s.lowercased().replacingOccurrences(of: "♯", with: "#").replacingOccurrences(of: "♭", with: "b")
        lower = lower.replacingOccurrences(of: " ", with: "")
        var minor = false
        for suffix in ["minor", "min", "m"] where lower.hasSuffix(suffix) && lower.count > suffix.count {
            minor = true
            lower = String(lower.dropLast(suffix.count))
            break
        }
        for suffix in ["major", "maj"] where lower.hasSuffix(suffix) {
            lower = String(lower.dropLast(suffix.count))
            break
        }
        let names = (minor ? Self.minorNames : Self.majorNames).map { $0.lowercased().replacingOccurrences(of: "m", with: "") }
        let flats = (minor ? Self.minorFlat : Self.majorFlat).map { $0.lowercased().replacingOccurrences(of: "m", with: "") }
        if let i = names.firstIndex(of: lower) ?? flats.firstIndex(of: lower) {
            self.init(camelotNumber: i + 1, isMajor: !minor)
        } else {
            return nil
        }
    }

    /// libkeyfinder's key_t enum: A_MAJOR=0, A_MINOR=1, B_FLAT_MAJOR=2, … G_SHARP_MINOR=23, SILENCE=24.
    public init?(keyFinderIndex: Int) {
        guard (0..<24).contains(keyFinderIndex) else { return nil }
        // Pitch class of the tonic: A=0 … G#=11
        let pitch = keyFinderIndex / 2
        let minor = keyFinderIndex % 2 == 1
        // Camelot numbers for tonic pitch classes starting at A.
        let majorCamelot = [11, 6, 1, 8, 3, 10, 5, 12, 7, 2, 9, 4]   // A, Bb, B, C, Db, D, Eb, E, F, F#, G, Ab
        let minorCamelot = [8, 3, 10, 5, 12, 7, 2, 9, 4, 11, 6, 1]   // Am, Bbm, Bm, Cm, C#m, Dm, D#m, Em, Fm, F#m, Gm, G#m
        self.init(camelotNumber: minor ? minorCamelot[pitch] : majorCamelot[pitch], isMajor: !minor)
    }

    /// Hue on the Camelot wheel (0–1), matching the familiar Mixed In Key / rekordbox colour wheel.
    public var hue: Double {
        // 1 = teal-green … wrapping round. Tuned to the common printed wheel.
        let hues: [Double] = [0.47, 0.42, 0.33, 0.22, 0.13, 0.06, 0.98, 0.92, 0.83, 0.74, 0.63, 0.55]
        return hues[number - 1]
    }

    /// Keys that mix harmonically: same, ±1, and relative major/minor.
    public var compatible: [MusicalKey] {
        let up = number % 12 + 1
        let down = (number + 10) % 12 + 1
        return [self,
                MusicalKey(camelotNumber: up, isMajor: isMajor)!,
                MusicalKey(camelotNumber: down, isMajor: isMajor)!,
                MusicalKey(camelotNumber: number, isMajor: !isMajor)!]
    }
}
