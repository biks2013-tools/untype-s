# Handoff: finish plan-092 (split of `UntypeCore` into `UntypeCore` and `UntypeMac`)

Written 2026-12-04 for a session on the Mac where untype is installed and has its macOS permissions. The session that did the work ran in a macOS virtual machine, which has no signing certificates and no installed untype, so it could not check the app itself.

## Where things stand

- Plan: `docs/plans/plan-092-split-untypecore-into-shared-core-and-mac-module.md` (read "Phase 2 as done" first).
- Phase 1 is committed on `main`: `6de1614`. Not pushed.
- Phase 2 is in the working tree, **not committed**: `Sources/UntypeMac/` (47 files moved from `Sources/UntypeCore/`), `Tests/UntypeMacTests/` (42 files moved from `Tests/UntypeCoreTests/`), `Package.swift`, the two `main.swift` files, six `public` keywords in `UntypeCore`, and the documents. `git status` shows about 89 deleted, 13 modified and 2 untracked folders; that is expected.
- Checked in the virtual machine with Xcode 27.2: `swift build`, `swift test` (695 of 695: 227 in `UntypeCoreTests`, 468 in `UntypeMacTests`), `swift build -c release`, the iOS app for the simulator.
- The moved files differ from their committed versions only by the removed `#if os(macOS)` / `#endif` lines and the added `import UntypeCore`. No logic was edited.

## What to do

Run from the repository root. Do not commit, push or change code unless the user asks.

### 1. Build and test on this Mac

```
swift build && swift test
```

Done when the build is complete and the two test runs report 227 and 468 tests passed (695 together). The `.build` folder was last written by the virtual machine under another path, so a full rebuild is normal. Do not delete `.build/deploy` or `.build/node-cache`.

### 2. Install a local build

Read `docs/tools/install-local-build.md` first. Take the version from the installed app and give a build number one step above the installed one (the released Mac build is 106):

```
defaults read /Applications/untype.app/Contents/Info CFBundleShortVersionString
defaults read /Applications/untype.app/Contents/Info CFBundleVersion
scripts/install-local-build.sh --version <version> --build <installed build>.1
```

The script signs with the "untype Local Signing" certificate, replaces `/Applications/untype.app` and relaunches it. It quits the running untype, so tell the user before running it. Never package with `--unsigned`: an ad-hoc signature loses the Accessibility grant.

Done when the script ends without error and untype is running again.

### 3. Check push-to-talk and focused-input delivery (the project's two guardrails)

This needs the user at the keyboard. Ask them to:

1. Put the cursor in a text field of any app.
2. Hold the push-to-talk hotkey, say a sentence, release.

Expected: the recording overlay appears on press and goes away after release, and the text is typed into the field. Then read the newest record:

```
tail -n 1 ~/.tool-agents/untype/release-latency.jsonl
```

Done when that record is from this trial and has `focused_input.ok` equal to `true`.

If it shows `focused_input_failed` or `accessibility_not_trusted`: the Accessibility grant was lost. Recovery, only for that case: `tccutil reset Accessibility com.local.untype`, relaunch untype, add it again in System Settings → Privacy & Security → Accessibility. Never reset Input Monitoring when only Accessibility is broken; that breaks push-to-talk.

If push-to-talk itself does not react, do not guess: check the wiring in `NativeUntypeUILauncher`, `UntypeHotkeyMonitor`, `HotkeySessionControl` and `TranscriptionSessionRuntime` (all now under `Sources/UntypeMac/`) against `git show 6de1614:Sources/UntypeCore/<file>`, and report what differs.

### 4. iOS device build (optional, when a device is paired)

The commands are in `ios/README.md` ("Device"). Run `cd ios && xcodegen generate` first if `ios/project.yml` changed; this work did not change anything under `ios/`.

### 5. Record the result

- In the plan, replace the "Not checked" line of "Phase 2 as done" with what was checked and the date, and update the **Status** line.
- In `Issues - Pending Items.md`, update the entry "P2 - Split of `UntypeCore` into a shared core and a Mac module (plan-092)": move it to the completed items once push-to-talk is confirmed and phase 2 is committed.

### 6. Commit phase 2, only when the user asks

Stage `Package.swift`, `Sources/`, `Tests/`, `README.md`, `docs/design/project-design.md`, `docs/tools/aec-eval.md`, the plan, `Issues - Pending Items.md` and this file's folder if the user wants it kept. Git should show the moved files as renames. No push unless asked.

## If something has to be undone

Phase 2 is only in the working tree. `git stash -u` puts it aside and leaves the repository at phase 1 (`6de1614`), which was built and tested as one module. Ask the user before doing this.
