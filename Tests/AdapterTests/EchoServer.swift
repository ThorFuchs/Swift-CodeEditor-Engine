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

    func handle(_ request: any _RequestType, connection: LanguageClientConnection) async -> LSPResult<any ResponseType> {
        switch request {
        case is InitializeRequest:
            return .success(InitializeResult(capabilities: ServerCapabilities(
                textDocumentSync: .kind(.incremental), hoverProvider: .bool(true)
            )))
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
