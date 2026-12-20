#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Builds clean external clients of the engine and reports what each one
# resolves and links. Usage:
#
#   Scripts/qualify-consumers.sh <engine path or git URL> [revision]
#
# A path qualifies a checkout. A URL plus revision qualifies a pushed commit
# exactly as an application would consume it.
set -euo pipefail

engine=${1:?engine path or URL}
revision=${2:-}
work=$(mktemp -d "${TMPDIR:-/tmp}/engine-consumers.XXXXXX")
trap 'rm -rf "$work"' EXIT

if [[ -d "$engine" ]]; then
    engine=$(cd "$engine" && pwd)
    package=Engine
    dependency() { echo ".package(name: \"Engine\", path: \"$engine\"$1)"; }
else
    : "${revision:?a URL needs a revision}"
    # A URL dependency is named by the last path component of its URL.
    package=$(basename "$engine" .git)
    dependency() { echo ".package(url: \"$engine\", revision: \"$revision\"$1)"; }
fi

# client NAME TRAITS PRODUCTS SOURCE
client() {
    local name=$1 traits=$2 products=$3 source=$4
    mkdir -p "$work/$name/Sources/$name"
    local spec=""
    [[ -n "$traits" ]] && spec=", traits: [$traits]"
    cat > "$work/$name/Package.swift" <<MANIFEST
// swift-tools-version: 6.4
import PackageDescription
let package = Package(
    name: "$name",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    dependencies: [$(dependency "$spec")],
    targets: [.executableTarget(name: "$name", dependencies: [$products])]
)
MANIFEST
    printf '%s\n' "$source" > "$work/$name/Sources/$name/main.swift"
}

product() { echo ".product(name: \"$1\", package: \"$package\")"; }

core='import CodeEditorSession
let session = await EditorSession(uri: "file:///a.swift", text: "let a = 1")
print("core", await session.source.revision)'

ui='import CodeEditorSession
import CodeEditorUI
#if canImport(SwiftUI)
import SwiftUI
@MainActor func make() -> some View {
    SessionEditor(text: .constant("x"), language: "swift", session: EditorSession(uri: "file:///a.swift", text: "x"))
}
print("ui", type(of: await make()))
#else
print("ui", "SessionEditor requires macOS or iOS 27")
#endif'

diff='import CodeEditorDiff
import CodeEditorSession
@MainActor func run() throws -> Bool {
    let session = EditorSession(uri: "file:///a.swift", text: "a\nb\n")
    session.setComparisonBase("a\n")
    return ChangeBars(session.comparison()!).decorations(in: session) != nil
}
print("diff", try await run())'

lsp='import CodeEditorLSP
@MainActor func run() -> String? { LanguageServiceRegistry().resolve(.fileExtension("swift"))?.syntax }
print("lsp", await run() ?? "nil")'

