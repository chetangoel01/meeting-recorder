# Meeting Recorder Design System

## Principle

As native as macOS allows: system controls, system symbols, system text styles and system colours, in the places where macOS puts them. One piece is custom, the black surface beside the camera, because it has to match the hardware and AppKit has no material or API for it.

Each moment has one home, says what is going on in the user's words, and offers the step that comes next.

## Where each moment goes

| Moment | Where it shows | Decided in |
| --- | --- | --- |
| A question, a running recording, the end of a call, "Saved", what keeps a recording from starting | Beside the camera, or the system Live Activity | `LiveMoment` |
| The state of the app at a glance | Menu bar icon | `MenuBarIconState` |
| Everything that can be done right now | Menu bar menu | `MenuContent` |
| Notes that are ready, a meeting that couldn't be finished | A notification each, and the library | `SystemNotice`, `MeetingList` |
| Progress of transcription and notes | Menu and library, never beside the camera | `MenuContent`, `UnfinishedMeeting` |

These types are plain values without a view, so their words and their order are tested.

**The Live Activity comes first, the overlay stands in for it.** On macOS 27.3 and later, ActivityKit shows the live moments in the Dynamic Island, or in the menu bar on Macs without one. macOS starts an activity only for the app in front or for something the user pressed, so a question about a call that just began usually appears in the overlay. What needs an answer goes to a running activity as an alert, so macOS opens it and its buttons can be seen. The overlay also serves earlier macOS and anyone who turns the Live Activity off. Both use the same words, and only one of them is on screen.

**The opened Dynamic Island looks like a phone call.** A waveform to the left of the camera, the time to the right, and three round buttons centered below: microphone, call audio, Stop. A side that was switched off turns white, and one that should be recorded and isn't turns yellow. Every moment keeps the same frame, with the same room on both sides of the camera, because macOS makes the island only as wide as what it is given, and anything pushed to one side runs into its round corners.

**In the Live Activity, whatever is on or off is a toggle.** A press there takes about a third of a second to reach the app and come back as a new picture. macOS flips a toggle right away, so the microphone and the call audio answer the press at once. A button looks unchanged until the new picture arrives, which people take for a missed click.

**Notifications stand in for both.** A question, a call that ended, and a side that isn't recorded become a notification when neither shows them where the user is looking: with the overlay off, on another display, or after the activity was closed. An answered question is withdrawn. Results always get a notification, one for each meeting, except for the meeting that is open in front.

**A recording doesn't count on notifications.** Someone who shares their screen in the call sees no banners, because macOS holds them back. So whatever happens during a recording also shows in the menu bar icon, and nothing waits for an answer: a recording whose call ended stops by itself.

### The menu bar icon

| State | Symbol |
| --- | --- |
| At rest | `waveform` |
| A call waits for an answer | `phone.badge.waveform.fill` |
| Starting | `waveform` in red, with only its first bar filled |
| Recording | `waveform` in red, with the time only while nothing else on screen shows it |
| Microphone off | The same with `microphone.slash.fill` |
| A side that should be recorded and isn't | The same with a yellow `exclamationmark.triangle.fill` |
| The call ended, or a second one waits | The same with `phone.badge.waveform.fill`. When nothing else in sight asks whether to stop, "Call Ended" in words |
| Saving, transcribing, writing notes | `waveform`, filling up from left to right |
| Only the user can fix something | `waveform.badge.exclamationmark` |

Something only the user can fix outranks progress, which goes on without them.

Red is all that sets a recording apart from the icon at rest. With **Differentiate without color** on in System Settings, starting and recording are `record.circle` and `record.circle.fill` instead.

### The menu

It starts with what someone opened it for: the call or the recording that is going on, what just kept one from starting or, at rest, what is missing from the setup. Then come what goes on in the background, what needs attention, and the last three meetings. The library, Settings and Quit are at the end. A line that doesn't lead anywhere is not a button. A failure has its reason as a second line, and a fix that would help several meetings is offered once.

## Words

- A meeting is called what the calendar calls it. Without an event it's called after the app ("Zoom Call"), with its time wherever the name alone could be any of today's calls. It has the same name everywhere.
- A failure says why in a few words that also read well after "because", and offers the one step that helps: Sign In to OpenRouter, Add Credits, Choose a Model, Open System Settings (`MeetingFailure`). Errors from a server are never shown as they are.
- Questions are answered with verbs: Record and Don't Record, Stop and Keep Recording.
- Costs are for an hour of meeting, never for a million tokens.

## The end of a call

A recording follows the app its call is in. When that app has used no audio for 20 seconds, the recording asks whether to stop. After two more quiet minutes it stops by itself. People who go on talking keep it running, for up to half an hour. **Keep Recording** settles it for the rest of the recording, and a call that comes back withdraws the question (`CallEndPolicy`).

## Theme

The surface beside the camera is used during video calls in varied ambient light. It is pure black, so the panel and the camera housing read as one surface, and OLED MacBook Pros switch its pixels off. Its content is always drawn in the dark appearance. Windows, the menu and notifications follow the system.

