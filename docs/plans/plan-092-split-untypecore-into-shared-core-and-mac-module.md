# Plan 092: split `UntypeCore` into a shared core and a Mac module

**Date:** 2026-12-04. **Status:** done. Phase 1 committed 6de1614, phase 2 committed 55d8fb0 (2026-12-04, not pushed). Build 110 (built after phase 2) is installed and delivers to the focused input: the record of 2026-12-04T21:24Z in `release-latency.jsonl` has `focused_input.ok=true`. Not checked: a device build of the iOS app.

## Request

Separate the iPhone/iPad app from the macOS app. Of the three ways discussed (modules in one repository, a second repository, a copy of the shared code), the user chose the first: the same repository and the same package, with the Mac's code in a module of its own, so that the iOS app can only see code meant for both.

## What exists

- One module, `UntypeCore`: 104 files, about 45,000 lines. 44 files (about 26,000 lines) are the Mac app, each inside `#if os(macOS)`. 60 files (about 18,500 lines) compile for iOS as well.
- `Sources/untype/main.swift` (30 lines) and `Sources/untype-input-helper/main.swift` (11 lines) only call into `UntypeCore`.
- The iOS app (`ios/project.yml`) depends on the product `UntypeCore`.
- One test target, `UntypeCoreTests`: 66 Swift files, 695 tests, all with `@testable import UntypeCore`. 41 of the files name a type of the Mac's code; 25 do not.
- `UntypeAEC` (echo cancellation) is linked into `UntypeCore` for macOS only.

## Shape

| Module | Contents | Depends on | Platforms |
|---|---|---|---|
| `UntypeCore` (name kept) | the 60 shared files and the shared parts of the mixed files | Foundation, AVFoundation | macOS, iOS |
| `UntypeMac` (new) | the 44 Mac files and the Mac parts of the mixed files | `UntypeCore`, `UntypeAEC` | macOS |
| `untype`, `untype-input-helper` | unchanged | `UntypeCore`, `UntypeMac` | macOS |

Keeping the name `UntypeCore` for the shared part means `ios/project.yml` and every `import UntypeCore` in `ios/` stay as they are.

## Trial (2026-12-04, in a scratch copy outside the repository)

The split was applied mechanically to a copy of `Package.swift`, `Sources`, `Tests` and `Vendor` and built with `swift build`.

- `UntypeCore` builds alone for macOS after three changes (steps 2–4 below).
- `UntypeMac` then fails on only three symbols that are not public, in five places:

| Symbol | Declared in | Used by |
|---|---|---|
| `AudioActivityCategory` (private) | `TranscriptionSessionRuntime.swift`, shared head | the Mac part of the same file (3 places) |
| `FinalTranscriptWaiter` (internal) | `TranscriptionSessionRuntime.swift`, shared head | the Mac part of the same file |
| `LiveVoiceReferenceTimeline` (internal) | `LiveVoiceReferenceTimeline.swift` | `LiveVoiceMacAudio.swift` |

- No member of a core type was reported as inaccessible.
- **Limit of the trial:** it ran on a machine with the Command Line Tools only, where the SwiftUI `@State` macro is not available (38 errors of that kind in 8 files; they come from the machine, not from the split, though the unchanged code was not built there to compare). Those files may hide further access errors. The iOS build and the tests were not run. Step 1 repeats the trial on the Mac with Xcode.

## Steps

1. **Baseline on the Mac with Xcode.** `swift build`, `swift test` (695 tests pass), `cd ios && xcodegen generate` and the simulator build. Record the numbers; every later step is compared with them.
2. **Move the one shared declaration out of a Mac file.** `ReleaseLatencyLoggingConfig` (the first 15 lines of `ReleaseLatencyLogger.swift`, used by `ResolvedConfig` and `ConfigResolver`) goes to `Sources/UntypeCore/ReleaseLatencyLoggingConfig.swift`.
3. **Split the two files with a Mac tail.**
   - `TranscriptionSessionRuntime.swift`: the shared head (lines 1–168) goes to the new `TranscriptionSessionTypes.swift`; the `#if os(macOS)` block stays in `TranscriptionSessionRuntime.swift`, so the guarded code keeps its file name and its history, and in phase 2 the whole file moves to `UntypeMac`. The code is unchanged.
   - `LLMFailureNotice.swift`: lines 1–243 stay; the block from line 244 (`LLMSetup` and what reads `UntypeUISettings`) becomes `Sources/UntypeMac/LLMSetup.swift`.
