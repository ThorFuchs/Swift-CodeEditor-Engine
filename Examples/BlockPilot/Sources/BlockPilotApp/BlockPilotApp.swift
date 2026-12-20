// SPDX-License-Identifier: Apache-2.0
import BlockPilot
import SwiftUI

@main
struct BlockPilotApp: App {
    var body: some Scene {
        #if os(macOS)
        Window("Markdown blocks", id: "blocks") {
            SampleDocument().frame(minWidth: 480, minHeight: 360)
        }
        .defaultSize(width: 720, height: 500)
        #else
        WindowGroup { SampleDocument() }
        #endif
    }
}

private struct SampleDocument: View {
    @State private var document: BlockDocument?
    @State private var failure: String?

    var body: some View {
        VStack(spacing: 0) {
            if let document {
                BlockPage(document: document, enableSourceKit: CommandLine.arguments.contains("--sourcekit-lsp"))
                Divider()
                HStack {
                    if document.model.lastError != nil {
                        Text("Edit failed. Keep a copy of your draft.").foregroundStyle(.red)
                    } else if document.model.isApplying {
                        Text("Applying changes…")
                    } else if document.model.activeBlock != nil {
                        Text("↑ ↓ move between blocks. Escape applies the edit.")
                        Spacer()
                        Button("Done") { document.model.perform(.leaveContent) }
                    } else {
                        Text("Select a block and press Return to edit.")
                    }
                }
                .font(.callout)
                .padding()
            } else if let failure {
                ContentUnavailableView("Could not load sample", systemImage: "doc", description: Text(failure))
            } else {
                ProgressView()
            }
        }
        .task {
            guard document == nil else { return }
            do {
                let page = try await BlockDocument(source: """
                # A field guide to orbits

                ~~~katex
                T = 2\\pi \\sqrt{\\frac{a^3}{GM}
                ~~~

                Add the missing closing brace. Hover over the square root or type a backslash for completions.

                ~~~swift
                let daysPerYear = 365.25
                let hoursPerYear = daysPerYear * 24
                ~~~

                > Changes stay in memory.
                """)
                if page.model.rows.count > 1 { await page.model.activate(page.model.rows[1].id) }
                document = page
            } catch {
                failure = String(describing: error)
            }
        }
    }
}