## Colour

System colours, with `.primary` and `.secondary` for text. Folders have a palette of their own (`FolderLook`), which the Mac shows in Days and above a meeting's notes.

- Red: capturing right now, and the buttons that stop it.
- Accent colour: the one affirmative action and the line that is being played. A selected meeting is only a little darker than the page.
- Green: saved.
- Yellow beside the camera, orange in windows: something the user should know.

State is always reinforced with text and a symbol.

## App icon

The app icon is deliberately lighter than the overlay: one continuous sky-blue waveform wrapped around a coral recording dot on a warm cream superellipse. The mark stays to two shapes so it remains recognizable at menu and Dock sizes. Production sizes and the 1024-point source are kept together in `MeetingRecorder/Resources/Assets.xcassets/AppIcon.appiconset`.

## Typography

System text styles in the overlay, the menu and Settings. The library is read more than it is operated, so its text is a step larger than macOS makes it: 14 pt in rows, 15 pt in notes, 17 pt for the summary. The overlay uses `.callout` and `.subheadline`, semibold for what is going on and regular for the detail, and never less than `.caption`. Times use monospaced digits and read the way the Clock app writes them: 9:41, 1:02:05.

## Beside the camera

### Geometry

Nothing about the housing is hard-coded. The overlay measures the screen it sits on (`NotchGeometry`): the housing's width and depth from the auxiliary top areas, and the menu bar's height. Every state is that centre gap plus a wing on either side, so content hugs a 59 pt OLED camera pill and a 185 pt notch alike. A wing is only as wide as its content.

- **Camera pill** (OLED MacBook Pros): every state is a floating capsule around the pill, 4 pt below the top edge. While audio is captured, macOS draws its own indicator around the pill, and content stays clear of it.
- **Classic notch**: every state hangs from the top edge with square top corners, merged with the notch.
- **No housing** (Mac mini, iMac, external display): a floating capsule 6 pt below the menu bar, so no menu bar item is covered. Off from the start, because the middle of the menu bar belongs to app menus.

Between meetings nothing is on screen. `--notch-style pill|notch|none` previews each form in Debug builds, and `--demo-phase question|starting|recording|saving|saved|cannot-record` holds one state.

### States

- **Question**: the call app's icon and the meeting's name on the left, Don't Record and Record on the right.
- **Starting, saving**: what is happening on the left, which meeting on the right.
- **Recording**: a red dot and the time on the left, microphone and Stop on the right. Call audio is in the menu. After five seconds it tucks itself to the dot and the time. It opens while the pointer rests on it, or on a click, and tucks again 1.5 s later. A side that should be recorded and isn't shows in yellow and keeps it open until the pointer has been there. When macOS keeps the call from the app, the yellow symbol opens System Settings.
- **Call ended**: "Stop recording?" with Keep Recording and Stop.
- **Saved**: a check, and what happens next ("Writing notes…") or why nothing does ("Not signed in"). It leaves after three seconds.
- **Can't record**: why, and the button that fixes it. Only something the user can't fix leaves by itself.

A red dot must never stand for an unverified capture: the recording state begins only once the call's audio arrives. Without permission macOS delivers silence and says nothing, so a call that stays silent is tested with a tone nobody can hear (`CallSilencePolicy`).

### Controls

Every control is a system one: `Button` with the Liquid Glass style (`.glass`) on macOS 26 and `.bordered` before, `Toggle` in `.button` style for the microphone, `Text(_:style: .timer)` for the time, SF Symbols with system symbol effects (breathe for the dot, bounce for the check), and the meeting app's own icon from Launch Services. The one primary action of each state has a solid system-colour fill, as Dynamic Island and Control Center draw theirs: the panel is never key, so that it never takes the keyboard from the call, and AppKit greys out prominent and tinted-glass buttons in a window that isn't.

### Motion

The panel is a fixed transparent canvas, and the black shape morphs inside it. Growing uses a critically damped spring of 0.35 s, shrinking 0.28 s, both without bounce, because a state change carries no momentum. Only a released drag springs with a little bounce. Content leaves in 120 ms with a 2 pt blur and enters from 0.96 scale 80 ms after the shape starts growing, so it never runs ahead of its container. The shape grows out of the housing and shrinks back into it.

An upward drag follows the pointer directly. Past the threshold, or with a flick, it does what giving the space back means in that state: a recording tucks, a question is answered with Don't Record, the end of a call with Keep Recording, and a status goes away.

Haptics confirm that recording has started or stopped, not the press. Reduce Motion keeps a 150 ms ease-out on size and crossfades content. Nothing loops for decoration.

VoiceOver speaks the moments that need an answer, because the panel never takes the focus.

## Windows

