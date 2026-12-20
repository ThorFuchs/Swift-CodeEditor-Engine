// SPDX-License-Identifier: Apache-2.0
#if !LSP
// The module is empty unless a client enables the LSP trait. These markers
// turn "cannot find type" into an explanation.
@available(*, unavailable, message: "Enable the \"LSP\" trait of Swift-CodeEditor-Engine")
public enum LanguageServiceRegistry {}
@available(*, unavailable, message: "Enable the \"LSP\" trait of Swift-CodeEditor-Engine")
public enum LanguageServiceProvider {}
@available(*, unavailable, message: "Enable the \"LSP\" trait of Swift-CodeEditor-Engine")
public enum LanguageBinding {}
@available(*, unavailable, message: "Enable the \"LSP\" trait of Swift-CodeEditor-Engine")
public enum DocumentLanguageService {}
#endif
