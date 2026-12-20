// SPDX-License-Identifier: Apache-2.0
import Foundation
import SwiftHighlight
import SwiftUIMDCore

/// One literal, closed, top-level fence in the model's normalized source.
/// The Markdown parser chooses the block. The checks here only establish
/// that a body-only editor can reproduce its envelope without guessing.
struct CodeFence {
    let language: String
    let syntax: String
    let body: String
    private let marker: Character
    private let header: String
    private let footer: String
    private let openingCount: Int
    private let closingCount: Int
    private let emptySeparator: Bool

    init?(_ block: PreparedBlock, source: String) {
        guard case .code(let code) = block.content, code.fence != nil else { return nil }
        let info = code.info.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if info == "math" || info == "katex" || info == "tex-math" {
            language = "katex"
            syntax = "latex"
        } else {
            guard let tag = CodeHighlightLanguage.explicit(for: code),
                  let canonical = Highlighter.shared.canonicalLanguageName(for: tag) else { return nil }
            language = canonical
            syntax = canonical
        }
        guard let marker = source.first, marker == "~" || marker == "\u{60}",
              let first = source.firstIndex(of: "\n"), let last = source.lastIndex(of: "\n") else { return nil }
        let header = String(source[..<first])
        let footer = String(source[source.index(after: last)...])
        let count = header.prefix(while: { $0 == marker }).count
        let close = footer.prefix(while: { $0 == marker }).count
        guard count >= 3, close >= count,
              footer.dropFirst(close).allSatisfy({ $0 == " " || $0 == "\t" }),
              header.dropFirst(count).trimmingCharacters(in: .whitespaces).lowercased() == info else { return nil }

        let raw = first == last ? "" : String(source[source.index(after: first)...last])
        guard raw.utf8.elementsEqual(code.literal.utf8) else { return nil }
        self.body = String(raw.dropLast())
        self.header = header
        self.footer = footer
        self.marker = marker
        openingCount = count
        closingCount = close
        emptySeparator = first != last
    }

    /// Keep a pasted delimiter inside the block. Only lines that could
    /// close this fence require a longer marker. Undo restores its spelling.
    func wrapping(_ text: String) -> String {
        // A clipboard can supply CRLF or bare CR. The Markdown backend
        // expects LF and restores the document's own line endings.
        let text = text.utf8.contains(13)
            ? text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            : text
        var width = openingCount
        if text.contains(marker) {
            for line in text.split(separator: "\n") {
                let indent = line.prefix(while: { $0 == " " }).count
                guard indent <= 3 else { continue }
                let rest = line.dropFirst(indent)
                let length = rest.prefix(while: { $0 == marker }).count
                if length >= width, rest.dropFirst(length).allSatisfy({ $0 == " " || $0 == "\t" }) {
                    width = length + 1
                }
            }
        }
        let open = String(repeating: marker, count: width - openingCount) + header
        let close = String(repeating: marker, count: max(0, width - closingCount)) + footer
        return open + "\n" + text + (text.isEmpty && !emptySeparator ? "" : "\n") + close
    }
}