- **Library**: opening the app opens it. While it is open the app is one like any other, with its icon in the Dock and its menus in the menu bar. At login only the menu bar icon appears.
  - **The feed** has all meetings at a glance (`MeetingFeed`), as one kind of row: the title, the day and the length, and two lines of how the notes begin. No cards, icons, counts or things to do, because each of them takes a look away from the meetings. What is to be done and still open is inside a meeting. The lines don't get longer than can be read well, however wide the window is.
  - **An open meeting** takes the feed's place, and Esc leads back to the row it was opened from. The list, the notes and the transcript share the width (`ReadingLayout`). Notes begin with the summary, then come what is to be done and what is still open.
  - **The player** floats over a meeting whose audio was kept. It never plays while something is recorded, because the recording would hear it.
  - **A recording is a card on top of the feed**, the only card there is, and never a window of its own. Its notes are kept beside the sound as they are typed, so a crash loses neither (`LiveNotebook`). Record, and then the time and Stop, are at the same place in the bar above every view.
  - **Days** has a week (`RecordedWeek`). The weekend is there only when something was recorded on it.
  - **The keys** go from meeting to meeting without animation (`LibraryKey`).
- **Welcome**: shown until it has been finished. It says what each permission is for before macOS asks, and asks only when its button is pressed. Nothing is asked at launch.
- **Settings**: General, Recording, Transcription, Notes. Each pane is as tall as its content, and the window opens on the pane where something needs doing. A permission has a check mark, or the one button that changes it.

See `docs/DESIGN.md` for how the library gains depth without more chrome.

## On the iPhone

The library is the app. There is one list, and everything else opens from it.

- **The list is one kind of card**: the title, and below it the time and the length. Nothing of the notes, no icons, counts or things to do, because each of them takes a look away from the meetings. What came out of one is inside it. Only a meeting whose notes failed says so. The headings are Today, Yesterday, Previous 7 Days, then months (`MeetingList`). The Mac has room for two lines of the notes and goes by week.
- **Plain and functional.** iOS's own title, search field, back button and menus, and one button of our own. Themes, glass panels and a tab bar were tried and left out.
- **The list begins with iOS's large title and its search field.** The title becomes small in the bar as the list scrolls, and the field stays. What a search finds is the same kind of card, with its day, and without headings.
- **Red is only for recording.** Nothing else has a colour. Buttons with words are black, or white in the dark.
- **Everything that isn't the list or Record is behind the three dots**: the calendar, folders, importing, settings. A folder is a page of its own, so the way back is the usual one.
- **The calendar is for finding a meeting by its day.** A month, a dot below each day with meetings, and the meetings of one day as the same cards. Another month opens with its latest meeting.
- **Large titles are set tighter** than iOS sets them, so they hold together.
- **Record has the bottom of the screen for itself**, in the colour of the page. The list ends where it begins, so nothing floats and nothing is covered; a fine line says that the list goes on. While something is recorded, the red circle is a red square in the same place, with the time on its left and Pause on its right. It is so on every screen, also in an open meeting, where its player is otherwise. Only a search without a recording hides it, for the keyboard.
- **Starting and stopping move one thing**: the circle becomes the square, in 0.3 s without bounce, and the time and Pause fade in. Nothing is greyed out while it starts or saves.
- **Nothing slow happens on the main thread while something moves.** Meetings are read and the queue is saved beside it, too. iOS needs a few tenths of a second to turn the microphone on or off, and the red button changes at that moment. The app also asks for 120 frames per second, which an iPhone otherwise keeps from it.
- **Haptics follow what happened**: a recording that runs, a pause, a recording that is saved, something copied.
- **Record opens a page** from below: the time as large as it goes, what the microphone hears, and room for your own notes. Stop and Pause are where they are on the other screens. With the keyboard or the largest text, the time goes to its small place beside Stop. Your notes are shown after the written notes and never changed by them. The page keeps what it shows until it has slid away.
- **Stop goes back to the list**, where the new meeting is on top of Today. It can be opened at once: its sound and your own notes are there, and its notes come when they are written.
- **The Live Activity has the same two buttons**, and it is only there while something is recorded. Transcription shows iOS's own progress instead, so the two never compete.
- **Opened, the Live Activity looks like the Mac app's**, because Macs nearby show it too: waveform and time beside the camera, the buttons below.
- **An interruption isn't a pause.** Both stop the clock, but one has an orange warning, says that the microphone is in use elsewhere, and ends by itself.
- **Notes are text with headings**, without boxes, icons or colours. What is to be done and what is still open come after the summary, whatever the order in the file. A box that is ticked is ticked in the file, so the Mac has it too. Notes and Transcript are one tap apart, below the title.
- **A meeting whose sound was kept can be played** at the bottom of its page. A tap on a passage of the transcript plays it from there. Never while something is recorded: the player asks the recorder's own queue for the sound, and never turns the sound off itself.
- **A table is a short block for each row**, because an iPhone is too narrow for columns. The Mac shows columns.
- **Large text wraps** and puts buttons below each other. Nothing is cut off with dots.
- **Questions wait for their moment.** The microphone is asked for with the first recording, notifications after it, and the calendar when it is switched on.
- Words that both apps say come from the same types (`MeetingList`, `UnfinishedMeeting`, `MeetingFailure`, `AccountSummary`).
