"""Voice tabs' live check report (app/tool/check_voice_tabs.sh): lines up
the test's events with what the bots in each lab heard of the app, what
they saw of its mute and deafen, and the core's focus lines. Exits 1 when
a check fails.

    python3 app/tool/voice_tabs_report.py WORK_FOLDER
"""

import datetime
import pathlib
import re
import sys
import time

work = pathlib.Path(sys.argv[1])
test = (work / "test.out").read_text(errors="replace")

events = []  # (ms, name, detail)
selves = {}  # server key -> the app's user id there
said = []
for line in test.splitlines():
    match = re.search(r"T18 EVENT (\d+) (\S+) ?(.*)$", line)
    if match:
        events.append((int(match[1]), match[2], match[3].strip()))
        continue
    match = re.search(r"T18 SELF (\S+) (\d+)", line)
    if match:
        selves[match[1]] = int(match[2])
        continue
    match = re.search(r"T18 (LEVEL|STEP|NOTICE|CUT|NOTE|FADE-AT) (.*)$", line)
    if match:
        said.append(f"{match[1]} {match[2]}")

failures = []


def check(ok, what):
    print(("  ok   " if ok else "  FAIL ") + what)
    if not ok:
        failures.append(what)


if not events or not selves:
    print("The test printed no events; its output ends:")
    print("\n".join(test.splitlines()[-40:]))
    sys.exit(1)

servers = list(selves)
a, b = servers[0], servers[1]
labs = {a: work / "labA", b: work / "labB"}
names = {a: "A", b: "B"}


def bot_logs(lab):
    return sorted(p for p in lab.glob("*.log") if p.name != "server.log")


def spans_of(server):
    """Each bot's spans of the app's voice: {bot: [(start, end, packets)]}."""
    user = selves[server]
    out = {}
    for log in bot_logs(labs[server]):
        spans = []
        for line in log.read_text(errors="replace").splitlines():
            match = re.match(rf"voice user {user}: (\d+) to (\d+) ms, (\d+) packets", line)
            if match:
                spans.append((int(match[1]), int(match[2]), int(match[3])))
        out[log.stem] = sorted(spans)
    return out


def states_of(server):
    """Each bot's view of the app's voice state: [(ms, channel, mute, deaf)]."""
    user = selves[server]
    out = {}
    for log in bot_logs(labs[server]):
        states = []
        for line in log.read_text(errors="replace").splitlines():
            match = re.match(
                rf"state user {user} channel (\S+) mute (\w+) deaf (\w+) at (\d+) ms", line
            )
            if match:
                states.append(
                    (int(match[4]), match[1], match[2] == "true", match[3] == "true")
                )
        out[log.stem] = states
    return out


spans = {server: spans_of(server) for server in servers}
states = {server: states_of(server) for server in servers}
start = events[0][0]


def at(ms):
    return f"{(ms - start) / 1000:7.2f}s"


def first(name, detail=None, after=0):
    for ms, event, extra in events:
        if event == name and ms >= after and (detail is None or extra == detail):
            return ms
    raise SystemExit(f"no event {name} {detail or ''} after {at(after)}")


print(f"work folder: {work}")
print("app links: " + (work / "app-ping.txt").read_text().replace("\n", "; "))
print("app's user ids: " + ", ".join(f"{names[s]} {s} = {u}" for s, u in selves.items()))
print("\nEvents:")
for ms, name, detail in events:
    print(f"  {at(ms)} {name} {names.get(detail, detail)}")

print("\nThe app's voice as each bot heard it (start-end, packets):")
for server in servers:
    for bot, runs in spans[server].items():
        text = ", ".join(f"{at(s)}-{at(e).strip()} ({n})" for s, e, n in runs) or "none"
        print(f"  {names[server]} {bot}: {text}")