4. **Move the one small Mac block.** `MeetingTranscript.swift` lines 454–464 (`audioFiles(_:)`, which takes `MeetingAudioSettings`) becomes an extension in `UntypeMac`. The two `#if os(macOS)` branches in `UntypeHome.swift` and `VideoDigestLibrary.swift` choose between system calls and stay where they are.
5. **Create `UntypeMac`.** Move the 44 files to `Sources/UntypeMac/`, remove their `#if os(macOS)` / `#endif` lines, add `import UntypeCore`.
6. **Open the three symbols.** Make `AudioActivityCategory`, `FinalTranscriptWaiter` and `LiveVoiceReferenceTimeline` `public` (with public initialisers and members where the Mac code uses them), plus whatever the build of step 1's machine reports beyond them. No `@testable import` and no `@_spi` in product code.
7. **`Package.swift`.** Add the target `UntypeMac` with `UntypeAEC` and the `c++` linker setting; remove both from `UntypeCore`; add `UntypeMac` to the two executables; add `import UntypeMac` to the two `main.swift` files. Products stay as they are, so `scripts/package-macos-app.sh` and `scripts/install-local-build.sh` need no change (to be confirmed by running them).
8. **Split the tests.** New target `UntypeMacTests` (depends on both modules) for the 41 files that test Mac code; `UntypeCoreTests` keeps the 25 others. Helpers used by both sides go to a small shared test-support target. The total stays 695.
9. **Build and test.** `swift build`, `swift test`, the iOS simulator build and a device build. The iOS app must build with no change in `ios/`.
10. **Package and check the Mac app.** `scripts/install-local-build.sh` for a local build first; then the guarded checks below.
11. **Documents.** `docs/design/project-design.md` (module map and the rule in "Rules after the split"), `ios/README.md`, `AGENTS.md` and `CLAUDE.md` where they name `UntypeCore` as the home of Mac code, the tool documents that name source paths, and `Issues - Pending Items.md`.

Steps 2–4 can be committed on their own before step 5: they change no behaviour and keep one module, so they can be checked with the full test run first.

## Phase 1 as done (2026-12-04)

- New files: `ReleaseLatencyLoggingConfig.swift`, `TranscriptionSessionTypes.swift`, `LLMSetup.swift` (inside `#if os(macOS)`). `audioFiles(_:)` is now an extension of `MeetingFileNames` at the end of `MeetingAudio.swift`.
- The only edits to code: `FinalTranscriptWaiter` and `AudioActivityCategory` lost `private` (they are used from the other file now), and the three Mac files got their own `import Foundation`. Every other line was compared with the committed version and is the same.
- Checked: in a scratch copy `UntypeCore` builds for macOS with no error other than the 38 SwiftUI macro errors of this machine (Command Line Tools only).
- Checked 2026-12-04 with Xcode 27.2: `swift build` complete with no error; `swift test` 695 of 695 passed; the iOS app builds for the simulator (`xcodebuild … -destination 'generic/platform=iOS Simulator'`, signing off, with the Xcode project generated the same day).
- **Not checked:** a device build of the iOS app; a local build of the Mac app (`scripts/install-local-build.sh`) with one push-to-talk release into a focused text field and `focused_input.ok=true` in `~/.tool-agents/untype/release-latency.jsonl`.

## Phase 2 as done (2026-12-04)

