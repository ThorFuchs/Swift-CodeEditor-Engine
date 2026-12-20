// SPDX-License-Identifier: Apache-2.0
import CodeEditorDiff
import CodeEditorLSP
import CodeEditorSession
import Foundation
import SwiftHighlight

/// Repeatable timings on generated text. No randomness: edit positions come
/// from a fixed stride. Run with `--measure [lines]`.
@MainActor
enum Measurement {
    struct Series {
        var samples: [Duration] = []
        mutating func time(_ body: () throws -> Void) rethrows {
            let start = ContinuousClock.now
            try body()
            samples.append(ContinuousClock.now - start)
        }
        func ms(_ quantile: Double) -> String {
            let sorted = samples.sorted()
            let value = sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * quantile))]
            let seconds = Double(value.components.seconds) + Double(value.components.attoseconds) / 1e18
            return String(format: "%.3f", seconds * 1000)
        }
        var row: String { "\(samples.count) | \(ms(0.5)) | \(ms(0.95)) | \(ms(1)) |" }
    }

    static func katex(lines: Int) -> String {
        (0..<lines).map { #"x_{\#($0)} + \frac{a}{b} \cdot \sqrt{\#($0 % 97)} \\"# }.joined(separator: "\n")
    }

    static func run(lines: Int) async throws {
        let text = katex(lines: lines)
        let session = EditorSession(uri: "file:///large.katex", text: text)
        session.setComparisonBase(text)
        let count = text.utf16.count
        print("Generated \(lines) lines, \(text.utf8.count) UTF-8 bytes, \(count) UTF-16 units")
        print("| Operation | Samples | Median ms | p95 ms | Max ms |")
        print("| --- | ---: | ---: | ---: | ---: |")

        // The host builds the next text. Only session.replace is the engine's
        // cost; the string edit is shown for scale.
        var build = Series(), replace = Series(), offsets = Series()
        var current = text as NSString
        for step in 0..<200 {
            let location = (step * 7_919) % current.length
            var next: NSString = current
            build.time { next = current.replacingCharacters(in: NSRange(location: location, length: 0), with: "y") as NSString }
            current = next
            let value = current as String
            try replace.time { try session.replace(with: value, editedRange: NSRange(location: location, length: 1)) }
            offsets.time { _ = session.source.utf8Range(for: NSRange(location: current.length - 1, length: 1)) }
        }
        print("| Host string edit (for scale) | " + build.row)
        print("| EditorSession.replace, offline | " + replace.row)
        print("| UTF-16 to UTF-8 range at the end | " + offsets.row)

        var diff = Series()
        for _ in 0..<5 {
            let input = try require(session.comparison())
            try diff.time { _ = try require(ChangeBars(input).decorations(in: session)) }
        }
        print("| ChangeBars after 200 edits | " + diff.row)

        // With the in-process math server: each edit is followed by a hover,
        // which waits until Swift-LSP has flushed the edit.
        let host = try Host()
        defer { host.remove() }
        let route = try require(host.registry(gated: false).resolve(.fileExtension("katex")))
        var online = Series(), roundTrip = Series()
        // A main-actor heartbeat every millisecond. Its longest gap is the
        // longest time the main thread could not serve input.
        let stalls = Heartbeat()
        let beat = Task { @MainActor in await stalls.run() }
        try await route.withBinding(to: session) { binding in
            for step in 0..<50 {
                let location = (step * 104_729) % current.length
                current = current.replacingCharacters(in: NSRange(location: location, length: 0), with: "z") as NSString
                let value = current as String
                try online.time { try session.replace(with: value, editedRange: NSRange(location: location, length: 1)) }
                let start = ContinuousClock.now
                _ = await binding.hover(at: 2)
                roundTrip.samples.append(ContinuousClock.now - start)
            }
        }
        beat.cancel()
        await beat.value
        print("| EditorSession.replace, language service ready | " + online.row)
        print("| Edit flushed and hover answered | " + roundTrip.row)
        print("| Longest main-actor gap during those 50 round trips | 1 | \(stalls.longest) | | |")
        try await session.close()
    }
}

@MainActor
final class Heartbeat {
    private var worst: Duration = .zero
    var longest: String {
        let ms = Double(worst.components.seconds) * 1000 + Double(worst.components.attoseconds) / 1e15
        return String(format: "%.3f", ms)
    }

    func run() async {
        var last = ContinuousClock.now
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(1))
            let now = ContinuousClock.now
            worst = max(worst, now - last - .milliseconds(1))
            last = now
        }
    }
}
