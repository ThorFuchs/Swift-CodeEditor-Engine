# Manual checks

Four rows of the [qualification note](Qualification.md#accessibility-and-input)
need a person at a Mac and an iPad. Everything else runs in CI. Blocks 1 to 3
can be done now. **Do block 4 last, after the next Swift-Highlight release.**
That release is planned to make the completion list accessible, so an earlier
result would have to be repeated.

Allow about 30 minutes for the Mac and 20 for the iPad. Note the device, OS
version and anything unexpected in issue #8. A failed line is a useful result.

## Preparation

On a Mac with macOS 27 and Xcode 27.2, from the repository root:

```sh
swift run --package-path Examples/FormulaPilot FormulaPilot --editor
swift run --package-path Examples/BlockPilot BlockPilotApp
```

The first window is a standalone document, the second a Markdown page with
code blocks. Both keep their text in memory only.

For the iPad, create an iOS App project in Xcode, add the local package
`Examples/BlockPilot` with its product `BlockPilot` and use this view:

```swift
import BlockPilot
import SwiftUI

struct ContentView: View {
    @State private var document: BlockDocument?

    var body: some View {
        Group {
            if let document { BlockPage(document: document) }
        }
        .task {
            document = try? await BlockDocument(
                source: "~~~katex\n\\sqrt{x}\n~~~\n\nGrüße 👩‍🚀 and text.\n")
        }
    }
}
```

## 1. VoiceOver

Mac, FormulaPilot (Command-F5 turns VoiceOver on):

- [ ] The editor is announced as a text area and reads its content.
- [ ] Left and Right read single characters, Option-Left and Option-Right words.
- [ ] Typing echoes the character. Deleting reads the deleted one.
- [ ] Shift with the arrows announces the selected text.
- [ ] **Select \frac** moves the VoiceOver cursor or announces the selection.
- [ ] Undo with Command-Z reads or allows reading of the restored text.
- [ ] Focus can leave the editor with VoiceOver keys and return to the same caret.

iPad or iPhone, BlockPilot in the host app:

- [ ] A double tap on a block opens it. The editor is announced as a text field.
- [ ] The rotor moves by character, word and line inside the block.
- [ ] Leaving the block returns to the rendered page without losing the edit.

## 2. Input methods and dictation

FormulaPilot and one block in BlockPilot:

- [ ] Japanese or Pinyin: the composed text is underlined, the candidate
  window sits at the caret, Return accepts once and the text appears once.
- [ ] Escape during a composition cancels it and leaves the neighbours intact.
- [ ] Dead keys: Option-U then `u` gives one `ü`. One Undo removes it.
- [ ] Holding `e` offers accents. A digit picks one and replaces the `e`.
- [ ] The emoji picker inserts 👩‍🚀. One Backspace removes it whole.
- [ ] Dictation inserts a sentence once. Undo removes it.
- [ ] After each of these, continue typing. Caret and text still agree.

## 3. Hardware keyboard on iPad

- [ ] Arrows, Option-arrows and Command-arrows move the caret. Shift selects.
- [ ] Command-Z and Shift-Command-Z undo and redo one step each.
- [ ] Tab indents and Shift-Tab outdents in the code block.
- [ ] Command-`/` toggles a comment.
- [ ] Return keeps the indentation. Copy, cut and paste work.
- [ ] Attach and detach the keyboard while editing. Text and caret stay.

## 4. Completion and hover, after the Swift-Highlight release

First pick up the release and check the printed version:

```sh
swift package --package-path Examples/FormulaPilot update
swift package --package-path Examples/BlockPilot update
```

FormulaPilot on the Mac without a pointer, then the iPad with a hardware
keyboard:

- [ ] Type `\fr`. The list opens and focus stays in the text.
- [ ] Down and Up change the selected row. Typing narrows the list.
- [ ] Return inserts `\frac` once. One Undo restores `\fr`.
- [ ] Tab accepts too, then moves through the placeholders of a snippet.
- [ ] Escape closes the list and changes nothing.
- [ ] Type `\fr`, then Backspace. The neighbouring character stays intact.
- [ ] With VoiceOver on, opening the list and each selected row are announced.
- [ ] Mac: the hover text over `\sqrt` appears, and closes when typing.
  It opens with the pointer only. iOS shows no hover text.

Issue #8 can be closed when every line is checked or has its own issue.