# The core's focus lines, from the run's own session log: when the
# microphone went where. Servers are aliases there (server-A, ...); the
# first one to get the microphone after "join-a" is A.
day = datetime.date.fromtimestamp(start / 1000)
focus = []  # (ms, line)
for log in sorted((work / "log").glob("**/*.log")):
    for line in log.read_text(errors="replace").splitlines():
        if "voice focus:" not in line:
            continue
        hms, millis = line.split()[0].split(".")
        h, m, sec = (int(x) for x in hms.split(":"))
        moment = datetime.datetime(day.year, day.month, day.day, h, m, sec)
        focus.append((int(time.mktime(moment.timetuple())) * 1000 + int(millis),
                      line[line.index("voice focus:"):]))
alias = {}
join_a = first("join-a")
for ms, line in focus:
    found = re.search(r"microphone in (server-\w+)", line)
    if ms >= join_a and found:
        alias[found[1]] = a
        break
for ms, line in focus:
    for name in re.findall(r"server-\w+", line):
        alias.setdefault(name, b if alias.get(name) != a else a)
mics = []  # (ms, server or None)
for ms, line in focus:
    found = re.search(r"microphone in (server-\w+)", line)
    mics.append((ms, alias.get(found[1]) if found else None))

# Stretches where the app sends nothing: deafened, or push to talk with
# the key up or held across a switch.
quiet = []
held_from = None
for ms, name, detail in events:
    if name in ("deafen", "ptt-mode", "switch-held", "ptt-up") and held_from is None:
        held_from = ms
    elif name in ("undeafen", "ptt-down", "voice-activity") and held_from is not None:
        quiet.append((held_from, ms))
        held_from = None
end_ms = events[-1][0] + 1


def minus(window, cuts):
    pieces = [window]
    for c0, c1 in cuts:
        pieces = [p for w0, w1 in pieces for p in ((w0, min(w1, c0)), (max(w0, c1), w1)) if p[0] < p[1]]
    return pieces


windows = {a: [], b: []}
for (ms, mic), (next_ms, _) in zip(mics, mics[1:] + [(end_ms, None)]):
    if mic is not None:
        windows[mic].extend(minus((ms, next_ms), quiet))
for server in windows:
    merged = []
    for w0, w1 in sorted(windows[server]):
        # Stretches a few ms apart (two events at once) are one.
        if merged and w0 <= merged[-1][1] + 50:
            merged[-1] = (merged[-1][0], max(merged[-1][1], w1))
        else:
            merged.append((w0, w1))
    windows[server] = merged

# Edges: a packet sent just before the microphone moved arrives at a bot
# after the app's one-way to the server and the bot's, each with jitter:
# allow a round trip from the app to the farthest bot (A: 15 + 75 ms, B:
# 70 + 70 ms).
EDGES = {a: 2 * (15 + 75), b: 2 * (70 + 70)}
print("\nChecks:")
for server in servers:
    allowed = windows[server]
    EDGE = EDGES[server]
    for bot, runs in spans[server].items():
        stray = []
        for s0, e0, n in runs:
            inside = any(s0 >= w0 - 20 and e0 <= w1 + EDGE for w0, w1 in allowed)
            if not inside:
                stray.append(f"{at(s0)}-{at(e0).strip()} ({n})")
        check(
            not stray,
            f"{names[server]} {bot} heard the app only while {names[server]} had the microphone"
            + (f"; outside: {', '.join(stray)}" if stray else ""),
        )

# Each change goes to the call it meant: the first focus line naming a
# microphone after it names that event's server (a closed tab's call
# hands the microphone to the other).
other = {a: b, b: a}
for ms, name, detail in events:
    expected = {
        "join-a": a,
        "join-b": b,
        "switch": detail,
        "switch-held": detail,
        "reopen": detail,
        "update-restore": detail,
        "close": other.get(detail),
    }.get(name)
    if expected is None:
        continue
    named = next((mic for f, mic in mics if f >= ms - 5 and mic is not None), None)
    check(
        named == expected,
        f"{name} {names.get(detail, detail)} at {at(ms)}: the next microphone is "
        f"{names.get(named, named)}, meant {names.get(expected, expected)}",
    )