- `Sources/UntypeMac`: 47 files. 46 came from `UntypeCore` with only the `#if os(macOS)` / `#endif` lines removed and `import UntypeCore` added (each compared with the committed version); `LiveVoiceReferenceTimeline.swift` moved whole, because only the Mac's audio uses it. `Sources/UntypeCore` keeps 60 files.
- **Changed from step 6:** `FinalTranscriptWaiter` and `AudioActivityCategory` were not made public. Only the runtime uses them, so they went back into `TranscriptionSessionRuntime.swift` as `private`, as they were before phase 1.
- Six members of `UntypeCore` became `public` because Mac code reads them: `LLMSlot.label`, `LLMFailureCause.tag`, `ProviderAccountAlert.causePhrase(_:llm:)`, `WebSearchSettings.load(_:missing:)`, `VoiceSample.lead`, `VoiceSample.leadMs`.
- `Package.swift`: target `UntypeMac` (with `UntypeAEC` and the `c++` linker setting, both removed from `UntypeCore`), test target `UntypeMacTests`; the two executables import both modules.
- Tests: 42 files in `Tests/UntypeMacTests` (468 tests), 24 in `Tests/UntypeCoreTests` (227 tests); no shared helper target was needed.
- Checked with Xcode 27.2: `swift build`; `swift test` 695 of 695; `swift build -c release`; the iOS app for the simulator with no change in `ios/`.
- Documents: `README.md`, `docs/design/project-design.md` ("Modules as built"), `docs/tools/aec-eval.md`. Older plans, scans and reference documents still name the old paths and are left as written.
- **Not checked:** `scripts/install-local-build.sh` and `scripts/package-macos-app.sh` were not run (they need the signing certificates and the Mac where untype runs); push-to-talk and `focused_input.ok=true`; a device build of the iOS app.
- **Built 2026-12-04:** `swift test` again 695 of 695 (468 + 227); Mac build 107 packaged with the Developer ID leaf `2C7D…DF30` and the `untype-notary` profile (Gatekeeper: Notarized Developer ID), installed in `/Applications` (build 106 kept in `.build/deploy/untype.app.previous`); iPhone build 30 built for the device and installed. Checked the same evening: three push-to-talk releases on build 107 (21:00 UTC, after the launch at 20:46 UTC) all with `focused_input.ok=true` (322–1,230 ms); on iPhone build 30 a conversation through Azure `gpt-realtime-2.1` (transcription deployment `whisper`) with 14 spoken turns, all transcribed, and tool calls. The user reports that everything works.

## Push-to-talk and focused-input delivery

The split moves, without editing, `NativeUntypeUILauncher`, `UntypeHotkeyMonitor`, `HotkeySessionControl`, `FocusedInputDelivery`, `FocusedInputHelper`, `VoiceAgentProtocolController` and the Mac part of `TranscriptionSessionRuntime`. No logic changes, but every one of the guarded files changes module, so both guardrails apply in full:

- Review the diff of each guarded file: it must show only the move, the removed `#if` lines, the added import and access keywords.
- `swift build` and the hotkey and push-to-talk tests.
- On the Mac: hold the hotkey, speak, release into a focused text field. The overlay shows and hides, and the newest record in `~/.tool-agents/untype/release-latency.jsonl` has `focused_input.ok=true`.
- A release build is packaged only with the Developer ID identity and the notary profile, never `--unsigned`.

## Rules after the split

- Code that both apps use goes in `UntypeCore` and may not import AppKit or name a type of `UntypeMac`; the compiler now enforces this.
- Code for the Mac alone goes in `UntypeMac`, with no `#if os(macOS)` around it.
- A declaration in `UntypeCore` that the Mac code needs is made `public` on purpose, not reached through `@testable`.

## What this does not change

- One repository, one history, one issue register, one numbering of plans and requirements.
- Version and build numbers, bundle identifiers, signing and distribution of the two apps.
- The meeting file format the iPhone writes and the Mac reads.
- `agent/` (the meeting assistant's helper process) and `prompts/`.

## Risks

| Risk | How it is handled |
|---|---|
| More non-public symbols turn up once the SwiftUI files compile | Step 1 repeats the trial with Xcode before anything is committed; each one is opened as in step 6. |
| A test file needs types of both modules or a shared helper | It goes to `UntypeMacTests`, which sees both; shared helpers get their own target. |
| Git shows the moves as delete and add, losing `git blame` | Move and edit in separate commits (move first, then the `#if` lines and imports). |
| Release build differs from debug (link order, `c++` setting, dead-code stripping of the helper) | Step 10 packages and runs a release build before the split is called done. |
| Work on other features continues during the split and conflicts with the moved files | Do steps 5–8 in one sitting, on a quiet tree. |

## To decide

- Decided 2026-12-04: two phases, steps 2–4 first.
- Decided 2026-12-04: the Mac module is named `UntypeMac` (no hyphen: a Swift module name cannot hold one).
