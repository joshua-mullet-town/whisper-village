# Whisper Village State - What We Know

**Purpose:** Knowledge base of accomplished work, lessons learned, and current facts. Always add new entries at the top with full timestamps (date + time).

---

## [2026-12-28 14:35 EST] Every dictated text is kept (v1.9.50)

- Josh, 2026-04-14: "I'd love to keep these on my machine, not the actual audio recordings, just like the transcripts." A trim (10 from Mar 25, 100 from Apr 14) deleted the rest at every dictation. Removed. Never add a trim back.
- History lists load the newest 100 plus "Show more" (`NewestTranscriptions`). Never put an unlimited `@Query` on Transcription: with 20,000 texts it costs ~1.3 s after every dictation.
- With 20,000 texts: save ~1 ms (was 6-10 with the trim), on-screen list refresh 13-16 ms (was 2-3).
- New optional `audioFileName`: file name(s) in Recordings/, comma-separated after pause/resume. nil on older texts and phone texts.
- ROLLBACK TRAP: 1.9.49 opens the upgraded store with all texts intact, but drops `audioFileName` and trims back to 100 at the first normal dictation. Copy default.store aside before rolling back.
- `#if` inside an `@Model` class is ignored by the macro: a schema test built that way silently tests the old schema.

## [2026-12-07 09:20 EST] Recording mutes the Mac; recorded media also pauses (v1.9.48)

