# Design overview

The app's register is native macOS utility: system fonts, standard controls, restrained
color, the tool disappearing into the task. That register is settled — the question this
document answers is how to add feature depth without breaking it.

## The principle

"Clean" and "feature-rich" only conflict when features are surfaced with *more chrome* —
extra buttons, panels, badges. Native macOS resolves this differently: feature depth lives
in **standard mechanisms**, each with an established home:

| Mechanism | What belongs there |
| --- | --- |
| Toolbar | The actions used every session (record, search, copy, share) |
| Context menus | Per-item verbs (rename, move, copy, trash) |
| Main menu + shortcuts | Everything, redundantly: ⌘F, Delete, File → Import Meeting… |
| Drag and drop | Import (files onto the window), filing (rows onto folders) |
| Info popover | Metadata that informs but isn't read every time (cost, source, attendees, file paths) |
| The feed | What came out of each meeting, without opening it, and where each unfinished one is (transcribing, writing notes, failed) |
| Empty / error states | Teaching the interface, offering the recovery action in place |
| Spotlight, Shortcuts, Siri, Control Center | Starting and stopping a recording without the app's own UI |

A feature is an afterthought when it exists in the data model or pipeline but has no home
in any of these. That — not missing chrome — is the gap to close.

## What's settled (don't relitigate)

- Overlay beside the camera for live moments; dark, compact, capsule buttons. Its own register on
  purpose. Which moment goes where is in the root `DESIGN.md`.
- Library: a feed after Otter's, the same as on the iPhone. A sidebar says where, and beside it are
  all meetings, one open meeting, or a week. Reading measure 640pt.
- The feed answers "what came out of my meetings" without a click. It has one kind
  of row: the title, the day, the length and two lines of summary. Cards, icons, counts and to-dos
  in the list were tried and were too much. Groups are weeks.
- An open meeting has the list, the notes and the transcript beside each other. A narrower window
  puts the transcript behind a switch, and then leaves the list out.
- Days is a second view, never the first one.
- A meeting that isn't finished yet is a row like any other, with its state and its own actions.
- Failures say why and offer the one step that helps, where the notes would be.
- Notes and transcript are separate documents; notes are the primary face.
- Settings: four native tabs (General, Recording, Transcription, Notes), grouped forms.
- One accent color (system), used for primary actions, the "Me" speaker and the line that is being
  played. Folders have colors of their own in Days and above a meeting's notes, red is for recording,
  orange for what is still open.
- While the library is open the app has a Dock icon and a full set of menus. Otherwise it's a menu
  bar app.

## The write-back contract

Ticking an action item is the one thing the app writes into a note that already exists. It
replaces only the `[ ]` or `[x]` of that line, reads the file again just before it does, and
leaves everything else as it is. When the line isn't there any more, because the note was edited
elsewhere, nothing is written and the library shows the file as it is now.

## Gaps, ranked

Each is its own project; flag before building.

1. **Open action items across meetings.** They can be ticked inside a meeting only. A sidebar view of everything that is still open makes sense, next to the folders.
2. **Note editing.** Notes are read-only in-app apart from the check boxes, and what you type during
   a recording can't be changed afterwards. Cheap version: *Edit in
   default editor* (files are Markdown on disk — lean on that). In-app editing is a much bigger
   commitment.

## Non-goals

Live transcription, meeting-bot joins, collaboration/sharing, theming, custom controls
where a standard one exists, and any dashboard/analytics surface. When a standard AppKit
affordance exists for a task, use it — familiarity is the feature.