# Each key's focus reaches the core at once. The time is from the test's
# mark, before the test binding delivers the key (a debug build), so allow
# a few frames.
for ms, name, detail in events:
    if name not in ("switch", "switch-held", "close", "hear-on", "hear-off", "deafen"):
        continue
    after = [f for f, _ in focus if f >= ms - 5]
    lag = after[0] - ms if after else None
    check(lag is not None and lag <= 250, f"{name} {names.get(detail, detail)} at {at(ms)}: focus line {lag} ms later")

# Switches: how long the old call kept getting the voice and how soon the
# new one got it, by the near bots.
print("\nSwitches (ms after the key, near bots): old call's last packet, new call's first")
for ms, name, detail in events:
    if name != "switch":
        continue
    new = detail
    old = a if new == b else b
    for bot in sorted(spans[new]):
        if "near" not in bot:
            continue
        firsts = [s for s, e, n in spans[new][bot] if s >= ms - 50]
        late = min(firsts) - ms if firsts else None
        old_bot = bot.replace(names[new].lower() + "_", names[old].lower() + "_")
        lasts = [e for s, e, n in spans[old].get(old_bot, []) if s <= ms <= e + EDGE]
        stop = max(lasts) - ms if lasts else None
        print(f"  {at(ms)} to {names[new]}: {old_bot} last {stop} ms, {bot} first {late} ms")
        if late is not None:
            # The app's round trip to the new server, a near bot's one-way
            # (25 ms at most) and 100 ms for frames and processing.
            budget = (70 if new == b else 15) * 2 + 25 + 100
            check(late <= budget, f"{names[new]} {bot} heard the app {late} ms after the switch (budget {budget} ms)")

print("\nWhat the bots saw of the app's mute and deafen:")
for server in servers:
    near = sorted(states[server])[0]
    text = ", ".join(
        f"{at(ms)} {'in' if channel != 'None' else 'out'} "
        f"{'muted' if mute else 'unmuted'}{' deaf' if deaf else ''}"
        for ms, channel, mute, deaf in states[server][near]
    )
    print(f"  {names[server]} {near}: {text}")


def state_at(server, ms, bot=None):
    bot = bot or sorted(states[server])[0]
    known = [s for s in states[server][bot] if s[0] <= ms]
    return known[-1] if known else None


hear_on = first("hear-on")
hear_off = first("hear-off")
before = state_at(a, hear_on - 100)
during = state_at(a, first("deafen") - 100)
deaf_both = state_at(a, first("undeafen") - 100)
after = state_at(a, hear_off + 2000)
check(
    deaf_both is not None and deaf_both[2] and deaf_both[3],
    f"A (heard) saw the app deafened while the live call was deafened: {deaf_both}",
)
check(
    before is not None and before[2] and before[3],
    f"A (in the background) saw the app muted and deafened before Hear: {before}",
)
check(
    during is not None and during[2] and not during[3],
    f"A with Hear saw the app muted, not deafened: {during}",
)
check(
    after is not None and after[2] and after[3],
    f"A after Hear off saw it muted and deafened again: {after}",
)
closed = first("close")
reopened = first("reopen")
gone = state_at(a, reopened - 100)
check(gone is not None and gone[1] == "None", f"A saw the app leave when its tab closed: {gone}")
back = state_at(a, first("live", a, after=reopened) + 1000)
check(back is not None and back[1] != "None", f"A saw the app back after Ctrl+Shift+T: {back}")

# The cut: A's voice carried on through it.
cut, restored = first("cut"), first("b-back")
for bot, runs in spans[a].items():
    covering = [r for r in runs if r[0] <= cut + 1000 and r[1] >= restored - 1000]
    check(bool(covering), f"A {bot} heard the app all through B's cut ({at(cut)}-{at(restored).strip()})")