- Josh on v1.9.47 (pause-only): he asked for MUTE; a live game stream should just be muted, YouTube pausing is nice. "How do you know when to pause versus just mute?"
- Rule: Now Playing item playing AND has a length (durationMicros > 0) → pause + resume after. No length = live → not paused. Every take ALSO mutes the Mac's output (CoreAudio default-device mute, AppleScript fallback), 0.6s after start so the start chime plays; only unmutes what it muted.
- WV chimes stay audible: SoundManager stop/cancel/esc/send call `liftMuteNow()` first; a chime mid-take re-mutes 1.2s later if still recording (a mid-take error toast had been leaving the rest of the take unmuted).
- Crash-safe: flag saved before muting; launch undoes it. Verified with kill -9 mid-take → relaunch → unmuted.
- Verified live: Spotify (vol 0) playing → take → paused + Mac muted → cancel → playing + unmuted. 3 takes sampled: muted ~1s in, stays muted, unmuted after.
- NOT directly verified: that a real live stream reports no length (couldn't get one playing in the test browser). If a live stream gets paused instead, that's the place to look.
- Test-takes via POST :8179/start deliver to `deliverTo` when maxMs hits: one 9s test take delivered room speech to the testing session. Use a long maxMs and /cancel.
- Installed locally (Release, re-signed "Whisper Village Signing"), no GitHub release/appcast.

## [2026-12-07 08:55 EST] What's playing pauses while Josh talks (v1.9.47)

- Josh: watching YouTube, starts dictating, has to pause YouTube by hand and go back. Now a take pauses whatever the Mac's Now Playing says is playing (YouTube/video in the browser, Spotify, Music, podcasts) and resumes it after.
- `Services/MediaPauseWhileRecording.swift`, fed from `recordingState` didSet. Pauses only if something is playing; resumes only what it paused, only if that app still runs and is still Now Playing. WV's own Pause counts as not talking (media comes back).
- Pause, not system mute: a mute loses his place in the video and would swallow WV's stop chime. Revives the MediaRemoteAdapter package cut in the 2026-03 slim-down (still linked).
- Verified live on macOS 26.6: installed 1.9.47, Spotify (volume 0) playing → POST :8179/start → paused → /cancel → playing again. Browser path: Chrome Now Playing pause/play paused and resumed an <audio> at the same spot.
- Installed locally (Release, re-signed "Whisper Village Signing"), no GitHub release/appcast.

## [2026-12-03 13:52 EST] Send to phone sends the SELECTION, not the clipboard (v1.9.46)

- Josh pressed ⌃⌥P with a link selected and got his last dictation (WV's paste leaves it on the clipboard).
- Hotkey now presses ⌘C for him (Command-only flags, so the held ⌃⌥ don't leak), takes what it copied, restores his clipboard exactly. Nothing selected → nothing sent + "Nothing selected" toast. Menu item still sends the clipboard.
- Verified live: TextEdit link selected, clipboard = sentinel → link sent, sentinel back on clipboard.

---

## [2026-12-03 12:50 EST] Send to phone: ⌃⌥P sends the clipboard to Josh's phone (v1.9.45)

- Copy anything in any app, press ⌃⌥P (rebindable in Settings → Shortcuts, "Send to Phone"), or menu bar → "Send Clipboard to Phone".
- `Services/SendToPhone.swift` POSTs `{text, from}` to Homestead `http://127.0.0.1:3005/api/send-to-phone`; success = `playSendSound()` + a short peek toast, failure = error notification.
- Homestead pushes only the item id to the phone; the phone fetches the words over the tailnet and shows "From your Mac" with Open / Copy / Text it. List of everything sent: `/from-mac`.
- Text and links only so far (a copied Finder file sends its path).
- Installed locally (Release, re-signed "Whisper Village Signing"), no GitHub release/appcast.

---

## [2026-12-02 19:20 EST] Every sound follows Homestead's Settings → Sounds (v1.9.44)

- Josh controls every WV sound in the presenter: Settings → Sounds (on/off, which sound, volume). Source of truth: Homestead `GET http://127.0.0.1:3005/api/sound-settings` (lib/sound-settings.js there).
- `HomesteadSoundSettings` (SoundManager.swift) caches it, refreshing every 10s and after every play; started at launch from `PresenterClaimServer.start` (it was lazy at first, so the first sound after launch ignored the settings).
- Events: `wv.start`, `wv.stop`, `wv.cancel` (user cancel), `wv.send`, `wv.error` (error/warning notifications = playEscSound), `room.gotIt`/`room.didntCatch` (playRoomCue). `custom:false` = keep this app's own option at Josh's volume; `custom:true` = play `file`.
- No answer from Homestead for 2+ min -> this app's own sounds, so errors never go silent unless Josh turned them off.
- Proved without a mic: compiled the shipped SoundManager.swift into a harness; off -> "off in Homestead Settings", on -> plays the pick, restore -> Hero. Live app seen polling :3005. Origin gate test 21/21.
- Installed locally (Release, re-signed "Whisper Village Signing"), no GitHub release/appcast.

---

## [2026-12-01 12:25 EST] Cancel sound comes from Homestead's sound picker (v1.9.43)

- Cancel and a new presenter card both played Glass. Josh picks the cancel sound at Homestead `/sounds`.
- `SoundManager.playCancelSound()` (used only by `cancelRecording`): plays `~/.homestead/sounds/cancel.wav` if present, silent if `choice.json` cancel is "none", else the old `cancelSoundOption`. Read on every cancel, so a new pick needs no rebuild.
- Error notifications still use `playEscSound()` so errors are never silenced by the pick.
- Installed locally (Release, re-signed "Whisper Village Signing"), no GitHub release/appcast.

---

## [2026-11-30 21:35 EST] One "sent" sound for every Homestead send (v1.9.42)

- Desktop presenter card/steward sends go through `/claim` → `postToPresenter`, which ignored Homestead's answer and played nothing. That was the silence.
- Now `postToPresenter` returns (delivered, detail): 2xx + `success:true` = delivered → `playSendSound()` (same sound as the notch house button). Anything else → `.error` notification (esc sound + toast, words on clipboard).
- Homestead's respond route answers synchronously for voice claims (`_voice_<sendId>_<k|r>_<target>`): card = respondToItem, steward = waits for the walkie enqueue. A voice claim to a vanished card answers 200 `success:false` AND raises a "didn't arrive" card in Josh's deck — force failures with a plain bad id (404) instead.
- `POST /debug-seed-last {text}` exists in DEBUG (Dev app) only: seeds the last transcript so /claim can be tested with no mic. Release 404s it.
- Hey-Alfred room device keeps its own got-it/didnt-catch cues (different path, /api/queue) — untouched on purpose.
- Installed locally to /Applications (Release, re-signed "Whisper Village Signing").

---

## [2026-11-26 09:20 EST] Send to Homestead button in the notch (v1.9.39–1.9.41)

- House button in the notch while recording/paused: stops, transcribes (keeps paused segments), delivers to `holler-homestead`.
- Delivery reuses Homestead's desktop steward route: POST `/api/presenter/respond` `{id:"_walkie_<session>", text, button:"Reply", sendId}`. With a sendId Homestead waits for the real enqueue and returns 200 `{success:true, queue_id}` or 500, so the on-screen result is real.
- Feedback: success = send sound + toast "✓ Sent to Homestead: …"; failure = esc sound + toast; words are always put on the clipboard first.
- `.success`/`.info` notifications are LOG-ONLY in this app (only error/warning show a toast). Anything he must see on success needs `showPeekToast` directly (1.9.39 missed this).
- Shared helper `stopAndTranscribeLiveRecording` now used by `/claim` too (claim behaviour unchanged).
- Installed locally (Release build, re-signed with "Whisper Village Signing"), no GitHub release/appcast, same as 1.9.32–1.9.38.
- The notch bar must NEVER be wider than 145pt (NotchRecorderPanel sizes the window for 145). 1.9.39/40 made the recording bar 174pt; the window grew 29pt right and the idle history button sat half under the camera notch. 1.9.41 fits the house in 145 by hiding the ⌥ hint while recording and tightening spacing.
- Real notch on this Mac (15" Air, 1710pt wide): 763–948pt (`auxiliaryTopLeftArea`/`RightArea`); `safeAreaInsets.left` is 0 so the app's own notch width is the 200 fallback.
- NEVER live-mic test on Josh's Mac: a test picked up a private room conversation and delivered it. Prove with Josh saying the phrase himself.

---

## [2026-01-23 10:00] Pause/Resume Transcription (v1.9.24)

**Achievement:** Full pause/resume during recording. Pause transcribes immediately, stores segment. Resume starts fresh. Hotkey finalizes all segments joined with newlines.

### Implementation
- New `RecordingState.paused` state in the state machine
- `pauseRecording()`: stops audio, transcribes current buffer via fast path (interim) or fallback (full transcribe), appends to `pausedSegments[]`
- `resumeRecording()`: starts fresh recorder + streaming, preserves accumulated segments
- `toggleRecord()` from paused: concatenates all segments with `\n`, applies word replacements/ML cleanup, pastes
- Multiple pause/resume cycles work — each appends a segment

### UI
- Stacked vertical buttons in notch left section: pause/play on top, stop (discard) on bottom
- Compact rounded rectangle container, ~18px wide
- Paused state: muted orange gradient (dimmer than recording), no audio-reactive animation
- Timer freezes while paused, resumes on play
- Peek button visible during paused state — shows ALL accumulated segments + current

### Shortcuts
- Removed redundant "Send" shortcut (double-tap hotkey already does paste+Enter)
- Added configurable "Pause/Resume" shortcut (unbound by default, set in Settings > Shortcuts)
- Peek shortcut also works during paused state

### Key Decisions
- Concatenate WORDS not audio (avoids audio stitching complexity)
- Transcribe on pause (not at end) — locks in text immediately
- Newline-separated segments (not space) — preserves pause as visual break
- Stop button = discard all (not finalize)
- Format mode / Command mode: show X cancel button instead of pause (keep those flows simple)

---

## [2026-01-22 16:45] Status Bar Toggle in Notch

**Achievement:** Added a quick-hide chevron button inside the notch bar to toggle session dots + summary panel visibility without going to Settings.

- Chevron button (`chevron.up.circle` / `chevron.down.circle`) in the right section of the notch
- Only visible when session dots are enabled and iTerm tabs exist
- Hides/shows both session dots and summary panel with smooth animation
- State persists via `@AppStorage("SessionBarHidden")` across restarts
- Idle section width bumped from 34px to 62px to fit both the toggle and link icons
- Settings toggle remains as global enable/disable; notch button is the immediate show/hide

---

## [2026-01-22 14:30] Claude Code Session Status Dots & Click-Through Fix (v1.9.20-1.9.22)

**Achievement:** Major feature release adding Claude Code session integration to the notch UI.

### New Features
- **Session Status Dots** - Live indicators below notch showing Claude Code sessions (yellow=working, green=waiting, gray=idle)
- **Session Summary Panel ("Mini TV")** - Shows 8-10 word summaries of what you asked and what Claude did
- **Click session cards** to switch iTerm tabs instantly
- **Active tab highlighting** - Border highlights which session corresponds to current Space

### Click-Through Transparency Fix
**Problem:** The 200pt tall notch window was blocking ALL clicks/scrolls in the center column of the screen, even on transparent areas.

**Broken approaches tried:**
- `ignoresMouseEvents` toggle based on mouse position - doesn't work (global on/off, no regional control)
- Pixel-based hit testing - SwiftUI layers don't render transparency correctly for sampling

**Working solution:** Proper `hitTest(_:)` override in `ClickThroughHostingView`:
- Do NOT set `ignoresMouseEvents` anywhere
- Override `hitTest(_:)` to return `nil` for areas outside clickable regions
- Use `.clickableRegion(id:)` view modifier to register clickable views
- `ClickableRegionsStore` singleton tracks named regions in window coordinates

**Key insight:** `hitTest(_:)` is THE mechanism macOS uses for ALL mouse events (clicks, scrolls, hovers). Returning `nil` tells macOS "no view here, check windows below."

### Bug Fixes
- **AppleScript thread safety crash** - Added `NSLock` to serialize all AppleScript calls (NSAppleScript is not thread-safe)
- **Session matching** - Now prefers most recently updated session when multiple match (fixes GiveGrove showing stale status)
- **Double-tap send delay** - Increased from 400ms to 850ms for Claude Code terminal reliability

### Files Added
- `ClaudeSessionManager.swift` (597 lines) - Session tracking & iTerm integration
- `ClaudeSessionDotsView.swift` (571 lines) - UI components for session display
- `ClickThroughHostingView.swift` - Proper click-through implementation
- `scripts/dev.sh` - Development build script

### Settings Integration
- Session Summaries install button installs hooks that enable status updates
- Session Status Dots and Summary Panel toggles are disabled until hooks installed

---

## [2026-01-22 12:00] Pause/Resume Transcription - Research Complete

**Research only - not implemented yet.**

### Proposed Implementation
- **Pause**: Transcribe current audio → store TEXT (not audio) → stop audio engine
- **Resume**: Start fresh recording → keep pending text chunks
- **Stop**: Concatenate all stored text + current transcription → paste

### State Machine Changes
Add `paused` to `RecordingState` enum, add `pausedTextChunks: [String]` accumulator.

### Hotkey Design (Recommended)
Same hotkey cycles:
- Tap while idle → Start
- Tap while recording → Pause (transcribes & stores)
- Tap while paused → Resume (fresh recording)
- Tap while recording → Stop (concatenates all)

### Key Code Locations
- `WhisperState.swift` - Add `.paused` state, new methods
- `HotkeyManager.swift` - Handle paused state transitions
- `NotchRecorderView.swift` - Paused visual state (amber, pause icon)

### Edge Cases Identified
- Empty transcription on immediate pause (don't add empty strings)
- Cancel while paused (clear chunks)
- Multiple pause/resume cycles (array naturally accumulates)

---

## [2026-01-17 10:30] Live Preview Box Off-Screen Fix (v1.9.11)

**Achievement:** Fixed live preview box not appearing on multi-monitor setups.

**Root Cause:** User (Dylan) had saved LiveBox position at Y=-34 from a previous monitor arrangement. When monitor layout changed, the box was positioned off-screen at Y=-216.

**Fix:**
- Added `clampToVisibleScreen()` function in `NotificationManager.swift`
- Checks if window overlaps ANY screen's visible frame
- If completely off-screen, resets to center of main screen and clears invalid saved position
- Logs when position reset occurs for debugging

**Also Fixed:** Restored `secrets.plist` which was lost during VoiceInk→WhisperVillage rename (was gitignored, not in repo). Feedback buttons now work again.

---

## [2026-01-17 09:45] Enhanced Debug Logging for Live Preview (v1.9.10)

**Achievement:** Added comprehensive debug logging to diagnose live preview issues.

**New Debug Sections:**
- **LIVE PREVIEW STATE** - Saved position (X, Y), opacity
- **DISPLAY INFO** - Screen count, sizes, visible frames, top inset (notch indicator)
- **CURRENT MODEL** - Actual transcription model in use

**New Streaming Logs:**
- `📦 Live Preview Check:` at recording start (shows isLivePreviewEnabled, livePreviewStyle, isLivePreviewBoxMode)
- `📦 showLiveBox() ENTER/EXIT` with fittingSize, positioned coordinates, opacity

**Lesson Learned:** When debugging UI issues, log the actual computed positions and screen geometry - settings alone don't tell the full story.

---

## [2026-01-16 14:00] HUD Go Command - Multi-Pane Dev Environment Setup

**Achievement:** Created `hud go` workflow for GiveGrove that sets up entire dev environment with one command.

**How It Works:**
- `.hud/go.sh` script in repo root
- Uses AppleScript to control iTerm2 pane splits
- Signal file pattern (`/tmp/givegrove-reauth-done`) for blocking commands

**Critical Gotcha Documented:**
- All pane splits MUST happen in ONE `osascript` call
- Multiple osascript calls lose pane references → splits from wrong pane
- Solution: Create all panes at once, use signal file for blocking auth

**GiveGrove Layout:**
```
┌─────────────────────────────────────────────────────────────┐
│                          HUD                                 │
├──────────────┬──────────────┬──────────────┬────────────────┤
│   Reauth     │  GiveGrove   │  GiveGrove   │  Ticketing API │
│  (auxiliary) │   Frontend   │  Functions   │   Functions    │
└──────────────┴──────────────┴──────────────┴────────────────┘
```

**Files:**
- `/Users/joshuamullet/code/hud/README.md` - Updated with signal file pattern docs
- `/Users/joshuamullet/code/GiveGrove/.hud/go.sh` - GiveGrove dev setup script

---

## [2026-01-14 08:35] VoiceInk → WhisperVillage Rename Complete (v1.9.9)

**Achievement:** Full project rename from VoiceInk to WhisperVillage with automatic data migration for existing users.

**Changes:**
- Renamed Xcode project `VoiceInk.xcodeproj` → `WhisperVillage.xcodeproj`
- Renamed source folder `VoiceInk/` → `WhisperVillage/`
- Updated scheme name to `WhisperVillage`
- Added `DataPathMigrationService.swift` for legacy data migration
- Updated `ship-it.sh` script for new project paths
- Added `WhisperVillage/secrets.plist` to `.gitignore`

**Data Migration:**
- Old path: `~/Library/Application Support/com.prakashjoshipax.VoiceInk/`
- New path: `~/Library/Application Support/town.mullet.WhisperVillage/`
- Migration runs once on app launch, copies all data (models, history, settings files)
- Parakeet model stored directly in app support root (not in subfolder)

**Lesson Learned:**
- FluidAudio's `AsrModels` API expects model folder at app support root level
- Adding a `ParakeetModels/` subfolder broke the path logic and caused slow redownloads
- Keep model paths simple: `[appSupport]/parakeet-tdt-0.6b-v3-coreml/`

**Files Added:**
- `WhisperVillage/Services/DataPathMigrationService.swift` - One-time migration service

---

## [2026-01-13 14:30] Project-Specific Worktree Automation - Complete

**Achievement:** Worktrees now run project-specific setup scripts after creation.

**Implementation:**
- **`~/.local/bin/worktree`** - Fast bash script (not prompt-based) for instant worktree creation
- **`.claude/worktree-setup.sh`** - Per-project setup script (runs after npm install)
- **`~/.claude/commands/worktree.md`** - Updated to call setup script in Step 7
- **WorktreeManager.swift** - Added `git worktree prune` on delete failure to prevent stale references

**Features:**
- Auto-detects package manager (npm/yarn/pnpm)
- Copies .env files from main repo
- Runs project-specific setup (e.g., Playwright browser install)
- Shows elapsed time, copies cd command to clipboard
- Prunes stale worktree references automatically

**Guinea Pig:** crowne-vault with `.claude/worktree-setup.sh` for Playwright + env setup

---

## [2026-01-12 12:50] Lazy Model Download - Complete (v1.9.8)

**Achievement:** Reduced app size from 285MB to 13MB DMG (95% reduction) by moving ML models to on-demand download.

**Key Changes:**
- **CleanupModelManager.swift** - Downloads models from GitHub Releases to `~/Library/Application Support/Whisper Village/Models/`
- **CoreMLCleanupService.swift** - Refactored to use generic `MLModel` with `MLDictionaryFeatureProvider` instead of Xcode-generated typed classes
- **AICleanupModelsSection.swift** - Settings UI showing model status (Ready/Not Downloaded/Downloading)
- **Migration logic** - Existing users' models auto-copied from bundle to Application Support

**Technical Notes:**
- Models hosted at `https://github.com/joshua-mullet-town/whisper-village/releases/download/models-v1`
- Uses `URLSession.shared.download()` + `/usr/bin/unzip` for extraction
- Inference changed from typed `filler_remover().prediction()` to generic `model.prediction(from: MLDictionaryFeatureProvider)`

---

## [2026-01-12 12:30] Worktree Manager Fixes - Complete (v1.9.7)

**Achievement:** Fixed two issues from GitHub Issue #3:
1. Real-time worktree detection without restart
2. Non-blocking deletion with progress indicator

**Implementation:**
- **WorktreeFileWatcher** - GCD DispatchSource watches `~/.worktrees/` and project subdirectories
- **Background deletion** - `Task.detached` prevents UI freeze, `deletingWorktrees` set tracks state
- **UI feedback** - Spinner shows during deletion, button disabled

---

## [2026-01-12 07:35] Cancel Shortcut Exposed - Complete (v1.9.6)

**Achievement:** Added Cancel shortcut to Settings UI (was hidden code, never exposed).

**Change:** Added `ShortcutRow` for `.cancelRecorder` in `ShortcutsSection.swift`

**Behavior:**
- Default: Double-tap Escape to cancel
- Custom: Set any shortcut for instant cancel (no double-tap)

---

## [2026-01-03 15:30] Claude Summary Hooks - Complete

**Achievement:** Built session summary system that auto-generates 2-line summaries after each Claude Code response using local Ollama (Phi-3).

**Key Components:**
- **claude-summary-hooks repo** - GitHub hosted, installable via Whisper Village settings
- **UserPromptSubmit hook** - Captures prompts to `/tmp/claude-{session}-conversation.json`
- **Stop hook** - Generates summaries via Ollama, saves to `.claude/SUMMARY.txt`
- **claude-summary command** - Live streaming viewer (`~/.local/bin/claude-summary`)

**Critical Fixes:**
1. **Claude Code 1.0.65 → 2.0.76 upgrade** - Old version didn't support hooks at all
2. **Hook format** - Needed `"matcher": "*"` with nested `"hooks"` array (new format)
3. **Stdin consumption bug** - Combined stop hook needed to read stdin once and pipe to both hooks
4. **Hook coexistence** - Fixed install scripts to append to Stop array instead of replacing (Goal Mode + Summary can coexist)
5. **Settings page lag** - `updateLatestSummary()` was scanning entire ~/code directory. Fixed by checking only known paths + added curl timeout for Ollama check.

**Files:**
- `github.com/joshua-mullet-town/claude-summary-hooks` - Standalone repo with install.sh
- `SummaryHookManager.swift` - Clones repo and runs installer (like GoalModeManager pattern)

---

## [2026-01-02 09:55] Interactive Button Feedback - Complete

**Achievement:** Added visual feedback to worktree action buttons to make them feel interactive and clickable.

**Implementation:**
- **WorktreeActionButton** component with hover and click effects
- **Hover effects:** Background highlight (`Color.primary.opacity(0.1)`) and cursor change to pointing hand
- **Click effects:** Scale down to 0.95 and color opacity to 0.6 when pressed
- **Smooth animations:** 0.1s for hover, 0.05s for press with ease-in-out timing

**Technical Details:**
- Added custom `pressEvents` view modifier using `DragGesture` for proper press/release detection
- Uses `NSCursor.pointingHand.push()` and `NSCursor.pop()` for cursor feedback
- Fixed naming conflict by renaming ClaudeCodeSection's button to `WorktreeCommandButton`

**Files Modified:**
- `VoiceInk/Views/Recorder/NotchRecorderView.swift:802-854` - Added WorktreeActionButton component and pressEvents extension
- `VoiceInk/Views/Settings/ClaudeCodeSection.swift:1055` - Renamed to WorktreeCommandButton to avoid conflict

**User Experience:** Buttons now provide clear visual feedback when hovering and clicking, making them feel more responsive and interactive as requested.

---

## [2026-01-02 09:15] Frictionless Worktree Management - Complete

**Achievement:** Built complete worktree management system with Claude Code slash command integration and Whisper Village notch UI.

**Components:**
- **Slash command** (`/worktree`) - Installable from Whisper Village settings, creates worktrees in `~/.worktrees/`
- **WorktreeManager.swift** - Service that scans `~/.worktrees/` and manages worktree operations (copy path, delete)
- **Notch integration** - Tree icon appears in notch when worktrees exist, shows panel with all worktrees grouped by project
- **Settings integration** - WorktreeCommandRow in ClaudeCodeSection with install/uninstall capability

**Key Design Decisions:**
- Global worktree location: `~/.worktrees/<project>/<branch>/` (avoids gitignore, centralized management)
- Embedded slash command content in app (simpler than Goal Mode's GitHub repo approach)
- Metadata files (`.worktree-meta.json`) for UI tracking with project, branch, created date, etc.
- Notch-first UI (user specifically requested icon in notch, not menu bar)
- Copy path to clipboard functionality for easy `cd` operations

**Technical Implementation:**
- WorktreeCommandManager handles install/uninstall of `~/.claude/commands/worktree.md`
- WorktreeManager scans directories and reads metadata on app startup and panel open
- NotchRecorderView shows tree icon only when `isIdleState && worktreeManager.hasWorktrees`
- WorktreeNotchPanel provides scrollable list with copy/delete actions per worktree

**User Workflow:**
1. Install worktree command from Whisper Village settings
2. Use `/worktree branch-name` in Claude Code to create worktree
3. Tree icon appears in notch (when idle)
4. Click icon to see all worktrees, copy paths, or delete unwanted ones

---

## [2025-12-31 ~10:30] Goal Mode for Claude Code - Complete

**Achievement:** Built autonomous goal-driven loop system for Claude Code. Define a goal with verification criteria, Claude works until done or stuck.

**Components:**
- **GOAL.md template** - Status, Max iterations, Objective, Verification, Evidence, Notes sections
- **Stop hook** (`goal-stop.sh`) - Validates anatomy, enforces state machine, injects status-specific prompts
- **Slash command** (`/goal`) - Guided goal creation flow
- **Whisper Village integration** - Claude Code settings section with install/uninstall and info popover

**State Machine:**
```
PENDING → IMPLEMENTING → VERIFYING → DONE
              ↓              ↓
            STUCK          STUCK
```

**Key Design Decisions:**
- Evidence required before DONE (prevents optimistic false completion)
- Notes section for per-iteration progress logging
- Max iterations as safety limit
- Inspired by Ralph Wiggum's stop hook pattern (ignores `stop_hook_active` flag)

**Repo:** https://github.com/joshua-mullet-town/goal-mode

**Files Created:**
- `~/code/goal-mode/` - Full package with install.sh
- `VoiceInk/Views/Settings/ClaudeCodeSection.swift` - Settings UI with status, install/uninstall, info popover

---

## [2025-12-31 ~08:30] Custom Browser MCP Extension - Completed

**Achievement:** Built custom Chrome extension + MCP server for browser automation with file upload support.

**Why:** BrowserMCP doesn't support file uploads and is closed-source. Needed file uploads for testing bulk import features.

**Result:** Working MCP server at `~/code/bronco-browser/` that can:
- Navigate, click, type in browser tabs
- Upload files to file inputs
- Connect to existing browser sessions (inherits auth/cookies)

---

## [2025-12-26 ~14:00] Terminal HUD / Overlay - Completed via iTerm2 Native Feature

**Achievement:** Wanted floating terminal overlay for Claude Code sessions. Built custom solutions, then discovered iTerm2 already has this built-in.

### What We Tried (Abandoned)

1. **Terminal Overlay (Content Mirroring)**
   - Python daemon bridging iTerm2 API ↔ Swift app
   - Session discovery, content streaming, input sending
   - Floating NSPanel with opacity, font size, theme colors
   - Per-character styling with ScreenStreamer
   - **Why abandoned:** Was heading toward rebuilding iTerm features

2. **iTerm Visibility Control (AppleScript)**
   - AppleScript to show/hide iTerm window
   - Fn key hold detection for temporary visibility
   - Fn double-tap for "sticky" mode
   - **Why abandoned:** AppleScript can't bring window to front without stealing focus

### The Solution: iTerm2's Native Hotkey Window

iTerm2 has a built-in feature that does everything we wanted:
- **Floating window** - stays on top without stealing focus
- **Configurable transparency** - built-in opacity slider
- **Double-tap modifier** - summon/dismiss with Control, Option, etc.
- **Auto-hide** - when you click elsewhere

**Setup:** iTerm2 → Settings → Keys → Hotkey → Create a Dedicated Hotkey Window

### Key Lesson

Before building custom solutions, check if the tool you're integrating with already has the feature built-in. iTerm2's Hotkey Window is battle-tested and handles all the edge cases we were fighting (focus, transparency, floating).

### Files Cleaned Up

- Simplified `DeveloperSection.swift` - now just shows setup tips for iTerm2 Hotkey Window
- Removed custom ITermController code and Fn monitoring from settings UI
- Updated PLAN.md to mark this as completed

---

## [2025-12-23 14:45] Notch UI Improvements

**Achievement:** Added visual indicators to notch recorder for better UX.

### DEV Badge
- Small yellow "DEV" badge in upper-left corner of notch
- Only shows in dev builds (bundle ID ends with `.debug`)
- Helps distinguish which app started the recording

### Hotkey Symbol
- Shows current hotkey symbol (⌥, ⌃, ⌘, fn, ⇧) between X button and timer
- Reminds user which key to press to end recording
- Added `symbol` property to `HotkeyManager.HotkeyOption`

### Peek Button Visibility Fix
- **Old logic:** Only show when `previewStyle == "ticker"`
- **New logic:** Show UNLESS `(livePreviewEnabled && previewStyle == "box")`

| Live Preview | Style  | Peek Button |
|--------------|--------|-------------|
| OFF          | any    | YES         |
| ON           | ticker | YES         |
| ON           | box    | NO          |

### Files Modified
- `VoiceInk/HotkeyManager.swift` - Added `symbol` property to HotkeyOption
- `VoiceInk/Views/Recorder/NotchRecorderView.swift` - DEV badge, hotkey display, peek button fix

---

## [2025-12-23 13:55] v1.9.4 Shipped - Feedback to Slack

**Achievement:** Shipped v1.9.4 with full feedback-to-Slack integration.

### What Changed
- **Bug reports** → Slack #feedback channel (was email)
- **Feature requests** → Slack #feedback channel (was email)
- **Debug logs** → Slack #debug-logs channel (unchanged)
- All webhook URLs moved to `secrets.plist` (gitignored)

### Secrets Pattern
All Slack webhooks now loaded from `secrets.plist`:
- `CrashWebhookURL` - crash reports
- `DebugLogsWebhookURL` - debug logs
- `FeedbackWebhookURL` - bug reports + feature requests

Pattern: `Bundle.main.path(forResource: "secrets", ofType: "plist")`

### GitHub Secret Scanning Fix
Had to `git reset --soft` to remove old commit with hardcoded webhook URL. GitHub push protection blocked until secret was removed from history.

### Files
- `VoiceInk/secrets.plist` - actual webhooks (gitignored)
- `VoiceInk/secrets.plist.example` - template with placeholders
- `VoiceInk/Views/Metrics/FeedbackSectionView.swift` - standalone component
- `VoiceInk/Services/DebugLogCollector.swift` - loads from secrets.plist

---

## [2025-12-23 ~15:00] Dashboard Feedback Section

**Achievement:** Replaced single debug logs button with full feedback section at bottom of Dashboard.

### New Feedback Section
- **Report a Bug** - Popover with text editor → Slack
- **Request Feature** - Popover with text editor → Slack
- **Send Debug Logs** - Popover with optional email → Slack
- **Email contact** - Visible joshua@mullet.town with click-to-copy

### Design
- "HELP US IMPROVE" header
- Three cards with hover effects
- Color-coded icons (red bug, yellow lightbulb, blue docs)
- Moved to bottom of Dashboard (was in TimeEfficiencyView)

### Files
- `VoiceInk/Views/Metrics/FeedbackSectionView.swift` - Standalone component
- `VoiceInk/Views/Metrics/MetricsContent.swift` - Added FeedbackSectionView at bottom
- `VoiceInk/Views/Metrics/TimeEfficiencyView.swift` - Cleaned up, removed feedback code

---

## [2025-12-22 ~14:00] Debug Logs Feature - Remote Troubleshooting

**Achievement:** Added "Send Debug Logs to Joshua" button in Settings for remote user troubleshooting.

### What It Does
- Collects app version, macOS version, RAM, processor info
- Captures all relevant UserDefaults settings
- Grabs last 100 lines from streaming.log
- Posts to #debug-logs Slack channel with user's name (optional)
- Fallback: Copy to clipboard button

### Files Created
- `VoiceInk/Services/DebugLogCollector.swift` - Collector service with Slack webhook posting
- `VoiceInk/Views/Settings/SendDebugLogsSection.swift` - UI in Settings

### Location in App
Settings → scroll to "Having Issues?" section (above Data & Privacy)

---

## [2025-12-22 ~11:30] Settings Consolidation - Voice Engine Killed

**Achievement:** Removed Voice Engine sidebar item, consolidated all settings into one place. Added fast AI providers (Groq, Cerebras).

### What Changed
- **Killed Voice Engine page** - Was overly complex with Local/Cloud/Custom tabs
- **Added TranscriptionModelSection** - Simple dropdown in Settings for model selection
- **Enhanced AI Polish** - Now supports multiple providers (Groq, Cerebras, OpenAI)
- **Groq is default** - 15-25x faster than OpenAI for AI Polish

### New Settings Structure
```
Settings
├── Transcription (NEW - model dropdown + language)
├── Shortcuts
├── AI Polish (ENHANCED - multi-provider)
├── Command Mode
├── Recording Feedback
├── Live Preview
├── Auto Formatting
├── Visual
├── General
└── Data & Privacy
```

### Files Changed
- `VoiceInk/Views/Settings/TranscriptionModelSection.swift` - NEW: Simple model selector
- `VoiceInk/Views/Settings/FormatWithAISection.swift` - Added AIPolishProvider enum, Groq/Cerebras support
- `VoiceInk/Services/LLMFormattingService.swift` - Now uses selected provider/model
- `VoiceInk/Views/Settings/SettingsView.swift` - Added TranscriptionModelSection
- `VoiceInk/Views/ContentView.swift` - Removed Voice Engine from ViewType enum

### AI Polish Providers
| Provider | Speed | Default Model |
|----------|-------|---------------|
| Groq (default) | Fast | llama-3.3-70b-versatile |
| Cerebras | Fastest | llama-3.3-70b |
| OpenAI | Standard | gpt-5-mini |

---

## [2025-12-22 ~10:30] Install Script - POLISHED

**Achievement:** Redesigned install.sh to be visually exciting and professional.

### Features
- ASCII art header with Whisper Village logo
- Random fun taglines on each run
- Feature highlight box showing value props
- Step-by-step progress with clear indicators (STEP 1, STEP 2, STEP 3)
- Animated spinner with rotating fun messages during download
- Graceful error handling for permission issues (shows sudo command)
- Celebration animation on success
- Pro tips and next steps box

### Technical Fixes
- Color codes: Changed from `RED='\033[...'` to `RED=$(printf '\033[...')` for curl pipe compatibility
- Changed all `echo -e` to `printf` with `\n` for cross-shell compatibility
- Escaped `%` as `%%` in printf strings ("100% private")
- Handles old app owned by different user gracefully

### File
- `install.sh` - Complete rewrite for better UX

---

## [2025-12-21 ~15:30] Command Mode - COMPLETE

**Achievement:** Voice-activated system navigation. Start recording, say a command, hit Command Mode shortcut → immediately stops and executes.

### How It Works
1. Start normal recording with main hotkey
2. Say command: "terminal", "Chrome", "second terminal tab"
3. Hit Command Mode shortcut (e.g., ⌘⇧C)
4. Recording stops immediately → Ollama interprets → AppleScript executes

### Flow (Single Action)
- Shortcut triggers `triggerCommandMode()` which:
  - Captures current `interimTranscription`
  - Stops all recording (streaming, audio engine)
  - Sends to Ollama for interpretation
  - Executes via AppleScript (focusApp, focusTab)
  - Plays success/error sound

### Files Created
- `VoiceInk/Views/Settings/CommandModeSection.swift` - Settings UI with enable toggle, shortcut, Ollama status indicator

### Files Modified
| File | Changes |
|------|---------|
| `HotkeyManager.swift` | Added `.commandMode` shortcut, handler calls `triggerCommandMode()` |
| `WhisperState.swift` | Added `isInCommandMode`, `isCommandModeEnabled` properties |
| `WhisperState+UI.swift` | Added `triggerCommandMode()`, `executeCommandModeTranscription()`, AppleScript helpers |
| `NotchRecorderView.swift` | Added orange gradient for command mode, ⌘ icon indicator |
| `SettingsView.swift` | Added CommandModeSection to settings |

### Key Design Decisions
- **One action**: Shortcut immediately stops and executes (no extra step to stop)
- **Single command**: One command per activation, keeps it simple
- **Reuses existing code**: `OllamaClient.interpret()`, AppleScript helpers from old Jarvis

### Slack Navigation - Explored, Deferred
Researched Slack deep linking (`slack://channel?team=X&id=Y`). Requires:
- User OAuth Token (xoxp-...) with `channels:read`, `users:read` scopes
- Per-workspace installation (each org needs separate token)

Not worth the complexity for single-workspace use. Core Command Mode works great for apps/tabs.

---

## [2025-12-21 ~02:00] Settings Reorganization - COMPLETE

**All settings work is done.** Scooped from PLAN.md.

### Summary of All Changes
- **AI Polish** (renamed from "Format with AI") - dedicated section with GPT-5 model picker, cost tracking
- **Default behavior** - basic cleanup if no instructions given
- **Parakeet V3** - auto-downloads and sets as default for new users
- **Mini recorder** - forced migration to notch, picker removed
- **Voice Engine** - simplified, Parakeet recommended with green badge
- **About page** - "offline-first with optional cloud power" messaging
- **Removed** - Hotkey 2, Retry, Cancel Shortcut, Middle-Click, Recorder Style picker

### Deferred Cleanup (not blocking)
- Mini recorder code still exists (MiniRecorderView.swift, MiniWindowManager.swift, etc.)
- Can delete in future pass - UI is hidden, no user impact

---

## Project Facts

**App Name:** Whisper Village (rebranded from VoiceInk)
**Current Version:** v1.9.0
**Platform:** macOS
**Distribution:** GitHub Releases + Sparkle auto-updates
**DMG Size:** ~254MB (includes ~126MB CoreML models per model)

---
