// Arithmetic for cutting silence out of the open timeline.
import Foundation

struct Timecode {
    let fps: Int       // nominal frames per second, e.g. 30 for 29.97
    let drop: Bool
    private var skipped: Int { drop ? fps / 15 : 0 } // numbers skipped per minute

    /// Frame number of "hh:mm:ss:ff" (";" before ff in drop-frame).
    func frames(_ text: String) -> Int? {
        let p = text.split(whereSeparator: { ":;.,".contains($0) }).compactMap { Int($0) }
        guard p.count == 4 else { return nil }
        let minutes = p[0] * 60 + p[1]
        return (minutes * 60 + p[2]) * fps + p[3] - skipped * (minutes - minutes / 10)
    }

    /// Eight digits to type into the timecode field.
    func digits(_ frame: Int) -> String {
        var n = frame
        if drop {
            let perMinute = fps * 60 - skipped
            let perTen = fps * 600 - 9 * skipped
            let rest = n % perTen
            n += 9 * skipped * (n / perTen)
            if rest >= fps * 60 { n += skipped * ((rest - fps * 60) / perMinute + 1) }
        }
        return String(format: "%02d%02d%02d%02d", n / (fps * 3600), n / (fps * 60) % 60, n / fps % 60, n % fps)
    }
}

/// Silent stretches as timeline frame ranges. `selections` lie back to back on
/// the timeline starting at `timelineStart`.
func silentFrames(speech: [TimeSpan], selections: [TimeSpan], fps: Double, timelineStart: Int) -> [Range<Int>] {
    func frame(_ seconds: Double) -> Int { Int((seconds * fps).rounded()) }
    var silent: [Range<Int>] = []
    func add(_ range: Range<Int>) {
        guard !range.isEmpty else { return }
        if let last = silent.last, range.lowerBound <= last.upperBound {
            silent[silent.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
        } else {
            silent.append(range)
        }
    }
    var position = timelineStart
    for selection in selections {
        let start = frame(selection.start)
        let end = start + frame(selection.end - selection.start)
        let shift = position - start
        var cursor = start
        for span in speech {
            let a = max(frame(span.start), start), b = min(frame(span.end), end)
            guard b > a else { continue }
            add((cursor + shift)..<(a + shift))
            cursor = max(cursor, b)
        }
        add((cursor + shift)..<(end + shift))
        position += end - start
    }
    return silent.filter { $0.count >= 2 }
}
