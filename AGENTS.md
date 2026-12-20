# Working on the source session

Read README.md and Docs/Architecture.md first. Keep the root product portable
and independently resolvable. Put provider code in the adapter package and
exercise it from a consumer outside the root package. Use synthetic fixtures
that can be published with the tests.

Run the root tests, adapter tests, FormulaPilot and MarkdownPilot. Distinguish the deterministic
test server from the in-process math server. Record any untested platforms.
Check the native edit path on macOS and compile the view for iOS when changing
the UI bridge. Preserve the existing editor and provider APIs upstream.

Keep app-specific project state, credentials and publication actions with
the host. Update the architecture note when a boundary changes.
