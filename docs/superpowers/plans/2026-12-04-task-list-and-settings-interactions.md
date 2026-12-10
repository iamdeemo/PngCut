# Task List and Settings Interactions Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Show newest tasks first, add list drop feedback and safe clearing, and dismiss settings by clicking blank space.

**Architecture:** Retain the FIFO compression queue and reverse only the SwiftUI presentation. Gate clearing across discovery, preflight, queue mutations and active tasks; replace an idle queue and ignore callbacks from its previous generation. Measure actual settings control regions and dismiss only taps outside those regions.

**Tech Stack:** Swift 5.9, SwiftUI/AppKit, macOS 13+, XCTest/XCUITest.

**Spec:** `docs/superpowers/specs/2026-12-04-task-list-and-settings-interactions-design.md`

## Global Constraints

- macOS only; keep current layout, output policies, compression engines and GIF decisions.
- Default window is 720 × 540 pt; support wider windows.
- List feedback uses existing accent, 0.07 fill, 0.68 border opacity and control feedback timing.
- Settings dismissal retains the existing 240 ms transition and reduced-motion behavior.
- Clear records only while idle; preserve all source/output files and settings.

## Review Focus

- Pending discovery or enqueue may temporarily leave only terminal task rows visible; clearing must remain unavailable.
- A retry schedules actor work asynchronously; clearing must be blocked immediately after the retry command.
- Late progress callbacks from an old queue must not restore records after clearing.
- Disabled GIF controls and settings inputs must not dismiss the settings surface.
- Settings bounds must follow scrolling and window resizing without blocking normal controls.

### Task 1: Safe Record Clearing

**Files:** `macos/PngCut/App/AppModel.swift`, `macos/PngCutTests/PngCutTests.swift`

**Interfaces:** Produce `var canClearTasks: Bool` and `@discardableResult func clearTasks() -> Bool`.

- [x] Add tests for terminal-record clearing, preserved files/settings, busy-task rejection, immediate discovery/retry rejection, sequence-preflight rejection, import-decision rejection and fresh imports after clearing.
- [x] Attempt those tests before implementation; record unavailable Xcode and perform additional compiler/runtime checks.
- [x] Publish discovery/mutation/preflight activity, reject busy clears, reset idle queue state and reservations, and guard queue callbacks with a generation identifier.
- [ ] Run model tests and existing FIFO tests. Expected: all assertions pass with a compatible Xcode toolchain.

### Task 2: Task List Presentation and Feedback

**Files:** `macos/PngCut/Views/MainWindowView.swift`, `macos/PngCut/App/AppModel.swift`, `macos/PngCutUITests/PngCutUITests.swift`

**Interfaces:** Consume `canClearTasks` and `clearTasks()`; retain the existing task array's FIFO order.

- [x] Add UI assertions for newest-first rows, clear-button availability, clear-to-home, and retaining list state when returning from settings.
- [x] Show `model.tasks.reversed()`, add a secondary clear icon before Add Files, and focus Choose Files after clearing.
- [x] Apply inward accent stroke and subtle fill while a file drag targets the workspace. Reset feedback on drop and suppress it behind settings/import decisions.
- [x] Track undecoded drop providers so clearing cannot happen while file URLs are being loaded.
- [ ] Run affected UI tests and inspect default/wide-window screenshots. Expected: no reflow, overlap or forced scrolling.

### Task 3: Settings Blank-Space Dismissal

**Files:** `macos/PngCut/Views/SettingsDrawerView.swift`, `macos/PngCut/Views/MainWindowView.swift`, `macos/PngCutUITests/PngCutUITests.swift`

**Interfaces:** Add `onDismiss: () -> Void` to `SettingsDrawerView`.

- [x] Add UI tests for lower/right blank clicks, Escape, disabled-control protection and path commit on dismissal.
- [x] Collect actual control/heading bounds in a named coordinate space; use a simultaneous spatial tap gesture that dismisses only outside those bounds.
- [x] Keep existing settings transitions, toolbar toggle and path validation. Add Escape without dismissing an import decision.
- [ ] Run affected UI tests and review the complete diff. Expected: all controls remain usable and blank clicks never activate the underlying workspace.

## Execution Notes

- User's “继续” authorizes implementation in this session; continue without another plan approval round.
- Work in the current shared checkout on `codex/task-list-settings-interactions`, preserving the unrelated untracked September plan.
- The host has Command Line Tools with Swift 5.8.1, no Xcode or `xctest`; the repository requires Swift 5.9. Record unavailable verification explicitly and do not report it as passing.

## Verification Results (2026-12-04)

- Implementation is complete. The three unchecked test-suite steps above remain pending a compatible Xcode installation; `xcodebuild test` could not start with the Command Line Tools developer directory.
- Extracted the official Swift 5.9.2 toolchain inside ignored `macos/.build/InteractionValidation/`; no system toolchain installation or selection change was made.
- Compiled all production Swift sources with optimization for both `arm64-apple-macos13.0` and `x86_64-apple-macos13.0`: both succeeded without diagnostics.
- Parsed both modified XCTest/XCUITest source files with Swift 5.9.2: passed. This is a syntax check, not test execution.
- Ran a temporary native smoke executable against the actual application sources: **53 checks passed, exit 0**. It covered file/settings preservation, skipped-count reset, FIFO imports, fresh imports and reservation reuse, queued/processing/discovery/retry/decision/preflight clear blocking, clear-button return to home, and native settings clicks at default and wide sizes.
- Native drag destination entry and exit were exercised with a file-URL pasteboard. Screenshot border-pixel comparisons confirmed accent-blue hover feedback and restoration after cancellation.
- Native settings checks confirmed lower/right blank dismissal, protection of disabled choices, normal compression/GIF controls, and output-path commit on blank dismissal.
- Inspected task-list, hover, home-after-clear, default-settings and wide-settings screenshots; no new layout overlap was observed. Snapshots and the temporary harness are under `macos/.build/InteractionValidation/`.
- Packaged `macos/dist/PngCut-Interactions-2026-12-04.app` with both architectures and unchanged bundled resources. Ad hoc signature verification passed. This is a local review build, not a notarized release or an update to `/Applications`.
- `git diff --check`: passed. Manual final diff review found no further issue. Independent agent review could not start because the agent service rejected its tool metadata.
- Full XCTest/XCUITest execution, automated Escape/list-scroll persistence checks, and a hardware Intel runtime check remain unverified on this host.
