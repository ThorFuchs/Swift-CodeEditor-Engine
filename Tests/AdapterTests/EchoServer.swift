// SPDX-License-Identifier: Apache-2.0
#if LSP
import Foundation
import LanguageServerProtocol
import SwiftLSP
import Synchronization

/// A deterministic server behind the real Swift-LSP client, protocol codec
/// and transport. A hover echoes only the text actually received for its URI.
final class EchoServer: LanguageServerHandler {
    let shutdowns = Mutex(0)
    let languages = Mutex<[DocumentURI: String]>([:])
    let texts = Mutex<[DocumentURI: String]>([:])
    let receivedHover = AsyncStream<DocumentURI>.makeStream()
    let releaseHover = AsyncStream<Void>.makeStream()
    /// Replacement texts offered for the word before the caret, in order.
    let completionTexts = Mutex<[(label: String, text: String)]>([("print", "print")])
    /// Hold the next completion for this text until `releaseCompletion`.
    let holdCompletion = Mutex<String?>(nil)
    let receivedCompletion = AsyncStream<Void>.makeStream()
    let releaseCompletion = AsyncStream<Void>.makeStream()

    func handle(_ request: any _RequestType, connection: LanguageClientConnection) async -> LSPResult<any ResponseType> {
        switch request {
        case is InitializeRequest:
            return .success(InitializeResult(capabilities: ServerCapabilities(
                textDocumentSync: .kind(.incremental), hoverProvider: .bool(true),
                completionProvider: CompletionOptions(resolveProvider: false, triggerCharacters: ["."])
            )))
        case let completion as CompletionRequest:
            let value = texts.withLock { $0[completion.textDocument.uri] } ?? ""
            let hold = holdCompletion.withLock { held -> Bool in
                guard held == value else { return false }
                held = nil
                return true
            }
            if hold {
                receivedCompletion.continuation.yield()
                for await _ in releaseCompletion.stream { break }
            }
            // The word before the caret on line 0, in UTF-16 units.
            let units = Array(value.utf16)
            let caret = min(completion.position.utf16index, units.count)
            var start = caret
            while start > 0, let scalar = Unicode.Scalar(units[start - 1]),
                  CharacterSet.letters.contains(scalar) { start -= 1 }
            let range = Position(line: 0, utf16index: start)..<Position(line: 0, utf16index: caret)
            let items = completionTexts.withLock { $0 }.map { entry in
                CompletionItem(label: entry.label, kind: .function,
                               textEdit: .textEdit(TextEdit(range: range, newText: entry.text)))
            }
            return .success(CompletionList(isIncomplete: false, items: items))
        case let hover as HoverRequest:
            let value = texts.withLock { $0[hover.textDocument.uri] } ?? "missing"
            if value == "defer this response" {
                receivedHover.continuation.yield(hover.textDocument.uri)
                for await _ in releaseHover.stream { break }
            }
            let content = MarkupContent(kind: .plaintext, value: value)
            return .success(HoverResponse(contents: .markupContent(content), range: nil))
        case is ShutdownRequest:
            shutdowns.withLock { $0 += 1 }
            return .success(VoidResponse())
        default:
            return .failure(.methodNotFound(type(of: request).method))
        }
    }

    func handle(_ notification: any NotificationType, connection: LanguageClientConnection) async {
        switch notification {
        case let message as DidOpenTextDocumentNotification:
            languages.withLock { $0[message.textDocument.uri] = message.textDocument.language.rawValue }
            texts.withLock { $0[message.textDocument.uri] = message.textDocument.text }
        case let message as DidChangeTextDocumentNotification:
            texts.withLock { documents in
                let uri = message.textDocument.uri
                guard var current = documents[uri] else { return }
                for edit in message.contentChanges {
                    if let span = edit.range {
                        let range = TextLineIndex(current).range(of: span)
                        current = (current as NSString).replacingCharacters(in: range, with: edit.text)
                    } else {
                        current = edit.text
                    }
                }
                documents[uri] = current
            }
        case let message as DidCloseTextDocumentNotification:
            texts.withLock { $0[message.textDocument.uri] = nil }
        default: break
        }
    }
}
#endif
