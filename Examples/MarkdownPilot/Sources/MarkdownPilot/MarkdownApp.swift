// SPDX-License-Identifier: Apache-2.0
#if os(macOS)
import CodeEditorUI
import MarkdownSemantics
import MarkdownSession
import SwiftHighlightSwiftUI
import SwiftUI
import SwiftUIMD

@available(macOS 27, *)
struct MarkdownApp: App {
    var body: some Scene {
        Window("Markdown Pilot", id: "markdown") {
            MarkdownWindow().frame(minWidth: 520, minHeight: 420)
        }
        .defaultSize(width: 720, height: 560)
    }
}

@available(macOS 27, *)
private struct MarkdownWindow: View {
    @State private var workspace: BlockWorkspace?
    @State private var failure: String?

    var body: some View {
        Group {
            if let workspace {
                BlockPage(workspace: workspace)
            } else if let failure {
                ContentUnavailableView("Unable to open sample", systemImage: "doc", description: Text(failure))
            } else {
                ProgressView()
            }
        }
        .task {
            guard workspace == nil else { return }
            do {
                let document = MarkdownSession()
                let source = """
                # A field guide to orbits

                **Earth** completes one orbit every year.

                The Moon circles Earth in about **27 days**.

                > The numbers below are in days.

                | Body | Period |
                | --- | ---: |
                | Moon | 27.3 |
                | Earth | 365.3 |
                """
                try await document.open(SourceText(source))
                let page = try await BlockWorkspace(document: document)
                if let paragraph = await document.snapshot?.blocks.first(where: { $0.kind == .paragraph }) {
                    try await page.begin(paragraph.id)
                }
                workspace = page
            } catch {
                failure = String(describing: error)
            }
        }
    }
}

// A preparation can replace a node while typing continues. Key the row
// by the session's block ID to preserve selection and native undo.
private enum RowID: Hashable {
    case block(BlockID)
    case untracked(NativeBlock.ID)
}

private extension NativeBlock {
    var rowID: RowID { blockID.map(RowID.block) ?? .untracked(id) }
}

@available(macOS 27, *)
struct BlockPage: View {
    let workspace: BlockWorkspace
    @State private var warning: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Orbits.md", systemImage: "doc.text")
                Spacer()
                Text("Revision \(workspace.prepared.revision.number)")
                    .monospacedDigit()
                if let draft = workspace.active {
                    Button("Discard") {
                        perform {
                            guard workspace.active === draft else { return }
                            try await workspace.discard()
                        }
                    }
                    .keyboardShortcut(.cancelAction)
                    .disabled(workspace.busy)
                    Button("Apply") {
                        perform {
                            guard workspace.active === draft else { return }
                            try await workspace.apply(workspace.capture())
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(workspace.busy)
                }
            }
            .padding()
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(workspace.prepared.blocks, id: \.rowID) { block in
                        if let draft = workspace.active, block.blockID == draft.id {
                            DraftEditor(draft: draft)
                                .id(draft.editor.source.opening)
                        } else {
                            HStack(alignment: .top) {
                                MarkdownView(block: block.block, in: block.document)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                if let id = block.blockID, workspace.active == nil {
                                    Button("Edit") { perform { try await workspace.begin(id) } }
                                        .disabled(workspace.busy)
                                }
                            }
                        }
                    }
                }
                .padding(24)
            }
            Divider()
            HStack {
                Text(warning ?? (workspace.active == nil
                    ? "Select a block to edit its Markdown."
                    : "⌘ Return applies the draft. Escape discards it."))
                Spacer()
                Text("In memory")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding()
        }
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        Task { @MainActor in
            do {
                try await action()
                warning = nil
            } catch BlockFailure.staleBlock {
                warning = "The block changed. Copy your draft before discarding it."
            } catch BlockFailure.changedStructure {
                warning = "The earlier edit changed block structure. Copy your newer draft before discarding it."
            } catch {
                warning = "Unable to complete the edit (\(error))."
            }
        }
    }
}

@available(macOS 27, *)
private struct DraftEditor: View {
    @Bindable var draft: BlockDraft
    @FocusState private var focused: Bool

    var body: some View {
        SessionEditor(text: $draft.text, language: "markdown", session: draft.editor)
            .codeLineNumbers(false)
            .codeLineWrapping(true)
            .frame(height: 124)
            .padding(6)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.accentColor, lineWidth: 1.5))
            .focused($focused)
            .onAppear { focused = true }
    }
}
#endif