all="$diff
import CodeEditorLSP
import CodeEditorUI
@MainActor func route() -> String? { LanguageServiceRegistry().resolve(.fence(\"js\"))?.syntax }
print(\"all\", await route() ?? \"nil\")"

client Core "" "$(product CodeEditorSession)" "$core"
client UI '"UI"' "$(product CodeEditorSession), $(product CodeEditorUI)" "$ui"
client Diff '"Diff"' "$(product CodeEditorSession), $(product CodeEditorDiff)" "$diff"
client LSP '"LSP"' "$(product CodeEditorLSP)" "$lsp"
client All '"UI", "LSP", "Diff"' \
    "$(product CodeEditorSession), $(product CodeEditorUI), $(product CodeEditorLSP), $(product CodeEditorDiff)" "$all"

# Two consumers of one engine in one graph, each enabling a different trait.
for feature in Diff LSP; do
    mkdir -p "$work/Feature$feature/Sources/Feature$feature"
    cat > "$work/Feature$feature/Package.swift" <<MANIFEST
// swift-tools-version: 6.4
import PackageDescription
let package = Package(
    name: "Feature$feature",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    products: [.library(name: "Feature$feature", targets: ["Feature$feature"])],
    dependencies: [$(dependency ", traits: [\"$feature\"]")],
    targets: [.target(name: "Feature$feature", dependencies: [$(product CodeEditorSession), $(product CodeEditor$feature)])]
)
MANIFEST
done
cat > "$work/FeatureDiff/Sources/FeatureDiff/Feature.swift" <<'SOURCE'
import CodeEditorDiff
import CodeEditorSession
@MainActor public func bars(for session: EditorSession) -> Bool {
    session.comparison().map { ChangeBars($0).decorations(in: session) != nil } ?? false
}
SOURCE
cat > "$work/FeatureLSP/Sources/FeatureLSP/Feature.swift" <<'SOURCE'
import CodeEditorLSP
@MainActor public func syntax(_ fence: String) -> String? { LanguageServiceRegistry().resolve(.fence(fence))?.syntax }
SOURCE
mkdir -p "$work/Shared/Sources/Shared"
cat > "$work/Shared/Package.swift" <<MANIFEST
// swift-tools-version: 6.4
import PackageDescription
let package = Package(
    name: "Shared",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    // SwiftPM 6.4 resolves trait-gated dependencies from one requester
    // only. The application states the union of its features' traits.
    dependencies: [.package(path: "../FeatureDiff"), .package(path: "../FeatureLSP"),
                   $(dependency ', traits: ["Diff", "LSP"]')],
    targets: [.executableTarget(name: "Shared", dependencies: [
        .product(name: "FeatureDiff", package: "FeatureDiff"),
        .product(name: "FeatureLSP", package: "FeatureLSP"),
        $(product CodeEditorSession)
    ])]
)
MANIFEST
cat > "$work/Shared/Sources/Shared/main.swift" <<'SOURCE'
import CodeEditorSession
import FeatureDiff
import FeatureLSP
@MainActor func run() -> String {
    // One session type flows through both features.
    let session = EditorSession(uri: "file:///a.md", text: "b\n")
    session.setComparisonBase("a\n")
    return "\(bars(for: session)) \(syntax("swift") ?? "nil")"
}
print("shared", await run())
SOURCE

echo "| Client | Traits | Output | Resolved repositories | Engine and adapter modules linked |"
echo "| --- | --- | --- | --- | --- |"
for name in Core UI Diff LSP All Shared; do
    cd "$work/$name"
    swift build --product "$name" >"$work/$name.log" 2>&1 || { cat "$work/$name.log"; exit 1; }
    output=$(.build/debug/"$name" | tr '\n' ' ')
    repos=$(swift package show-dependencies --format json | python3 -c '
import json, sys
own = {"engine", "swift-codeeditor-engine", "featurediff", "featurelsp"}
seen = set()
def walk(node):
    for child in node.get("dependencies", []):
        if child["identity"] not in own:
            seen.add(child["identity"])
        walk(child)
walk(json.load(sys.stdin))
print(", ".join(sorted(seen)) or "none")')
    # SwiftPM writes one link file list per product. Its object files name
    # the modules that are actually linked, independent of what resolved.
    modules=$(find .build \( -name "$name.LinkFileList" -o -name Objects.LinkFileList \) \
        \( -path "*/$name-p.build/*" -o -path "*/$name.product/*" \) -exec cat {} + | python3 -c '
import re, sys
names = set()
for line in sys.stdin:
    for pattern in (r"/([A-Za-z0-9_]+)\.build/", r"/([A-Za-z0-9_]+)\.o$"):
        match = re.search(pattern, line.strip())
        if match and match.group(1).startswith("CodeEditor"):
            names.add(match.group(1))
print(", ".join(sorted(names)) or "none")')
    traits=$(grep -o 'traits: \[[^]]*\]' "$work/$name/Package.swift" | head -1 | sed 's/traits: //' || true)
    [[ $name == Shared ]] && traits='Diff via FeatureDiff, LSP via FeatureLSP, union in the app'
    echo "| $name | ${traits:-none} | $output | $repos | $modules |"
done
