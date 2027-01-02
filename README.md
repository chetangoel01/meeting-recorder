# Meeting Recorder

Meeting Recorder is a native macOS utility that notices when a call starts, records both sides of it, and turns each meeting into a Markdown note: a speaker-attributed transcript plus an LLM-written summary, decisions, action items, and open questions, filed into folders. Its live controls expand beside the MacBook camera, or are a system Live Activity on macOS 27.3 and later.

<p align="center">
  <img src="docs/screenshots/notch-prompt.png" width="560" alt="Notch prompt asking to record a detected Google Meet call"><br>
  <img src="docs/screenshots/notch-recording.png" width="520" alt="Recording state with elapsed time, mic and call-audio toggles, and stop button"><br>
  <img src="docs/screenshots/library.png" width="760" alt="The library: folders on the left, and every meeting with its day, its length and two lines of its notes">
</p>

The app icon uses the same visual language as the overlay: a light blue waveform wrapped around a coral recording dot on a warm, friendly background. The complete macOS icon set lives in the asset catalog.

An iPhone app does the same for meetings in a room: it records with the microphone, transcribes, writes notes, and shares them with the Mac through iCloud Drive. See [On the iPhone](#on-the-iphone).

There is no bot participant, hosted backend, or subscription. The app stores the OpenRouter key in Keychain and keeps meeting audio locally until transcription succeeds. Transcription and notes both run through the user's own OpenRouter account.

## Install

With [Homebrew](https://brew.sh):

```bash
brew install chetangoel01/tap/meeting-recorder
```

Later releases arrive with `brew upgrade meeting-recorder`.

Or grab the latest signed and notarized DMG from [Releases](https://github.com/chetangoel01/meeting-recorder/releases), open it, and drag Meeting Recorder into Applications. If you launch it from the wrong place, the app offers to move itself.

The first time you open it, a welcome window explains what the app needs and asks for each thing when you press its button: the microphone, system audio, and your [OpenRouter](https://openrouter.ai) account, which you connect in the browser or with an API key. Calendar and notifications are optional. Transcribing a one-hour meeting costs a few cents, and writing its notes well under a cent. Settings shows the current estimate for the models you choose.

## Current scope

**Noticing calls**

- Detects Zoom, Microsoft Teams, Webex, and FaceTime native clients. Audio helper processes are folded into one stable client identity so a single call cannot queue duplicate prompts.
- Treats sustained, simultaneous microphone and output activity in any installed web browser as a possible web meeting. Browser helper processes are mapped back to their host app; the device-level fallback is limited to the frontmost browser while it is also producing audio.
- Optionally asks when a calendar event with a Google Meet, Zoom, Teams, Webex, or FaceTime link begins, even before the call uses any audio. The event names the recording and lists who was there.
- Follows the call it records. Twenty seconds after the call app has stopped using audio it asks whether to stop, and after two more quiet minutes without an answer it stops by itself. **Keep Recording** turns that off for the rest of the meeting.
- Offers a second call that starts during a recording in the menu, where it can be recorded instead.

**Live controls**

- Shows the live moments beside the camera: the question, the recording with its time, microphone switch and Stop, the end of the call, and that the recording is saved. A running recording tucks itself to a red dot and the time, and opens while the pointer rests on it. Drag upward to tuck it right away, or to dismiss anything else.
- On macOS 27.3 and later the same moments run as a system Live Activity: in the Dynamic Island on MacBook Pros that have one, and in the menu bar on every other Mac. Opened in the Dynamic Island, it also has a switch for the call audio. The overlay beside the camera stays for earlier macOS, for anyone who turns **Show a Live Activity** off in Settings, and for the times macOS won't start an activity (it normally has to be started while the app is in front).
- Runs on Macs without a camera housing. The overlay is off there from the start, because the middle of the menu bar belongs to app menus. Notifications ask instead, or the overlay hangs from the top of the screen when **Ask at the Top of the Screen** is on.
- The menu bar icon shows what the app is doing: a waveform at rest, in red while recording (with the time when nothing else on screen shows it), and filling up while a meeting is transcribed and its notes are written. It becomes a phone while a call waits for an answer, and has a warning when only you can fix something. The menu starts with what is happening now.
- Starts and stops from Spotlight, Shortcuts, and Siri ("Start recording with Meeting Recorder"), and from a **Record Meeting** control in Control Center on macOS 27.3 and later, which can also be kept in the menu bar.

**Recording**

- Records what the other apps play through a Core Audio process tap, and your side from the microphone, each into two-minute M4A chunks that survive a crash. Your screen isn't involved, so macOS asks for system audio only and goes on showing notifications.
- Each side reconnects by itself. Headphones that come or go in the middle of a call interrupt only the side that changed, and only for a moment.
- The microphone and the call audio can each be left out of the recording while it runs.
- Asks before quitting during a recording, and saves it without asking when the Mac logs out or shuts down.

**Transcripts and notes**

- Transcribes the microphone and call-audio tracks separately when both sides spoke, interleaving them turn by turn into timestamped **Me** / **Them** blocks using Whisper's segment timestamps (or at two-minute granularity when the model returns none). Chunks are uploaded as compact 16 kHz mono audio, several at a time. Near-silent chunks are dropped before upload so Whisper cannot hallucinate filler on them. Single-source recordings fall back to a plain combined transcript in eight-minute chunks.
- Writes notes after every transcription (optional, on by default): a detailed narrative summary, key details, decisions, action items, and open questions, plus a short title and a folder. The instructions are fully editable in Settings: change the sections, tone, language, or detail level, and titles and folders keep working regardless. When the notes fail, the transcript is still there, with the reason and a way to try again.
- Writes the notes of any meeting again after you changed the instructions or the model. The title and folder you chose are never overwritten.
- Works in the background, one meeting at a time, and continues after a relaunch. A meeting that can't be finished says why, offers the step that fixes it (sign in, add credits, choose another model), and can be tried again.

**The library**

- Opens from the Dock, Finder, or Spotlight like any app, and has its icon in the Dock and its menus in the menu bar while it is open.
- Opens with all meetings at a glance. Each is one row by week, with its day, its length and how its notes begin. What needs attention and what is in progress come first.
- Has the folders in the sidebar, and searches titles, transcripts, and notes.
- Shows an open meeting with the other meetings on the left and its transcript on the right, as far as the window is wide enough. Action items can be ticked, and the change is written to the note's file.
- Plays a meeting whose audio was kept (**Keep Audio** in Settings). The line that is being said is marked, and a click on a line plays from there.
- Has a card on top while something is recorded: the time, the sound, both sides to switch off and on, and room for your own notes. Each line keeps the time it was begun. They are kept word for word under **My notes**, and the summary takes them into account.
- Shows a week of meetings at their hours under **Days**.
- Shares and copies notes as formatted text, or copies them as Markdown.
- Renames meetings and folders and moves meetings between folders. Deleting a folder moves its meetings to Unfiled instead of deleting them.
- Takes a meeting that needs no transcript off the list and leaves its audio alone (**Remove and Keep Audio**). Finder shows where it is, and importing it brings the meeting back.
- Shows the recorded time, length, source app, folder, attendees, and total OpenRouter cost of a meeting behind its Info button.
- Imports existing meetings: an audio or video file runs through transcription and notes; a `.txt` or `.md` transcript goes straight to its notes. Import from the menu bar, the button at the bottom of the sidebar, File > Import Meeting (Cmd-O), or by dropping files onto the window.
- Works from the keyboard: Cmd-N starts a recording, Cmd-F searches, Cmd-1 and Cmd-2 switch between Meetings and Days, the arrow keys go from meeting to meeting, Return opens one, Space plays it, Esc goes back, and Delete moves the selected meeting to the Trash.

**Files**

- Stores each meeting as two Markdown files: the note (frontmatter and notes) and a linked `.transcript.md` sibling, in `~/Library/Application Support/Meeting Recorder/Transcripts` with one subdirectory per folder. Notes created by older versions load unchanged.
- Optionally links an Obsidian vault: a "Meetings" symlink inside the vault points at the meeting library, so Obsidian's navigation, search, and backlinks work on the real notes, with one source of truth and no exported copies that drift. Linked meetings get an Open in Obsidian action; a pre-existing exported-copies folder is moved aside, never deleted. (Symlinked folders don't sync to Obsidian mobile.)
- Optionally keeps the notes in iCloud Drive (**Keep Notes in iCloud Drive** in Settings), where the iPhone app reads and writes the same files. The notes that were on the Mac move there, and a copy of each stays in `Before iCloud` next to the recordings. An Obsidian vault that was linked is linked to the new place. Turning it off copies everything back.
- Retains source audio after any recording or transcription failure.

## On the iPhone

The iPhone app looks and works like the Mac's library, with a red button that records.

- Records with the microphone, also while the iPhone is locked or another app is in front. It can't record phone calls or calls in other apps, because iOS gives no app their sound.
- Shows a Live Activity while it records, on the Lock Screen and in the Dynamic Island, with the time and buttons to pause and stop.
- Tapping the running recording, in the app or in the Live Activity, opens a page to write on. What you type is kept word for word under **My notes**, and the summary takes it into account.
- Pauses and resumes. When a phone call takes the microphone, the recording pauses by itself and goes on afterwards.
- Starts and stops from Control Center, the Lock Screen, the Action button, Siri, and Shortcuts.
- Transcribes and writes notes with the same OpenRouter models and instructions as the Mac. It finishes in the background when iOS allows it, and otherwise the next time it is opened.
- Names recordings after calendar events, once **Use My Calendar** is on.
- Imports audio, video and transcripts from Files or another app's share sheet.
- Lists the meetings by day, each with its time and length, and searches their names, notes and transcripts. The three dots show one folder, or a calendar. Action items can be ticked in a meeting, and the change is written to the note's file.
- Plays recordings whose audio was kept. A tap on a passage of the transcript plays it from there, if the transcription model returns times.
- Keeps notes in iCloud Drive from the start. Recordings, the queue and the OpenRouter key never leave the iPhone, except for the audio and transcript sent to OpenRouter.

A recording that iOS cuts off, or a crash, loses nothing that was said until then: the next launch finds the file and goes on with it.

## Requirements

- macOS 15 or later. The Live Activity and the Control Center control need macOS 27.3.
- iOS 26 or later for the iPhone app.
- Xcode 27.3 or later to build it, for the macOS 27.3 SDK.
- An OpenRouter account with credits.

The default transcription model is `openai/whisper-large-v3` and the default model for notes is `deepseek/deepseek-v4-pro`. Settings lists OpenRouter's current models with what each costs per hour of meeting. If OpenRouter withdraws the chosen model, the meeting says so and offers **Choose a Model…**.

## Build and run

1. Open `MeetingRecorder.xcodeproj` in Xcode.
2. Select the MeetingRecorder scheme and your Mac as the destination.
3. The project uses the owner's Apple Development team so macOS privacy grants persist across local updates. Choose your own Development Team under Signing & Capabilities if you build it on another account. A build without a team records like any other, but macOS doesn't run its actions in Spotlight and Shortcuts or its control in Control Center.
4. iCloud Drive needs a provisioning profile with the container `iCloud.com.chetangoel.MeetingRecorder`, which Xcode makes for the owner's team. On another account, set **Code Signing Entitlements** of the MeetingRecorder target to `MeetingRecorder/Resources/MeetingRecorder-NoCloud.entitlements`; macOS doesn't open the app otherwise. Everything but the iCloud setting works the same.
5. Build and run.
6. Follow the welcome window. A permission that was refused before opens the matching pane in System Settings instead.
7. Leave **Open at Login** on so meeting detection is always running.

For the iPhone app, select the MeetingRecorderPhone scheme and an iPhone.

To look around with made-up meetings, install a second app beside it. It has no iCloud, needs no OpenRouter account, and its transcripts and notes are always the same made-up ones. The made-up part is only compiled with `DEBUG`, and `Release` makes it as smooth as the real app:

```sh
xcodebuild -project MeetingRecorder.xcodeproj -scheme MeetingRecorderPhone -configuration Release -destination 'generic/platform=iOS' -allowProvisioningUpdates \
  SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG PHONE_APP_ID=com.chetangoel.MeetingRecorder.iOS.samples PHONE_APP_NAME='Sample Meetings' CODE_SIGN_ENTITLEMENTS=
```

The question appears when a supported native client starts audio activity, when a browser has sustained microphone and output activity, or when a calendar event with a call link begins. **Don't Record** answers it until that call ends.

A browser meeting that begins muted, or before anyone else speaks, is only noticed once both microphone and output are active. The calendar covers those.

## Privacy and consent

The app never records automatically. While it records, the menu bar icon is a red waveform, and the overlay or the Live Activity shows a red light, also when it is tucked away. You are responsible for obtaining any consent required in your location and by the meeting participants.

Recordings and notes stay on this Mac, except for the audio sent to OpenRouter for transcription and the transcript sent there for the notes, along with anything you typed during the meeting. With **Keep Notes in iCloud Drive** on, notes and transcripts are also in your iCloud Drive, which Apple encrypts end to end only with Advanced Data Protection. The audio is deleted once it is transcribed unless **Keep Audio** is on. The OpenRouter key is kept in the Keychain. Signing in uses OpenRouter's own page in your browser, and the key it returns goes straight into the Keychain.

## Reliability behavior

- A meeting that can't be transcribed keeps its audio and stays in the library under Needs Attention with the reason, in the menu, and as a notification. Adding a working key continues the meetings that failed because of the old one.
- The app does not show a recording until the call's audio arrives. If one side goes missing later, the recording goes on with the other, says so, and picks the missing one up again when it's back. If both are gone, what was recorded until then is kept and you decide whether to transcribe it.
- macOS doesn't tell an app that it may not record system audio. The app just receives silence, like in a call where nobody speaks. So when nothing has been heard, Meeting Recorder plays a tone too low and too quiet to notice and checks that it arrives. If it doesn't, the recording says so right away and offers the setting that helps.
- Before transcription, the span of audio actually captured is checked against the visible recording timer. A silent early cutoff is reported as a failure instead of being uploaded as if it were complete.
- If the captured chunks cannot be merged into one file, every chunk is kept and the next launch recovers the whole meeting.
- Recording is never blocked by processing. As soon as a stopped meeting's audio is saved, the next one can be recorded while it transcribes in the background. A call that starts during those few seconds is asked about right after.
- Calendar and audio detections for the same call are one question, not two, and an answered event isn't asked about again when its call starts.
- A new OpenRouter key is checked before it is saved. One that can't be checked, for example without a connection, is saved anyway.
- Recordings can always be started by hand, and take the name of the call that is going on.
- Saved transcript duration comes from the finalized recording itself, excluding upload and transcription time.
- Turning the Mac's speaker volume down or using headphones does not remove call audio from the capture stream. Muting or pausing the meeting's incoming audio at its source does; turn **Call Audio** off in the menu when you want to leave it out on purpose.

## Development

The checked-in Xcode project is generated from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen). Regenerate it after changing targets or build settings:

```sh
xcodegen generate
```

Run the focused test suite with:

```sh
xcodebuild test -project MeetingRecorder.xcodeproj -scheme MeetingRecorder -destination 'platform=macOS'
```

The iPhone app has its own scheme and runs in a simulator:

```sh
xcodebuild test -project MeetingRecorder.xcodeproj -scheme MeetingRecorderPhone -destination 'platform=iOS Simulator,name=iPhone 17 Pro' CODE_SIGNING_ALLOWED=NO
```

Its interface tests start the app with `--demo`, which has made-up meetings and answers in place of OpenRouter, so a recording goes all the way to its notes without a key.

The Mac tests' recordings use made-up sound. The check on GitHub also runs `scripts/test-sound.py`, which records what another program plays with the built app and measures the files. It changes who may record sound on the Mac it runs on, so it refuses to run anywhere else.

## Releasing

Bump `CFBundleShortVersionString` in `MeetingRecorder/Resources/Info.plist` and `MeetingRecorderLiveActivity/Info.plist`, commit, then run `./scripts/release.sh`. The script archives with Developer ID signing, notarizes and staples, builds the styled DMG, tags the version, publishes a GitHub release with the DMG attached, and bumps the cask in [chetangoel01/homebrew-tap](https://github.com/chetangoel01/homebrew-tap). Pass `--no-publish` to stop after the DMG. Requires the `meeting-recorder` notarytool keychain profile, `create-dmg`, and an authenticated `gh` CLI.

## Known limitations

- Browser detection requires simultaneous input and output, so a meeting that starts completely silent may rely on its calendar prompt or appear only when call audio begins.
- A recording includes everything that plays on the Mac while it runs. This avoids missing the helper processes browsers play their calls from, but the sounds of other apps can be included.
- If the app or Mac crashes mid-recording, the next launch finalizes the earlier two-minute chunks and runs them through the normal pipeline. The chunk that was still open at the crash is usually lost.

## License

[MIT](LICENSE)
