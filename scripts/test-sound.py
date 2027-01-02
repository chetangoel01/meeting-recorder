#!/usr/bin/env python3
"""Records real sound with the built app and measures what ends up in the files.

    scripts/test-sound.py <MeetingRecorder.app, a Debug build>

Another program plays a tone, as a call would. Its pitch, loudness, sides and
gaps have to be right in the file, also when the output changes in the middle.
And when macOS keeps the call from the app, the app has to notice.

Only for GitHub's Macs: it decides which programs may record sound.
"""
import array
import glob
import itertools
import math
import operator
import os
import re
import subprocess
import sys
import tempfile
import time
import wave

RATE = 48_000
WINDOW = RATE // 10
# What the call sounds like, left and right.
PITCHES = (1000, 1400)
LEVEL = 0.25
# Seconds of the call that may be missing when the output changes.
LONGEST_GAP = 2.5
DOMAIN = "com.chetangoel.MeetingRecorder"
HERE = os.path.dirname(os.path.abspath(__file__))

failures = []


def expect(condition, what):
    print(("  ok    " if condition else "  WRONG ") + what)
    if not condition:
        failures.append(what)


def run(*command):
    return subprocess.run(command, capture_output=True, text=True)


def allow(answer):
    """Whoever may use the microphone here gets the same answer for system audio.

    And nobody may record the screen, because that would include the sound.
    """
    mac = "/Library/Application Support/com.apple.TCC/TCC.db"
    # Since macOS 27, what a user has answered is in a container of its own.
    own = run("sudo", "find", "/private/var/containers/Data/ProtectedSystem", "-name", "TCC.db").stdout.splitlines()
    for database in [mac, *own]:
        result = run("sudo", "sqlite3", database, f"""
            ATTACH '{mac}' AS mac;
            CREATE TEMP TABLE answers AS SELECT * FROM mac.access WHERE service = 'kTCCServiceMicrophone';
            UPDATE answers SET service = 'kTCCServiceAudioCapture', auth_value = {2 if answer else 0};
            DELETE FROM main.access WHERE service = 'kTCCServiceAudioCapture';
            INSERT INTO main.access SELECT * FROM answers;
            UPDATE main.access SET auth_value = 0 WHERE service = 'kTCCServiceScreenCapture';
            SELECT count(*) || ' programs' FROM main.access WHERE service = 'kTCCServiceAudioCapture';
        """)
        print(f"  {'allowed' if answer else 'refused'}: {result.stdout.strip()} {result.stderr.strip()}")
    # Both remember what they were told, and start again by themselves. A mere
    # request to quit is something that tccd puts off.
    run("sudo", "killall", "-9", "tccd", "coreaudiod")
    time.sleep(3)


def decisions():
    """What macOS says about recording the call, for when the app hears something else."""
    said = run("sudo", "log", "show", "--last", "1m", "--info", "--style", "compact", "--predicate",
               'process == "tccd" AND eventMessage CONTAINS "msgID="').stdout.splitlines()
    questions = {}
    for line in said:
        for number in re.findall(r"msgID=([\d.]+)", line)[:1]:
            questions.setdefault(number, {}).update(re.findall(r"\b(service|subject|authValue)=([^,\s]+)", line))
    answers = [" ".join(question.values()) for question in questions.values() if "Capture" in question.get("service", "")]
    for answer in dict.fromkeys(answers):
        print("  macOS says: " + answer)


