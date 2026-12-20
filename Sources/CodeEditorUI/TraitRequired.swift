// SPDX-License-Identifier: Apache-2.0
#if !UI
// The module is empty unless a client enables the UI trait. SessionEditor
// exists on macOS and iOS 27 only.
@available(*, unavailable, message: "Enable the \"UI\" trait of Swift-CodeEditor-Engine")
public enum SessionEditor {}
#endif
