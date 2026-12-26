// SPDX-License-Identifier: Apache-2.0
#if os(macOS)
import AppKit
import CodeEditorSession
import CodeEditorUI
import Observation
import SwiftHighlightEditor
import SwiftUI

/// Accepts every edit and answers nothing, so `replace` takes the same path
/// as with a connected language service.
@MainActor
private final class SilentService: DocumentService {
    func open(_ source: SourceSnapshot) async throws {}
    func enqueue(_ edit: SourceEdit) {}
    func close() async throws {}
}

@MainActor @Observable
private final class Page {
    var text: String
    var selection: TextSelection?
    init(_ text: String) { self.text = text }
}

/// The same native editor with and without the engine's session.
private struct PageView: View {
    @Bindable var page: Page
    let session: EditorSession?

    var body: some View {
        if let session {
            SessionEditor(text: $page.text, selection: $page.selection, language: "latex", session: session)
        } else {
            CodeEditor(text: $page.text, selection: $page.selection, language: "latex")
        }
    }
}

/// Timings of the native editor in a real window. A sample ends when layout
/// and drawing have returned on the main thread. Event delivery, input
/// methods and the compositor are outside the measurement.
/// Run with `--measure-editor [lines]`, once per process.
@MainActor
enum EditorMeasurement {
    static let size = NSSize(width: 900, height: 700)

    static func run(lines: Int) async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        let text = Measurement.katex(lines: lines)
        print("\n### Native editor, \(lines) lines, \(text.utf8.count) UTF-8 bytes\n")
        print(ProcessInfo.processInfo.operatingSystemVersionString
              + ", \(ProcessInfo.processInfo.activeProcessorCount) cores, window \(Int(size.width))×\(Int(size.height))\n")
        // SessionEditor first, so its memory figures start from a clean process.
        for usesSession in [true, false] {
            try await measure(text, session: usesSession)
        }
    }

    private static func measure(_ text: String, session usesSession: Bool) async throws {
        print("| \(usesSession ? "SessionEditor" : "CodeEditor without the engine") | Samples | Median ms | p95 ms | Max ms |")
        print("| --- | ---: | ---: | ---: | ---: |")
        let clean = footprint()

        // Opening: window, hosting view, first layout and first drawing.
        var opening = Measurement.Series()
        for _ in 0..<4 {
            var sample: Sample?
            opening.time { sample = Sample(text, session: usesSession) }
            sample?.close()
            try await Task.sleep(for: .milliseconds(50))
        }
        var last: Sample?
        opening.time { last = Sample(text, session: usesSession) }
        let sample = try require(last)
        defer { sample.close() }
        print("| Open to first drawn frame | " + opening.row)
        let editor = try require(sample.editor)
        try check(editor.textLayoutManager != nil)
        try check(sample.window.isVisible)
        try check(sample.window.makeFirstResponder(editor))
        if let session = sample.session { try await session.start(SilentService()) }

        // Highlighting continues in the background after the first frame.
        let start = ContinuousClock.now
        let coloring = Heartbeat()
        let coloringBeat = Task { @MainActor in await coloring.run() }
        let end = (text as NSString).length
        while !sample.isColored(before: end), ContinuousClock.now - start < .seconds(30) {
            sample.reveal(end)
            try await Task.sleep(for: .milliseconds(20))
        }
        var colored = Measurement.Series()
        colored.samples.append(ContinuousClock.now - start)
        let reachedEnd = sample.isColored(before: end)
        coloringBeat.cancel()
        await coloringBeat.value
        print(reachedEnd ? "| Last line colored | " + colored.row : "| Last line colored | 1 | > 30 000 | | |")
        print("| Longest main-actor gap until then | 1 | \(coloring.longest) | | |")
        let opened = footprint()

        // Typing one character at a time, about 30 per second.
        var keystrokes = 0, visible = 0
        let typing = Heartbeat()
        let typingBeat = Task { @MainActor in await typing.run() }
        for (name, fraction) in [("start", 0.0), ("middle", 0.5), ("end", 1.0)] {
            // Behind a line break, so every position types at a line start.
            let length = (editor.string as NSString).length
            let near = Int(Double(length) * fraction)
            let previous = (editor.string as NSString).range(of: "\n", options: .backwards, range: NSRange(location: 0, length: near))
            let caret = previous.location == NSNotFound ? 0 : NSMaxRange(previous)
            for _ in 0..<10 {
                sample.reveal(caret)
                try await Task.sleep(for: .milliseconds(50))
            }
            var handled = Measurement.Series(), drawn = Measurement.Series()
            for _ in 0..<60 {
                let begin = ContinuousClock.now
                editor.insertText("y", replacementRange: NSRange(location: NSNotFound, length: 0))
                handled.samples.append(ContinuousClock.now - begin)
                sample.draw()
                drawn.samples.append(ContinuousClock.now - begin)
                keystrokes += 1
                if sample.shows(editor.selectedRange().location) { visible += 1 }
                try await Task.sleep(for: .milliseconds(33))
            }
            print("| Keystroke at the \(name), text delivered | " + handled.row)
            print("| Keystroke at the \(name), laid out and drawn | " + drawn.row)
        }
        typingBeat.cancel()
        await typingBeat.value
        print("| Longest main-actor gap while typing | 1 | \(typing.longest) | | |")
        let typed = footprint()

        // Every keystroke reached the host, and the session exactly once.
        try check((editor.string as NSString).length == end + keystrokes)
        try check(editor.string.utf8.elementsEqual(sample.page.text.utf8))
        if let session = sample.session {
            try check(session.source.text.utf8.elementsEqual(sample.page.text.utf8))
            try check(session.source.revision == UInt64(keystrokes))
        }

        var jumps = Measurement.Series()
        var landed = 0
        let length = (editor.string as NSString).length
        for step in 0..<20 {
            let target = (step * 104_729 * 7) % length
            jumps.time { sample.reveal(target) }
            if sample.shows(target) { landed += 1 }
            try await Task.sleep(for: .milliseconds(33))
        }
        print("| Jump to a distant position | " + jumps.row)

        sample.reveal(0)
        try await Task.sleep(for: .milliseconds(100))
        var pages = Measurement.Series()
        let clip = try require(editor.enclosingScrollView).contentView
        for _ in 0..<100 {
            let bottom = max(0, editor.frame.height - clip.bounds.height)
            let y = min(clip.bounds.minY + clip.bounds.height, bottom)
            pages.time {
                clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
                editor.enclosingScrollView?.reflectScrolledClipView(clip)
                sample.draw()
            }
            try await Task.sleep(for: .milliseconds(16))
        }
        print("| Scroll by one page | " + pages.row)
        print("\nCaret visible after \(visible) of \(keystrokes) keystrokes, target visible after \(landed) of 20 jumps.")
        // Later runs in this process inherit memory of earlier ones.
        if usesSession {
            print("Physical footprint: \(clean) MB before opening, \(opened) MB once open, \(typed) MB after typing.")
        }
        print("")
        if let session = sample.session { try await session.close() }
    }

    private static func check(_ condition: Bool, line: Int = #line) throws {
        guard condition else { throw Failure(description: "FAILED: editor measurement, line \(line)") }
    }

    /// Physical footprint in megabytes, as shown by Activity Monitor.
    private static func footprint() -> Int {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
            }
        }
        return status == 0 ? Int(info.ri_phys_footprint / 1_048_576) : -1
    }
}