# The restore after the update: B (in the background) never heard the app.
restore = first("update-restore")
done = first("leave-all")
for bot, runs in spans[b].items():
    heard = [r for r in runs if r[1] >= restore and r[0] <= done]
    check(not heard, f"B {bot} heard nothing of the app while the calls came back and after")

# The app's microphone was this run's 1 kHz tone, not a real one: each
# bot's level of 1000 Hz in the app's voice.
print("\nThe app's voice as the bots measured it (1000 Hz is this run's tone):")
for server in servers:
    user = selves[server]
    for log in bot_logs(labs[server]):
        for line in log.read_text(errors="replace").splitlines():
            if line.startswith(f"user {user}:"):
                print(f"  {names[server]} {log.stem}: {line.split(': ', 1)[1]}")
                found = re.search(r"1000 Hz (-?[0-9.]+) dBFS", line)
                check(
                    found is not None and float(found[1]) > -30,
                    f"{names[server]} {log.stem} heard the 1 kHz tone in the app's voice",
                )

print("\nThe test's measurements:")
for line in said:
    print(f"  {line}")

print("\nThe core's focus lines:")
for ms, line in focus:
    print(f"  {at(ms)} {line}")

# The crossfade: the recorded switch from A to B (A's near bot at 300 Hz,
# B's at 1300 Hz), 10 ms levels, and the largest step between two samples
# where the voices change against each call's steady state.
fade_file = work / "fade.f32"
fade_at = next((int(l.split()[1]) for l in said if l.startswith("FADE-AT")), None)
if fade_file.exists() and fade_at is not None:
    import array
    import math

    samples = array.array("f")
    samples.frombytes(fade_file.read_bytes())
    rate, block = 48000, 480

    def level(hz, at_sample):
        c = 2 * math.cos(2 * math.pi * hz / rate)
        s1 = s2 = 0.0
        for x in samples[at_sample:at_sample + block]:
            s1, s2 = x + c * s1 - s2, s1
        power = max(s1 * s1 + s2 * s2 - c * s1 * s2, 0)
        amp = 2 * math.sqrt(power) / block
        return 20 * math.log10(amp) if amp > 0 else -200

    def step(a0, a1):
        return max(abs(samples[i] - samples[i - 1]) for i in range(max(a0, 1), min(a1, len(samples))))

    # FADE-AT counts from just before parec started (its 300 ms lead-in
    # included), so the switch is at most a few ms earlier in the samples.
    switch = int(fade_at * rate / 1000)
    levels = [(i * 10, level(300, i * block), level(1300, i * block)) for i in range(len(samples) // block)]
    a_gone = next((t for t, la, lb in levels if t * rate // 1000 > switch - rate // 5 and la < -60), None)
    b_in = next((t for t, la, lb in levels if t * rate // 1000 > switch - rate // 5 and lb > -20), None)
    steady_a = step(rate // 2, switch - rate // 4)
    steady_b = step(len(samples) - rate // 2, len(samples))
    around = step(switch - rate // 10, switch + int(0.8 * rate))
    print("\nThe crossfade (switch A to B, recorded at the app's speaker):")
    print(f"  switch at about {switch * 1000 // rate} ms into the recording")
    print(f"  A (300 Hz) below -60 dBFS at {a_gone} ms; B (1300 Hz) above -20 dBFS at {b_in} ms")
    for t, la, lb in levels:
        if switch * 1000 // rate - 50 <= t <= switch * 1000 // rate + 450:
            print(f"    {t - switch * 1000 // rate:+5d} ms: A {la:6.1f} dBFS, B {lb:6.1f} dBFS")
    print(f"  largest sample step: A steady {steady_a:.4f}, B steady {steady_b:.4f}, around the switch {around:.4f}")
    check(
        around <= 1.1 * max(steady_a, steady_b),
        "no click: no step at the switch beyond 1.1 times the larger call's steady step",
    )

print(f"\n{len(failures)} check(s) failed" if failures else "\nAll checks passed")
sys.exit(1 if failures else 0)