class Recording:
    """The app, started to record by itself for a while."""

    def __init__(self, app, work, name, seconds, *options):
        print(f"\n{name}")
        run("defaults", "write", DOMAIN, "hasSeenWelcome", "-bool", "true")
        run("defaults", "delete", DOMAIN, "systemAudioAccess")
        self.store = os.path.join(work, name.replace(" ", "-"))
        self.log = self.store + ".log"
        self.deadline = time.time() + seconds + 45
        self.app = subprocess.Popen(
            [f"{app}/Contents/MacOS/MeetingRecorder", "--store-root", self.store,
             "--start-recording", "--stop-after", str(seconds), *options],
            stdout=subprocess.DEVNULL, stderr=open(self.log, "w"),
            # Prints what the app logs.
            env={**os.environ, "OS_ACTIVITY_DT_MODE": "YES"},
        )

    def files(self):
        """The call's and the microphone's side, once both are written."""
        folder = os.path.join(self.store, "Recordings")
        while time.time() < self.deadline and self.app.poll() is None:
            tracks = [glob.glob(f"{folder}/*-meeting-{side}.m4a") for side in ("them", "me")]
            if all(tracks) and not glob.glob(f"{folder}/.capture-*"):
                break
            time.sleep(0.5)
        self.app.terminate()
        try:
            self.app.wait(10)
        except subprocess.TimeoutExpired:
            self.app.kill()
        with open(self.log, errors="replace") as log:
            lines = self.lines = log.read().splitlines()
        logged = [f"{line[11:21]}  {line.split('] [Capture] ', 1)[1]}" for line in lines if "] [Capture] " in line]
        found = [glob.glob(f"{folder}/*-meeting-{side}.m4a") for side in ("them", "me")]
        for line in logged if all(found) else lines[-40:]:
            print("  | " + line[:200])
        return [Track(files[0]) if files else None for files in found]

    def everything(self):
        """All that the app and the frameworks in it logged."""
        for line in self.lines[-150:]:
            if not any(noise in line for noise in ("[Connection]", "[Application]", "AddInstanceForFactory")):
                print("  : " + line[11:260])

    def until(self, access, seconds):
        """Waits until the app thinks so."""
        deadline = time.time() + seconds
        while self.access != access and time.time() < deadline:
            time.sleep(0.5)
        return self.access == access

    @property
    def access(self):
        """What the app thinks macOS lets it record."""
        return run("defaults", "read", DOMAIN, "systemAudioAccess").stdout.strip() or "unknown"