/// One window with one editor.
@MainActor
private final class Sample {
    let page: Page
    let session: EditorSession?
    let window: NSWindow
    private let host: NSHostingView<PageView>
    private(set) var editor: CodeTextView?

    init(_ text: String, session usesSession: Bool) {
        page = Page(text)
        session = usesSession ? EditorSession(uri: "file:///large.katex", text: text) : nil
        host = NSHostingView(rootView: PageView(page: page, session: session))
        host.frame = NSRect(origin: .zero, size: EditorMeasurement.size)
        window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        draw()
        editor = Self.find(in: host)
    }

    func close() {
        window.contentView = nil
        window.close()
    }

    /// Runs the blocks the editor deferred to the next run loop turn, such as
    /// its selection, then SwiftUI's update, layout and drawing.
    func draw() {
        RunLoop.main.run(mode: .default, before: .distantPast)
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
    }

    func reveal(_ location: Int) {
        guard let editor else { return }
        let range = NSRange(location: location, length: 0)
        editor.setSelectedRange(range)
        editor.scrollRangeToVisible(range)
        draw()
    }

    /// Whether the laid-out viewport contains a UTF-16 offset.
    func shows(_ location: Int) -> Bool {
        guard let layout = editor?.textLayoutManager, let content = layout.textContentManager,
              let range = layout.textViewportLayoutController.viewportRange else { return false }
        let start = content.offset(from: content.documentRange.location, to: range.location)
        let end = content.offset(from: content.documentRange.location, to: range.endLocation)
        return (start...max(start, end)).contains(location)
    }

    /// Whether the text just before `location` has more than one color.
    func isColored(before location: Int) -> Bool {
        guard let layout = editor?.textLayoutManager, let content = layout.textContentManager,
              let start = content.location(content.documentRange.location, offsetBy: max(0, location - 30)) else { return false }
        var colors: Set<NSColor> = []
        layout.enumerateRenderingAttributes(from: start, reverse: false) { _, attributes, _ in
            if let color = attributes[.foregroundColor] as? NSColor { colors.insert(color) }
            return true
        }
        return colors.count > 1
    }

    private static func find(in view: NSView) -> CodeTextView? {
        if let editor = view as? CodeTextView { return editor }
        for child in view.subviews {
            if let editor = find(in: child) { return editor }
        }
        return nil
    }
}
#endif
