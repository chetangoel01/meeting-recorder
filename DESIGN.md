# Meeting Recorder Design System

## Theme

The primary surface is a compact, opaque notch extension used during video calls in varied ambient light. It uses a near-black neutral that visually joins the physical camera housing and remains legible in both light and dark desktop environments.

## Color

- Notch surface: pure black (`oklch(0 0 0)`), so the panel merges with the camera housing, and on OLED MacBook Pros switches its pixels off
- Elevated surface: `oklch(0.22 0.010 265)`
- Primary text: `oklch(0.94 0.006 265)`
- Secondary text: `oklch(0.80 0.010 265)`, never below 10 pt
- Recording: `oklch(0.64 0.20 25)`
- Action: `oklch(0.72 0.13 235)`
- Success: `oklch(0.72 0.14 150)`
- Warning: `oklch(0.80 0.13 82)`

Use recording red only for active capture and stop controls. Use blue only for the primary affirmative action. State is always reinforced with text and iconography.

## App Icon

The app icon is deliberately lighter than the recording overlay: one continuous sky-blue waveform wrapped around a coral recording dot on a warm cream superellipse. The mark stays to two shapes so it remains recognizable at menu and Dock sizes. Production sizes and the 1024-point source are kept together in `MeetingRecorder/Resources/Assets.xcassets/AppIcon.appiconset`.

## Typography

Use the macOS system font. The notch uses 11 to 13 point labels with semibold emphasis for the active state or meeting source. Transcript history uses native body, headline, and caption styles so Dynamic Type and accessibility settings remain effective.

## Shape and Elevation

- The notch surface has square top corners and 18 to 22 point bottom corners, visually extending the camera housing.
- Compact buttons use native capsule shapes.
- Avoid nested cards. Transcript rows use spacing and separators.
- The overlay is opaque by default. Reduced transparency therefore does not materially change it.

## Motion

- State changes use a critically damped spring with approximately 0.32 second response and no overshoot.
- The surface expands horizontally into left and right wings around the physical notch. It moves upward along the same path when dismissed or tucked away.
- Reduced Motion replaces geometry animation with a short opacity transition.
- No looping decorative animation. The recording waveform reflects real microphone level when available; otherwise show a static recording mark.

## Components

### Surfaces: which moment goes where

Each moment uses the surface macOS expects for it:

- **Live moments (meeting prompt, recording controls, recording warnings): the camera overlay.** On Macs with a camera housing it plays the role of the Dynamic Island, which the 27.2 SDK doesn't open to Mac apps (ActivityKit and WidgetKit's Dynamic Island API are macOS-unavailable). On by default where there is a housing; off by default without one, because the middle of the menu bar belongs to app menus. With the overlay off, the prompt and warnings arrive as notifications instead.
- **Ongoing state: the menu bar item.** A template symbol at rest, a question badge while a meeting waits for an answer, and a red dot with a running timer while recording. Its menu repeats the open question and holds Microphone, System Audio and Stop Recording.
- **Results (notes saved, failures): notifications,** always. They stay in Notification Center with their actions (Open selects the meeting in the library; Try Again when audio was kept) after the overlay has gone. A newer result replaces the last one, and an answered prompt is withdrawn.

Revisit Live Activities when a later SDK opens them on macOS.

### System controls only

Every control in the overlay is a system one: `Button` with the Liquid Glass styles (`.glass`, `.glassProminent`) on macOS 26 and `.bordered`/`.borderedProminent` before, `Toggle` in `.button` style for Microphone and Call Audio, `ProgressView` for progress, `Text(_:style: .timer)` for the elapsed time, SF Symbols with system symbol effects (breathe for the recording dot, bounce for the saved check), the meeting app's own icon from Launch Services, and text styles with `.primary`/`.secondary`. Two pieces are not stock: the black surface, which has to match the camera hardware and has no system material or API, and the fill on the one primary action per state (Record, Stop, Retry). The overlay panel is never key so it never takes keyboard focus from the call, and AppKit greys out prominent and tinted-glass buttons in a non-key window, so the primary action is a system `Button` with a solid system-colour fill, as Dynamic Island and Control Center draw theirs. The menu bar item is a `MenuBarExtra` (a system status item with a native menu), and results use UserNotifications.