class Track:
    def __init__(self, path):
        sound = path + ".wav"
        subprocess.run(["afconvert", "-f", "WAVE", "-d", f"LEI16@{RATE}", "-c", "2", path, sound], check=True)
        with wave.open(sound) as file:
            samples = array.array("h", file.readframes(file.getnframes()))
        self.sides = sides = [samples[side::2] for side in range(2)]
        self.seconds = len(sides[0]) / RATE
        self.windows = [
            [self.measure(side[start:start + WINDOW], pitch) for side, pitch in zip(sides, PITCHES)]
            for start in range(0, len(sides[0]) - WINDOW + 1, WINDOW)
        ]

    waves = {
        pitch: [[wave_form(2 * math.pi * pitch * i / RATE) for i in range(WINDOW)] for wave_form in (math.cos, math.sin)]
        for pitch in PITCHES
    }

    @classmethod
    def measure(cls, samples, pitch):
        """How loud the tone is, and how loud everything is."""
        parts = [sum(map(operator.mul, samples, form)) for form in cls.waves[pitch]]
        tone = 2 * math.hypot(*parts) / WINDOW / 32768
        everything = math.sqrt(2 * sum(map(operator.mul, samples, samples)) / WINDOW) / 32768
        return tone, everything

    def heard(self):
        """For each tenth of a second: # is the call as it was played, x is something else."""
        def symbol(sides):
            if all(abs(tone - LEVEL) < 0.2 * LEVEL and abs(everything - LEVEL) < 0.2 * LEVEL for tone, everything in sides):
                return "#"
            return "." if all(everything < 0.001 for _, everything in sides) else "x"
        return "".join(map(symbol, self.windows))

    def show(self):
        """The same for people, and what it sounds like where it's something else."""
        heard = self.heard()
        print("  " + heard)
        start = 0
        for symbol, group in itertools.groupby(heard):
            count = len(list(group))
            if symbol == "x" and count >= 5:
                middle = (start + count // 2) * WINDOW
                sounds = [side[middle:middle + WINDOW] for side in self.sides]
                print(f"  {start / 10} to {(start + count) / 10} s: " + " and ".join(map(self.sound, sounds)))
            start += count
        return heard

    @staticmethod
    def sound(samples):
        turns = sum(1 for one, other in zip(samples, samples[1:]) if one < 0 <= other)
        return f"{turns * RATE / WINDOW:.0f} Hz at {max(map(abs, samples)) / 32768:.2f}"


def main():
    if os.environ.get("GITHUB_ACTIONS") != "true":
        sys.exit("This changes the privacy settings of the Mac it runs on, so it only runs on GitHub's.")
    sys.stdout.reconfigure(line_buffering=True)
    app = os.path.abspath(sys.argv[1])
    work = tempfile.mkdtemp()

    print("macOS " + run("sw_vers", "-productVersion").stdout.strip())

    call = os.path.join(work, "call.wav")
    period = array.array("h", (
        round(32767 * LEVEL * math.sin(2 * math.pi * pitch * i / RATE)) for i in range(RATE // 200) for pitch in PITCHES
    ))
    with wave.open(call, "wb") as file:
        file.setparams((2, 2, RATE, 0, "NONE", ""))
        file.writeframes((period * (200 * 90)).tobytes())
    headset = os.path.join(work, "headset")
    subprocess.run(["swiftc", "-o", headset, os.path.join(HERE, "headset.swift")], check=True)

    # The app finds out by itself that it's allowed, from the tone it plays.
    allow(True)
    recording = Recording(app, work, "Nobody speaks", 12)
    them, _ = recording.files()
    expect(recording.access == "allowed", f"the app knows that it may record the call ({recording.access})")
    expect(them is not None and "#" not in them.heard() and "x" not in them.heard(), "its own tone is too quiet to hear")

    # In about 2 of 100 tries, the sound of GitHub's Mac itself breaks down while
    # the pretend headset is there, also when nothing records. So a long gap gets
    # a second try. What the recorder does wrong would have to happen twice.
    for name in ("Someone speaks", "Someone speaks once more"):
        recording = Recording(app, work, name, 34, "--simulate-interruption-at", "9")
        player = subprocess.Popen(["afplay", call])
        time.sleep(17)
        run("osascript", "-e", "set volume output volume 0")
        print("  " + subprocess.run([headset, "7"], capture_output=True, text=True).stdout.strip().replace("\n", "\n  "))
        them, me = recording.files()
        player.terminate()
        if not (them and me):
            break
        heard = them.show()
        gaps = [len(gap) / 10 for gap in heard.strip(".x").split("#") if gap]
        if all(gap <= LONGEST_GAP for gap in gaps):
            break
        print(f"  A long gap ({gaps} s)")
    if them and me:
        expect(heard.count("#") > 0.8 * len(heard), "the call is in the file as it was played")
        expect(len(gaps) <= 6 and all(gap <= LONGEST_GAP for gap in gaps), f"each time it's soon back ({gaps} s)")
        expect(heard[-10:].count("#") >= 8, "it's there until the end")
        expect(abs(them.seconds - me.seconds) < 1, f"both sides are as long ({them.seconds:.1f} s and {me.seconds:.1f} s)")
        expect(them.seconds > 28, "and as long as the recording")
        if abs(them.seconds - me.seconds) >= 1:
            recording.everything()
    else:
        expect(False, "both sides have a file")

    allow(False)
    recording = Recording(app, work, "macOS keeps the call silent", 48)
    player = subprocess.Popen(["afplay", call])
    if not recording.until("denied", 20):
        decisions()
    expect(recording.access == "denied", f"the app notices ({recording.access})")
    player.terminate()
    # The Mac's whole sound starts anew here, and the recording has to cope.
    allow(True)
    player = subprocess.Popen(["afplay", call])
    expect(recording.until("allowed", 25), f"and notices when it's allowed ({recording.access})")
    them, me = recording.files()
    player.terminate()
    if them and me:
        heard = them.show()
        expect(heard[:50].strip(".") == "", "nothing of the call got through before")
        expect(heard[-20:].count("#") >= 18, "and all of it after")
        expect(abs(them.seconds - me.seconds) < 1, f"both sides are as long ({them.seconds:.1f} s and {me.seconds:.1f} s)")
    else:
        expect(False, "both sides have a file")

    if failures:
        sys.exit("\n" + "\n".join(["Not as it should be:", *failures]))


main()
