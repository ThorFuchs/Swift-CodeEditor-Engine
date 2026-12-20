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
                BlockPage(document: document)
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

                **Earth** orbits the Sun in about 365 days.

                🌙 The Moon orbits Earth in about 27 days.

                Try editing this paragraph, then move back up.

                > The example keeps your changes in memory.
                """)
                if page.model.rows.count > 1 { await page.model.activate(page.model.rows[1].id) }
                document = page
            } catch {
                failure = String(describing: error)
            }
        }
    }
}