### Per-Mac geometry

Nothing about the housing is hard-coded. The overlay measures the screen it sits on (`NotchGeometry`): the housing's width and depth from the auxiliary top areas, and the menu bar's height. Every state is that centre gap plus a wing either side, so content hugs a 59 pt OLED camera pill and a 185 pt notch alike. Expanded states end flush with the menu bar. A screen with no housing (Mac mini, iMac, external display) gets wings that meet in the middle, and no idle surface.

Three forms, chosen from the measured screen:

- **Camera pill** (OLED MacBook Pros): every state is a floating capsule around the pill, 4 pt below the top edge; idle sits exactly on the pill. Nothing ever attaches to the edge.
- **Classic notch**: every state hangs from the top edge with square top corners, merged with the notch.
- **No housing** (Mac mini, iMac, external display): a floating capsule 6 pt below the menu bar, so no menu bar item is covered. No idle surface.

`--notch-style pill|notch|none` previews each form in Debug builds.

### Recording

Expanded: a red dot that swells slightly with the microphone level, and the elapsed time with the meeting source on the left wing; microphone, call audio and stop on the right. Five seconds after it opens (1.5 s after a hover peek), the strip tucks to the dot and timer either side of the housing, and opens again while the pointer rests on it or on click. A capture warning keeps it open.

### Idle notch

The idle surface matches the measured camera housing instead of extending beyond it. It should visually disappear into the physical notch; prompts and active states provide the expansion and controls. A Mac without that housing has nothing for it to disappear into, so the idle surface alone is optional: switched off, the overlay stays off screen until a state needs it and shrinks back into the notch on its way out. Every other state is unchanged.

### Meeting prompt

Shows the detected client, the question “Record this meeting?”, a primary Record action, and a secondary Not a meeting action. Content occupies left and right wings beside the physical notch; the prompt extends no more than a few points below the menu-bar height.

### Recording state

Shows an explicit recording label, elapsed time, source client, a visible minimize chevron, microphone inclusion, call-audio inclusion, and Stop action. The tucked variant retains only the red recording light, microphone mute, and Stop; the light restores the full controls. The visible state must remain present on every Space. The app enters this state only after microphone and system-audio sample flow has been verified; a red recording indicator must never represent an unverified capture pipeline.

### Notch gesture

An upward drag tracks the pointer directly and returns with a critically damped spring when it does not cross the threshold. On a prompt, committing the gesture means Not a meeting and suppresses that audio session. During capture, it switches to the recording safety strip without changing the operation. During processing, it leaves a small clickable handle below the notch. Completion and error states dismiss through the same upward path.

### Analyzing state

After transcription the notch shows an Analyzing state while the LLM writes the note's summary sections. It uses the same quiet status treatment as Saving; the transcript is already safe on disk before this state begins.

### Processing state

Shows whether the app is saving audio or transcribing. Processing may continue after the notch collapses, but status remains available from the menu bar.

### Error state

Explains the failed step in plain language and offers one relevant recovery action. Locally retained audio is stated explicitly. Capture-health and saved-duration failures take precedence over a misleading success state.

### Motion

The overlay is a fixed transparent canvas; the black shape morphs inside it. Growing uses a critically damped spring of 0.35 s (a state change carries no momentum), shrinking 0.28 s, also without bounce; only the drag release springs with a little bounce, because it follows a gesture. Content leaves in 120 ms with a 2 pt blur and enters from 0.96 scale 80 ms after the shape starts growing, so it never runs ahead of its container. Buttons use the system press feedback. Colours are system colours with .primary/.secondary on pure black, and there is no shadow.

Proportions follow Dynamic Island: each wing is only as wide as its content. Prompt shows the app icon and name on the left and an icon-only dismiss plus Record on the right; recording shows the dot and time on the left and Microphone plus Stop on the right (call audio is in the menu bar menu); "Notes saved" is one line with icon-only Copy and dismiss. On the M5 camera pill the expanded recording is 282 pt wide including the capture indicator gap. Haptics fire when recording actually starts or stops. Reduce Motion keeps a 150 ms ease-out on size and crossfades content.
