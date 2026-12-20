# Working on the source session

Read README.md and Docs/Architecture.md first. Keep CodeEditorSession
portable and resolvable without traits. Put provider code in an adapter
target behind its trait (`UI`, `LSP`, `Diff`), guard every source and test
file with `#if <trait>`, and exercise it from a consumer outside the root
package. Use synthetic fixtures that can be published with the tests.

Run `swift test`, `swift test --traits UI,LSP,Diff`, FormulaPilot and
MarkdownPilot. Run `Scripts/qualify-consumers.sh` after manifest changes. Distinguish the deterministic
test server from the in-process math server. Record any untested platforms.
Check the native edit path on macOS and compile the view for iOS when changing
the UI bridge. Preserve the existing editor and provider APIs upstream.

Keep app-specific project state, credentials and publication actions with
the host. Update the architecture note when a boundary changes.
