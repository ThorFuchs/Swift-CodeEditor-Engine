// SPDX-License-Identifier: Apache-2.0
import CodeEditorDiff
import CodeEditorLSP
import CodeEditorSession
import Foundation
import SwiftHighlight

/// One standalone document from file to saved bytes, then a reopen and an
/// offline opening. Every step prints the property it checked.
@MainActor
enum Acceptance {
    static func run() async throws {
        let host = try Host()
        defer { host.remove() }

        // Open the file. The host owns the bytes and the comparison base.
        let opened = try host.read()
        let session = EditorSession(uri: host.file.absoluteString, text: opened)
        session.setComparisonBase(opened)
        let route = try require(host.registry(gated: true).resolve(.fileExtension(host.file.pathExtension)))
        try check(route.syntax == "latex" && route.providerName == "Math LSP", "katex file routes to the math provider")
        let service = DocumentLanguageService(session: session, route: route)
        let lifetime = Task { await service.run() }

        // Edit while didOpen is held. Startup sends the opened text and then
        // one catch-up replacement with the latest bytes.
        try await wait("didOpen held") { session.serviceState == .starting && host.transport != nil }
        let transport = try require(host.transport)
        for await _ in transport.held.stream { break }
        try session.replace(with: #"\sqrt{x} + y"#, editedRange: NSRange(location: 8, length: 4))
        try session.replace(with: #"\sqrt{x} + \fr"#, editedRange: NSRange(location: 11, length: 3))
        try check(session.serviceState == .starting && session.source.revision == 2, "two edits during startup")
        transport.release.continuation.yield()
        try await wait("connected") { service.status == .connected("Math LSP") }
        let binding = try require(service.binding)

        // Completion proves the server holds the latest bytes. Two views
        // show this source: requests belong to the view that asked.
        let (main, side) = (session.makeView(), session.makeView())
        let end = session.source.text.utf16.count
        let offer = try require(await binding.completionOffer(at: end, trigger: .invoked, in: main))
        let frac = try require(offer.entries.first { $0.candidate.label == #"\frac"# })
        try check(frac.candidate.range == NSRange(location: 11, length: 3),
                  #"server completes \fr at 11..<14 of the latest text"#)

        // A cursor move in the other view leaves the reply alone. One in the
        // asking view makes it obsolete. SessionEditor reports native
        // selection changes. A headless host calls it.
        side.selectionChanged()
        try check(offer.isCurrent(in: session), "reply survives a cursor move in another view")
        main.selectionChanged()
        try check(offer.accept(frac, in: session) == nil, "reply rejected after a cursor move")

        // Accept a fresh completion. The host applies the edit only if the
        // revision and the replaced characters are unchanged, and reports it.
        let before = session.source
        let fresh = try require(await binding.completionOffer(at: end, trigger: .invoked, in: main))
        let entry = try require(fresh.entries.first { $0.candidate.label == #"\frac"# })
        try check(fresh.accept(frac, in: session) == nil, "an entry of another offer is rejected")
        let edit = try require(fresh.accept(entry, in: session))
        let current = session.source.text as NSString
        try check(edit.isCurrent(in: session) && current.substring(with: edit.range) == edit.expectedText,
                  "acceptance matches the current revision and characters")
        let accepted = current.replacingCharacters(in: edit.range, with: edit.replacement)
        try session.replace(with: accepted, editedRange: NSRange(location: edit.range.location,
                                                                 length: edit.replacement.utf16.count))
        try check(accepted.hasPrefix(#"\sqrt{x} + \frac{"#) && fresh.accept(entry, in: session) == nil
                  && session.source.revision == before.revision + 1,
                  "completion applied once, one revision: \(accepted)")
        main.detach()
        side.detach()
        let hover = await binding.hover(at: 2)
        try check(hover?.markdown.contains(#"\sqrt"#) == true, #"\sqrt hover on the current revision"#)

        // Change the base while a diff is pending. The late result is rejected.
        let pendingInput = try require(session.comparison())
        let pending = Task.detached { ChangeBars(pendingInput) }
        session.setComparisonBase(session.source.text)
        let late = await pending.value
        try check(late.decorations(in: session) == nil, "change bars rejected after a base change")

        // Undo restores earlier bytes at a new revision.
        let staleOffer = try require(await binding.completionOffer(at: 2, trigger: .invoked))
        try session.replace(with: before.text)
        try check(session.source.text == before.text && session.source.revision == before.revision + 2,
                  "undo restores bytes at revision \(session.source.revision)")
        try check(!session.isCurrent(before) && staleOffer.accept(at: 0, in: session) == nil,
                  "replies for the undone revision are rejected")

        // Change bars against the new base keep the host's own decorations.
        let existing = CodeLineDecorations(highlightedLines: [1])
        let bars = ChangeBars(try require(session.comparison()))
        let shown = try require(bars.decorations(in: session, preserving: existing))
        try check(shown.highlightedLines == [1] && shown.diffMarkers[1] == .changed,
                  "change bars mark line 1 and keep the highlighted line")

        // Diagnostics belong to the current source and stay provisional.
        try await wait("diagnostics") { binding.diagnosticReport != nil }
        let report = try require(binding.diagnosticReport)
        try check(session.isCurrent(report.source) && !report.isVersionConfirmed,
                  "\(report.diagnostics.count) provisional diagnostics for revision \(report.source.revision)")

        // The host saves the latest bytes and retires the opening.
        try host.save(session.source.text)
        try check(try host.read() == before.text, "saved file holds the latest bytes")
        lifetime.cancel()
        await lifetime.value
        try await session.close()
        try check(await binding.hover(at: 2) == nil && binding.diagnosticReport == nil,
                  "closed binding answers nothing")

        // Reopen the same URI from the saved file.
        let reopened = EditorSession(uri: host.file.absoluteString, text: try host.read())
        reopened.setComparisonBase(reopened.source.text)
        try check(reopened.source.opening != before.opening, "reopen creates a new opening for the same URI")
        let again = DocumentLanguageService(session: reopened,
                                            route: host.registry(gated: false).resolve(.fileExtension("katex")))
        let second = Task { await again.run() }
        try await wait("reconnected") { again.status == .connected("Math LSP") }
        try check(late.decorations(in: reopened) == nil && bars.decorations(in: reopened) == nil,
                  "change bars of the earlier opening are rejected")
        try check((try? session.replace(with: "late")) == nil, "the earlier session rejects late edits")
        try check(await again.binding?.hover(at: 2)?.markdown.contains(#"\sqrt"#) == true,
                  "hover works in the reopened document")
        second.cancel()
        await second.value
        try await reopened.close()

        // No server: lexical editing and change bars still work.
        let offline = EditorSession(uri: host.file.absoluteString, text: try host.read())
        offline.setComparisonBase(offline.source.text)
        let missing = DocumentLanguageService(
            session: offline, route: host.registry(gated: false, available: false).resolve(.fileExtension("katex"))
        )
        await missing.run()
        try offline.replace(with: offline.source.text + " + 1")
        let offlineBars = ChangeBars(try require(offline.comparison())).decorations(in: offline)
        try check(missing.status == .unavailable && offline.serviceState == .offline
                  && offlineBars?.diffMarkers[1] == .changed,
                  "without a server the document stays editable with change bars")
        try await offline.close()
        print("standalone | file, startup edits, completion, hover, undo, base change, reopen, offline | passed")
    }
}

func require<T>(_ value: T?, _ label: String = #function, line: Int = #line) throws -> T {
    guard let value else { throw Failure(description: "MISSING value at line \(line)") }
    return value
}
