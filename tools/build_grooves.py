#!/usr/bin/env python3
"""Build src/grooves-data.js: the drum grooves, each with a fill, each made for a kit (a kit's page shows its own).

Three rows come from Magenta's Groove MIDI Dataset (real drummers on an electronic kit, to a
click; CC BY 4.0, https://magenta.tensorflow.org/datasets/groove). From each long
performance we take:

  - the groove: the most typical 2 bars (the medoid of all its 2-bar windows), so a fill or a
    crash doesn't end up in the loop;
  - the fill: the bar the drummer played just before a crash, the one most unlike the groove,
    plus the crash it lands on.

The timing is the drummer's own, moved so they sit on the beat on average. Where they swing
16ths, the notes are written straight and the groove sets the looper's Swing to match, so
turning Swing still works. Eighth-note swing (jazz, shuffles) stays in the notes, Swing 50.

The electronic row is programmed here (a drum machine plays to the grid anyway).

32 of them, eight to a row (one row per kind, as on the Circuit's 32 pads). The picks favour
grooves with a pocket and room to play over: mid tempos, quiet ghost notes rather than loud
cymbal patterns, which made the busiest ones (and the slowest) sound like clutter.

    python3 -m venv /tmp/gv && /tmp/gv/bin/pip install mido
    curl -LO https://storage.googleapis.com/magentadata/datasets/groove/groove-v1.0.0-midionly.zip
    unzip groove-v1.0.0-midionly.zip
    /tmp/gv/bin/python tools/build_grooves.py groove/          # --show prints the grids
"""
import json, statistics, sys
from pathlib import Path

import mido

BPB = 4
FILL = 2          # beats of the fill bar the looper plays: its end (src/engine.js)
OUT = Path(__file__).resolve().parent.parent / 'src' / 'grooves-data.js'

# The drummers' kit (Roland TD-11) onto our pads' General MIDI notes.
MAP = {
    36: 36,                                  # kick
    38: 38, 40: 40, 37: 37,                  # snare, rimshot (pad 8), cross-stick
    42: 42, 22: 42, 46: 46, 26: 46, 44: 44,  # hi-hat closed (bow, edge), open, pedal
    43: 41, 58: 41, 45: 45, 47: 45, 48: 47, 50: 47,   # floor, mid, high tom (heads and rims)
    49: 49, 55: 49, 57: 49, 52: 49,          # crashes
    51: 51, 59: 51, 53: 51,                  # ride (bow, edge, bell)
}
CYMBAL = {49}
TOMS = {41, 45, 47}

# (row, name, performance, kit[, nudge]). Rows: 0 pop/rock/blues, 1 acoustic/folk, 2 jazz/funk.
# `nudge`: beats to move the bar line by, where the backbeat isn't on 2 and 4 (half-time).
PICKS = [
    (0, 'Rock', 'drummer3/session1/1_rock_105_beat_4-4.mid', 'Rock'),
    (0, 'Pop', 'drummer7/session2/103_pop_132_beat_4-4.mid', 'Pop'),
    (0, 'Uptempo', 'drummer7/session2/104_pop_132_beat_4-4.mid', 'Rock'),
    (0, 'Stomp', 'drummer8/session1/28_rock_102_beat_4-4.mid', 'Rock'),
    (0, 'Funk rock', 'drummer1/session2/90_funk-rock_92_beat_4-4.mid', 'Pop'),
    (0, 'Strut', 'drummer8/session2/22_rock_96_beat_4-4.mid', 'Rock'),
    (0, 'Boogie', 'drummer8/session1/21_rock-shuffle_112_beat_4-4.mid', 'Rock'),
    (0, 'Shuffle', 'drummer5/session1/17_blues-shuffle_72_beat_4-4.mid', 'Rock'),
    (1, 'Folk', 'drummer7/session1/11_rock_93_beat_4-4.mid', 'Acoustic'),
    (1, 'Country', 'drummer7/session2/80_country_78_beat_4-4.mid', 'Acoustic'),
    (1, 'Steppers', 'drummer5/session2/5_reggae_126_beat_4-4.mid', 'Acoustic'),
    (1, 'Afrobeat', 'drummer8/session2/13_afrobeat_103_beat_4-4.mid', 'Acoustic'),
    (1, 'Latin pop', 'drummer8/session2/8_latin_95_beat_4-4.mid', 'Acoustic'),
    (1, 'Samba', 'drummer5/session1/11_latin-brazilian-sambareggae_96_beat_4-4.mid', 'Acoustic'),
    (1, 'Latin', 'drummer8/session1/13_latin_118_beat_4-4.mid', 'Acoustic'),
    (1, 'Bossa nova', 'drummer5/session1/1_latin-brazilian-bossa_127_beat_4-4.mid', 'Acoustic'),
    (2, 'Funk', 'drummer7/session2/72_funk_100_beat_4-4.mid', 'Pop'),
    (2, 'Deep funk', 'drummer8/session2/15_funk_95_beat_4-4.mid', 'Pop'),
    (2, 'NOLA', 'drummer5/session2/10_neworleans-funk_102_beat_4-4.mid', 'Pop'),
    (2, 'Neo soul', 'drummer7/session3/133_soul_105_beat_4-4.mid', 'Pop'),
    (2, 'Hip-hop', 'drummer7/session2/87_hiphop_75_beat_4-4.mid', 'Pop'),
    (2, 'Boom bap', 'drummer8/session2/9_hiphop_86_beat_4-4.mid', 'Pop'),
    (2, 'Purdie', 'drummer1/session1/239_funk-purdieshuffle_130_beat_4-4.mid', 'Pop', 1),
    (2, 'Swing', 'drummer1/session1/48_jazz_93_beat_4-4.mid', 'Jazz'),
    # More for the Rock and Jazz kits' pages (each kit shows its own grooves).
    (0, 'Indie', 'drummer8/session2/40_rock-indie_104_beat_4-4.mid', 'Rock'),
    (0, 'Tribal', 'drummer3/session2/5_rock_100_beat_4-4.mid', 'Rock'),
    (2, 'Ride', 'drummer1/session1/47_jazz_102_beat_4-4.mid', 'Jazz'),
    (2, 'Medium swing', 'drummer1/session1/49_jazz_125_beat_4-4.mid', 'Jazz'),
    (2, 'Comping', 'drummer7/session1/14_jazz_100_beat_4-4.mid', 'Jazz'),
    (2, 'Light swing', 'drummer7/session1/15_jazz_112_beat_4-4.mid', 'Jazz'),
    (2, 'Kansas City', 'drummer10/session1/1_jazz-swing_124_beat_4-4.mid', 'Jazz'),
    (2, 'Jazz funk', 'drummer1/session1/4_jazz-funk_116_beat_4-4.mid', 'Jazz'),
    (2, 'Fusion', 'drummer7/session2/112_jazz-fusion_96_beat_4-4.mid', 'Jazz'),
]


def read(path):
    m = mido.MidiFile(path)
    bpm, notes = 120, []
    for tr in m.tracks:
        t = 0
        for msg in tr:
            t += msg.time
            if msg.type == 'set_tempo':
                bpm = mido.tempo2bpm(msg.tempo)
            elif msg.type == 'note_on' and msg.velocity > 0 and msg.note in MAP:
                notes.append((t / m.ticks_per_beat, MAP[msg.note], msg.velocity))
    return round(bpm), sorted(notes)


def centre(notes, nudge=0):
    """Line the performance up with the bar. The recordings aren't reliably aligned to it, so
    try every offset (in 48ths of a beat, over a bar) and keep the one that puts the most
    weight on the 8th-note grid, kicks on 1 and 3 and the backbeat (snare, cross-stick or
    hi-hat foot) on 2 and 4."""
    import math
    near = lambda x, g: math.exp(-((x - round(x / g) * g) / 0.04) ** 2 / 2)
    def score(off):
        s = 0
        for b, n, v in notes:
            b -= off
            w = v / 127
            s += w * near(b, 0.5)
            beat = round(b) % BPB
            if abs(b - round(b)) < 0.1:
                if n == 36: s += w * (1.5 if beat == 0 else 0.7 if beat == 2 else -0.3)
                if n in (38, 40, 37, 44): s += w * (1.5 if beat in (1, 3) else -0.3)
        return s
    off = max((k / 48 for k in range(48 * BPB)), key=score)
    # then the fine offset: notes near a beat sit on it, on average (drummers push or lay back)
    dev = [b - off - round(b - off) for b, _, _ in notes if abs(b - off - round(b - off)) < 0.12]
    off += (statistics.median(dev) if dev else 0) + nudge
    return [(b - off, n, v) for b, n, v in notes if b - off >= 0]


def window(notes, start, length, early=0.12):
    """Notes from `start` for `length` beats, relative to it (a hit a hair early still counts)."""
    return [(b - start, n, v) for b, n, v in notes if start - early <= b < start + length - early]


def features(notes, length):
    """The (sound, 12th-of-a-beat slot) hits that aren't ghost notes: 16ths and triplets both
    land on a slot."""
    return {(n, round(max(b, 0) * 12) % (length * 12)) for b, n, v in notes if v >= 30}


def dist(a, b):
    """Jaccard distance: 0 the same hits, 1 nothing in common."""
    return 1 - len(a & b) / max(1, len(a | b))


# ---- swing: the looper delays every second 16th to swing% of its 8th ----

def swing_of(notes):
    """The 16th swing in a part (50 = straight), from where its second 16ths fall."""
    ps = [p for b, _, _ in notes if 0.15 < (p := b - int(b * 2) / 2) < 0.42]
    if len(ps) < 8:
        return 50
    s = round(statistics.median(ps) * 200)
    return s if s >= 54 else 50


def unswing(b, swing):
    """Where to write a note so that the looper's swing plays it at `b`."""
    if swing == 50:
        return b
    cell = int(b * 2) / 2 if b >= 0 else -((-b * 2) // 1 + 1) / 2
    q, m = b - cell, swing / 200
    return cell + (q * 0.25 / m if q < m else 0.25 + (q - m) * 0.25 / (0.5 - m))


def pack(notes, swing, length):
    out = []
    for b, n, v in notes:
        s = unswing(b, swing)
        s = s % length if s < 0 else s
        out.append([round(s, 3), n, v])
    return sorted(out)


def extract(path, nudge=0, n=1):
    """The performance's n most typical 2-bar grooves (the first the most typical; the others its
    variations, each a little unlike those before), each with a fill."""
    bpm, notes = read(path)
    notes = centre(notes, nudge)
    bars = int(notes[-1][0] // BPB)
    starts = [s for s in range(2, bars - 3, 2)]            # skip the count-in and the ending
    wins = {s: window(notes, s * BPB, 2 * BPB) for s in starts}
    busy = statistics.median(len(w) for w in wins.values())
    starts = [s for s in starts if len(wins[s]) >= 0.8 * busy]   # not a break or a breakdown
    feats = {s: features(w, 2 * BPB) for s, w in wins.items()}
    ranked = sorted(starts, key=lambda s: sum(dist(feats[s], feats[o]) for o in starts))
    picks = []
    for gap in (0.2, 0.1, 0.0):                   # unlike the ones picked, as far as there are
        for st in ranked:
            if len(picks) < n and st not in picks and all(dist(feats[st], feats[o]) >= gap for o in picks):
                picks.append(st)
    return [one(notes, bars, wins[st], bpm, i) for i, st in enumerate(picks)]


def one(notes, bars, groove, bpm, rank):
    """A groove of a performance and its fill (the rank-th most unlike it)."""
    swing = swing_of(groove)

    # The fill: a bar followed by a crash on the next downbeat, as unlike the groove as can be.
    # Only its last FILL beats play (the looper's fill is the end of the loop), so that's the part
    # compared with the groove's own last FILL beats of a bar.
    typical = [features(window(groove, i * BPB + BPB - FILL, FILL), FILL) for i in (0, 1)]
    landed = lambda bar: [(b, n, v) for b, n, v in window(notes, (bar + 1) * BPB, 0.25) if n in CYMBAL]
    cands = [bar for bar in range(2, bars - 2) if landed(bar)] or list(range(2, bars - 2))
    def score(bar):
        w = window(notes, bar * BPB + BPB - FILL, FILL)
        return min(dist(features(w, FILL), t) for t in typical) + 0.03 * sum(n in TOMS or n == 38 for _, n, _ in w)
    fbar = sorted(cands, key=score, reverse=True)[rank % len(cands)]
    fill = window(notes, fbar * BPB, BPB) + [(b + BPB, n, v) for b, n, v in landed(fbar)]
    return bpm, swing, pack(groove, swing, 2 * BPB), pack(fill, swing, BPB + 1)


# ---- the electronic row, programmed: one character per 16th, '.' = rest, 1-9 = velocity ----

def grid(parts, length):
    """One character per step, '.' a rest, 1-9 a hit's velocity. Steps are 16ths, or 32nds for a
    part written twice as long (hi-hat rolls); triplet 8ths or 16ths for 12/8 grooves (3 or 6 to
    the beat)."""
    out = []
    for note, steps in parts:
        steps = steps.replace(' ', '')
        div = len(steps) // length
        assert div in (3, 4, 6, 8) and len(steps) == length * div, (note, len(steps))
        for i, c in enumerate(steps):
            if c != '.':
                out.append([i / div, note, min(127, int(c) * 14)])
    return sorted(out)

# Each: (name, bpm, swing, kit, groove parts, fill parts). Written against each kit's own pads
# (the electronic kits put a sub, a zap or a noise snare where the acoustic ones have toms). A fill
# part's 17th character is its landing, on the next downbeat.
ELECTRONIC = [
    ('House', 124, 56, 'House', [
        (36, '9...9...9...9... 9...9...9...9...'),
        (39, '....8.......8... ....8.......8...'),
        (42, '3.5.3.5.3.5.3.5. 3.5.3.5.3.5.3.55'),
        (46, '..7...7...7...7. ..7...7...7...7.'),
        (54, '.4.4.4.4.4.4.4.4 .4.4.4.4.4.4.4.4'),
    ], [
        (36, '9...9...9.......'),
        (39, '....8.......8...'),
        (38, '........45566789'),
        (46, '..7...7.........'),
        (49, '................9'),
    ]),
    ('UK garage', 132, 62, 'House', [
        (36, '9.........9..... 9......8..9.....'),
        (39, '....9.......9... ....9.......9...'),
        (37, '.......4.......4 ...4...........4'),
        (42, '..5...5.5.5...5. ..5...5.5.5...55'),
        (46, '................ ..............6.'),
    ], [
        (36, '9.........9.....'),
        (39, '....9...........'),
        (38, '........4.5.6.78'),
        (45, '.........6......'),
        (43, '...........6....'),
        (41, '.............6.6'),
        (49, '................9'),
    ]),
    ('Techno', 130, 50, 'Techno', [
        (36, '9...9...9...9... 9...9...9...9...'),
        (42, '6.36.36.6.36.363 6.36.36.6.36.363'),
        (46, '..8...8...8...8. ..8...8...8...8.'),
        (39, '....7.......7... ....7.......7...'),
        (37, '...5.....5....5. ...5.....5..5.5.'),
    ], [
        (36, '9...9...........'),
        (42, '6.36.36.........'),
        (37, '...5....56565656'),
        (45, '........5..5..5.'),
        (41, '..........5..5.5'),
        (49, '................9'),
    ]),
    ('Electro', 120, 50, 'Techno', [
        (36, '9......9..9..... 9......9..9...9.'),
        (39, '....9.......9... ....9.......9...'),
        (42, '4.6.4.6.4.6.4.6. 4.6.4.6.4.6.4.66'),
        (56, '..5.....5...5... ..5.....5.....5.'),
    ], [
        (36, '9......9........'),
        (39, '....9...........'),
        (38, '........5.6.7.89'),
        (45, '.........6......'),
        (41, '..........6..6.6'),
        (49, '................9'),
    ]),
    ('Breakbeat', 130, 54, 'DnB', [
        (36, '9.........9..... 9.....9...9.....'),
        (38, '....9.......9... ....9.......9..4'),
        (40, '.......2.....2.. .2.....2........'),
        (42, '6.4.6.4.6.4.6.4. 6.4.6.4.6.4.6.4.'),
    ], [
        (36, '9.........9.....'),
        (38, '....9...7.7.8.88'),
        (43, '.........6......'),
        (45, '...........6....'),
        (42, '6.4.6.4.........'),
        (49, '................9'),
    ]),
    ('DnB', 174, 50, 'DnB', [
        (36, '9.........8..... 9.........8.7...'),
        (38, '....9.......9... ....9.......9...'),
        (40, '.......2.2.....2 ..2....2.2......'),
        (42, '6.4.6.4.6.4.6.4. 6.4.6.4.6.4.6.46'),
    ], [
        (36, '9.........8.....'),
        (38, '....9...6.6.7788'),
        (45, '.........7......'),
        (43, '...........7.7.7'),
        (42, '6.4.6.4.........'),
        (49, '................9'),
    ]),
    ('Dubstep', 140, 50, 'Dubstep', [
        (36, '9.........7..... 9.....7...7.....'),
        (38, '........9....... ........9.......'),
        (42, '5.4.5.4.5.4.5.4. 5.4.5.4.5.4.5.44'),
        (46, '..............6. ......6.......6.'),
    ], [
        (36, '9.........7.....'),
        (38, '........9.556677'),
        (45, '..........7..7..'),
        (42, '5.4.5.4.........'),
        (49, '................9'),
    ]),
    ('Trap', 140, 50, 'Dubstep', [
        (36, '9............... 9...............'),
        (41, '9......7..9..... 9.........7.....'),
        (39, '........9....... ........9.......'),
        (42, '5.3.5.3.5.3.5.3.5.3.5.3.5.3.4444 5.3.5.3.5.3.55555.3.5.3.4.4.4.4.'),
    ], [
        (36, '9...............'),
        (41, '9.....7.........'),
        (39, '........9.......'),
        (38, '..........4.5.67'),
        (45, '...........7..7.'),
        (49, '................9'),
    ]),
    # ---- more for the electronic kits' pages ----
    ('Deep house', 120, 54, 'House', [
        (36, '9...9...9...9... 9...9...9...9...'),
        (39, '....7.......7... ....7.......7...'),
        (46, '..6...6...6...6. ..6...6...6...6.'),
        (54, '3434343434343434 3434343434343434'),
        (37, '.......4......4. ...4...4......4.'),
    ], [
        (36, '9...9...9...9...'),
        (39, '....7.......7.7.'),
        (45, '........5..5....'),
        (43, '..............5.'),
        (41, '...............6'),
        (49, '................9'),
    ]),
    ('Disco', 118, 50, 'House', [
        (36, '9...9...9...9... 9...9...9...9...'),
        (38, '....8.......8... ....8.......8...'),
        (42, '6...6...6...6... 6...6...6...6...'),
        (46, '..7...7...7...7. ..7...7...7...7.'),
        (47, '......5...5.5... ......5...5..5..'),
    ], [
        (36, '9...9...9...9...'),
        (38, '....8...6.6.7789'),
        (46, '..7...7.........'),
        (49, '................9'),
    ]),
    ('Tech house', 125, 52, 'House', [
        (36, '9...9...9...9... 9...9...9...9...'),
        (39, '....8.......8... ....8.......8...'),
        (42, '..7...7...7...7. ..7...7...7...77'),
        (37, '...5..5....5..5. ...5..5....5.5..'),
        (51, '4.4.4.4.4.4.4.4. 4.4.4.4.4.4.4.4.'),
    ], [
        (36, '9...9...9...9...'),
        (39, '....8.......8.88'),
        (37, '...5..5.5.5.5...'),
        (49, '................9'),
    ]),
    ('Shuffle house', 122, 62, 'House', [
        (36, '9...9...9...9... 9...9...9...9...'),
        (39, '....8.......8... ....8.......8...'),
        (42, '.4.6.4.6.4.6.4.6 .4.6.4.6.4.6.4.6'),
        (46, '..5.......5..... ..5.......5...5.'),
        (54, '4444444444444444 4444444444444444'),
    ], [
        (36, '9...9...9.......'),
        (39, '....8.......8...'),
        (38, '........5.6.6.78'),
        (49, '................9'),
    ]),
    ('Afro house', 122, 56, 'House', [
        (36, '9...9...9...9... 9...9...9...9...'),
        (47, '..6.5..6..6.5.6. ..6.5..6..6.5..6'),
        (37, '...5..5....5..5. ...5..5....5..5.'),
        (54, '4.6.4.6.4.6.4.6. 4.6.4.6.4.6.4.6.'),
        (56, '6..6..6...6..6.. 6..6..6...6..6..'),
    ], [
        (36, '9...9...9...9...'),
        (47, '..6.5..6.6.6.66.'),
        (45, '........6..6....'),
        (43, '..............7.'),
        (49, '................9'),
    ]),
    ('Jackin', 126, 56, 'House', [
        (36, '9...9...9...9... 9...9...9...9...'),
        (39, '....8.......8..6 ....8.......8...'),
        (42, '4646464646464646 4646464646464646'),
        (46, '..7...7...7...7. ..7...7...7...7.'),
        (56, '.......5........ ...5...5........'),
    ], [
        (36, '9...9...9...9...'),
        (39, '....8...6.6.8.88'),
        (42, '4646464.........'),
        (49, '................9'),
    ]),
    ('Minimal', 126, 50, 'Techno', [
        (36, '9...9...9...9... 9...9...9...9...'),
        (37, '...5......5..5.. ...5......5...5.'),
        (42, '..6...6...6...6. ..6...6...6...6.'),
        (47, '.......4.......4 .....4.........4'),
        (39, '................ ............7...'),
    ], [
        (36, '9...9...9...9...'),
        (37, '...5..5..5..5.5.'),
        (47, '.......4...4.4.4'),
        (49, '................9'),
    ]),
    ('Industrial', 135, 50, 'Techno', [
        (36, '9...9...9...9.9. 9...9...9...9.9.'),
        (40, '....8.......8... ....8.......8...'),
        (42, '6464646464646464 6464646464646464'),
        (54, '.5.5.5.5.5.5.5.5 .5.5.5.5.5.5.5.5'),
    ], [
        (36, '9...9...9.9.9999'),
        (40, '....8...5.6.7.89'),
        (54, '.5.5.5.5........'),
        (49, '................9'),
    ]),
    ('Acid', 128, 54, 'Techno', [
        (36, '9...9...9...9... 9...9...9...9...'),
        (39, '....8.......8... ....8.......8...'),
        (46, '..7...7...7...7. ..7...7...7...7.'),
        (42, '5.5.5.5.5.5.5.5. 5.5.5.5.5.5.5.5.'),
        (56, '...6..6....6..6. ...6..6....6.6..'),
    ], [
        (36, '9...9...9...9...'),
        (39, '....8.......8.8.'),
        (56, '...6..6.6.6.6...'),
        (49, '................9'),
    ]),
    ('Detroit', 128, 52, 'Techno', [
        (36, '9...9...9...9... 9...9...9...9...'),
        (39, '....8.......8... ....8.......8...'),
        (42, '..7...7...7...7. ..7...7...7...7.'),
        (51, '5.5.5.5.5.5.5.5. 5.5.5.5.5.5.5.5.'),
        (45, '................ ..........5..5..'),
    ], [
        (36, '9...9...9...9...'),
        (39, '....8.......8...'),
        (45, '........6..6....'),
        (43, '..........6..6..'),
        (41, '..............66'),
        (49, '................9'),
    ]),
    ('Dub techno', 120, 54, 'Techno', [
        (36, '8...8...8...8... 8...8...8...8...'),
        (37, '......5.......5. ......5.....5...'),
        (46, '..5...5...5...5. ..5...5...5...5.'),
        (54, '..4...4...4...4. ..4...4...4...4.'),
    ], [
        (36, '8...8...8...8...'),
        (37, '......5...5.5.5.'),
        (46, '..5...5...5.....'),
        (49, '................7'),
    ]),
    ('Rolling', 132, 50, 'Techno', [
        (36, '9...9...9...9... 9...9...9...9...'),
        (54, '..6..6...6..6... ..6..6...6..6..6'),
        (42, '3636363636363636 3636363636363636'),
        (47, '.....4.....4.... .....4.......4..'),
        (39, '....7.......7... ....7.......7...'),
    ], [
        (36, '9...9...9...9...'),
        (54, '..6..6..6.6.6666'),
        (39, '....7.......7...'),
        (49, '................9'),
    ]),
    ('Amen', 168, 50, 'DnB', [
        (36, '9.9.......99.... 9.9.......9.....'),
        (38, '....9..7.7..9..7 ....9..7.7....7.'),
        (42, '6.6.6.6.6.6.6.6. 6.6.6.6.6.6.6.6.'),
        (49, '................ ..........7.....'),
    ], [
        (36, '9.9.......9.....'),
        (38, '....9..7.7.79.87'),
        (42, '6.6.6.6.6.......'),
        (49, '................9'),
    ]),
    ('Two-step', 174, 50, 'DnB', [
        (36, '9.........9..... 9.........9.....'),
        (38, '....9.......9... ....9.......9...'),
        (40, '..2....2.2...2.. ..2....2.2.....2'),
        (41, '9.........9..... 9..........9....'),
        (42, '5.5.5.5.5.5.5.5. 5.5.5.5.5.5.5.55'),
    ], [
        (36, '9.........9.....'),
        (38, '....9...6.6.7.88'),
        (41, '9.........9.....'),
        (49, '................9'),
    ]),
    ('Liquid', 172, 50, 'DnB', [
        (36, '9......9..9..... 9......9........'),
        (38, '....9.......9... ....9.......9...'),
        (42, '6.46.46.6.46.46. 6.46.46.6.46.46.'),
        (54, '..5...5...5...5. ..5...5...5...5.'),
        (51, '4...4...4...4... 4...4...4...4...'),
    ], [
        (36, '9......9........'),
        (38, '....9.......7.88'),
        (54, '..5...5...5...5.'),
        (56, '............5...'),
        (49, '................9'),
    ]),
    ('Jungle', 165, 52, 'DnB', [
        (36, '9.9.......9..... 9.........9.9...'),
        (38, '....9..6.6..9..6 ....9..6..6.9...'),
        (40, '.2...2.....2...2 .2.2.......2...2'),
        (42, '6.4.6.4.6.4.6.4. 6.4.6.4.6.4.6.4.'),
        (43, '................ ..............6.'),
    ], [
        (36, '9.9.......9.....'),
        (38, '....9..6.6.6.7.8'),
        (45, '........6.......'),
        (43, '..........6.....'),
        (49, '................9'),
    ]),
    ('Halftime', 170, 50, 'DnB', [
        (36, '9.......9.9..... 9.........9.....'),
        (38, '........9....... ........9.......'),
        (42, '5.5.5.5.5.5.5.5. 5.5.5.5.5.5.5.5.'),
        (41, '9.........9..... 9.........9.....'),
        (47, '................ ..............7.'),
    ], [
        (36, '9.......9.......'),
        (38, '........9...7.88'),
        (47, '..........6.....'),
        (49, '................9'),
    ]),
    ('Neurofunk', 174, 50, 'DnB', [
        (36, '9.........9..9.. 9.........9.....'),
        (38, '....9.......9... ....9.......9...'),
        (47, '...........5.... ...5.......5....'),
        (41, '9.........9..9.. 9.........9.....'),
        (42, '5.5.5.5.5.5.5.5. 5.5.5.5.5.5.5.55'),
    ], [
        (36, '9.........9..9..'),
        (38, '....9...7.7.8.88'),
        (47, '...........5....'),
        (56, '............9...'),
        (49, '................9'),
    ]),
    ('Halfstep', 140, 50, 'Dubstep', [
        (36, '9............... 9.........7.....'),
        (38, '........9....... ........9.......'),
        (42, '5.5.5.5.5.5.5.5. 5.5.5.5.5.5.5.5.'),
        (54, '..4...4...4...4. ..4...4...4...4.'),
    ], [
        (36, '9.........7.....'),
        (38, '........9...7.7.'),
        (45, '.............6.6'),
        (49, '................9'),
    ]),
    ('Brostep', 150, 50, 'Dubstep', [
        (36, '9.....9...9..... 9.....9...9.....'),
        (38, '........9....... ........9.......'),
        (47, '..........7...7. ..7.......7...7.'),
        (42, '5.5.5.5.5.5.5.5. 5.5.5.5.5.5.5.5.'),
        (43, '................ ............9...'),
    ], [
        (36, '9.....9...9.....'),
        (38, '........9.6.7.88'),
        (47, '..7.......7.....'),
        (56, '............9...'),
        (49, '................9'),
    ]),
    ('Riddim', 140, 50, 'Dubstep', [
        (36, '9.......9....... 9.......9.......'),
        (38, '........9....... ........9.......'),
        (40, '..5...5...5...5. ..5...5...5...5.'),
        (42, '6.6.6.6.6.6.6.6. 6.6.6.6.6.6.6.6.'),
    ], [
        (36, '9.......9.......'),
        (38, '........9...7.7.'),
        (40, '..5...5...5.5.5.'),
        (49, '................9'),
    ]),
    ('Deep dub', 140, 56, 'Dubstep', [
        (36, '9.........9..... 9.........9.....'),
        (38, '........9....... ........9.......'),
        (37, '......5.......5. ......5.....5...'),
        (54, '3434343434343434 3434343434343434'),
        (41, '9............... 9...............'),
    ], [
        (36, '9.........9.....'),
        (38, '........9.......'),
        (37, '......5...5.5.5.'),
        (49, '................7'),
    ]),
    ('Grime', 140, 50, 'Dubstep', [
        (36, '9..9......9..... 9..9......9..9..'),
        (39, '........9....... ........9.......'),
        (42, '6.6.6.6.6.6.6.6. 6.6.6.6.6.6.6.6.'),
        (47, '.............6.. ......6......6..'),
    ], [
        (36, '9..9......9.....'),
        (39, '........9...8.88'),
        (47, '......6......6..'),
        (49, '................9'),
    ]),
    ('Drill', 142, 50, 'Dubstep', [
        (36, '9......9...9.... 9.......9..9....'),
        (38, '........9....... ........9.....6.'),
        (42, '5.3.5.3.5.3.5.3.5.3.5.3.555.5.3. 5.3.5.3.5.3.5.3.5.3.5.3.5.3.5555'),
        (41, '9......9...9.... 9.......9.......'),
    ], [
        (36, '9......9........'),
        (38, '........9...7.88'),
        (41, '9......9........'),
        (49, '................9'),
    ]),
]

# The Percussion kit's grooves, programmed against its pads: 36 tumba, 38 conga, 39 bongo low, 37 bongo
# high, 42 cajon, 44 timbale, 46 shaker, 40 tambourine, 41 claves, 43 woodblock, 45 agogo, 47 cowbell,
# 49 guiro, 51 cabasa, 54 triangle, 56 darbuka. 12/8 grooves are written in triplet 8ths (3 a beat).
PERCUSSION = [
    ('Tumbao', 100, 50, 'Percussion', [
        (41, '9.....9.....9... ....9...9.......'),
        (38, '....7.......9.9. ....7.......9.9.'),
        (36, '9.....6......... 9.....6.........'),
        (47, '9...9...9...9... 9...9...9...9...'),
        (49, '6.46..6.6.46..6. 6.46..6.6.46..6.'),
    ], [
        (38, '....7...6.6.7.89'),
        (36, '9.....6.........'),
        (44, '............7.89'),
        (47, '9...9...........'),
        (44, '................9'),
    ]),
    ('Bembe', 108, 50, 'Percussion', [
        (45, '9.99.9.9.99. 9.99.9.9.99.'),
        (46, '645645645645 645645645645'),
        (36, '9.....9..... 9.....9.....'),
        (38, '...7.....7.9 ...7.....7.9'),
        (37, '..5..5..5..5 ..5..5..5..5'),
    ], [
        (45, '9.99.9......'),
        (38, '...7.97.97.9'),
        (36, '9.....9.....'),
        (44, '.........7899'),
    ]),
    ('Batucada', 100, 56, 'Percussion', [
        (36, '6.......9....... 6.......9.......'),
        (40, '7357735773577357 7357735773577357'),
        (45, '9..9..9...9.9... 9..9..9...9.9...'),
        (46, '5555555555555555 5555555555555555'),
        (38, '..6...6...6..6.. ..6...6...6..6..'),
    ], [
        (36, '6.......9.......'),
        (40, '7357735777777777'),
        (44, '........6.6.7.89'),
        (44, '................9'),
    ]),
    ('Baião', 92, 50, 'Percussion', [
        (36, '9..9....9..9.... 9..9....9..9....'),
        (54, '7597759775977597 7597759775977597'),
        (38, '....7.......7... ....7.......7.7.'),
        (46, '..5...5...5...5. ..5...5...5...5.'),
    ], [
        (36, '9..9....9..9....'),
        (54, '7597759775977597'),
        (38, '....7...7.7.7.99'),
        (36, '................9'),
    ]),
    ('Maqsum', 96, 50, 'Percussion', [
        (36, '9.......9....... 9.......9.......'),
        (56, '..8...8.....8... ..8...8.....8...'),
        (40, '...4.4.....4.4.4 ...4.4.....4.4.4'),
        (46, '4.4.4.4.4.4.4.4. 4.4.4.4.4.4.4.4.'),
    ], [
        (36, '9.......9.......'),
        (56, '..8...8.6.6.7.89'),
        (36, '................9'),
    ]),
    ('Rumba', 100, 50, 'Percussion', [
        (41, '9......9....9... ....9...9.......'),
        (42, '9..7..9...9.7... 9..7..9...9.7...'),
        (38, '......7.....9.9. ......7.....9.9.'),
        (46, '5555555555555555 5555555555555555'),
    ], [
        (42, '9..7..9.7.7.7.9.'),
        (38, '......7.....9.99'),
        (41, '9......9........'),
        (42, '................9'),
    ]),
    ('Afro', 110, 54, 'Percussion', [
        (47, '9.9.9.99.9.9.9.9 9.9.9.99.9.9.9.9'),
        (51, '5555555555555555 5555555555555555'),
        (38, '..7...7.7...9.9. ..7...7.7...9.9.'),
        (36, '9.......9.....6. 9.......9.....6.'),
        (41, '9.....9.....9... ....9...9.......'),
    ], [
        (47, '9.9.9.99........'),
        (38, '..7...7.7.7.9999'),
        (36, '9.......9.......'),
        (44, '................9'),
    ]),
    ('Dembow', 95, 50, 'Percussion', [
        (36, '9...9...9...9... 9...9...9...9...'),
        (44, '...9..9....9..9. ...9..9....9..9.'),
        (46, '5.5.5.5.5.5.5.5. 5.5.5.5.5.5.5.5.'),
        (38, '......6.......6. ......6.......6.'),
    ], [
        (36, '9...9...9...9...'),
        (44, '...9..9.9.9.9.99'),
        (46, '5.5.5.5.........'),
        (44, '................9'),
    ]),
]


# ---- variations of a programmed groove: a set of 4 is it, busier, a moved kick, stripped back ----

TIME = {42, 44, 46, 51, 54}                        # the time-keepers (hats, ride, shaker)
TIME_PERCUSSION = {46, 51, 54, 40}                 # on the Percussion kit: shaker, cabasa, triangle, tambourine


def busier(notes, time, perc=False):
    """Busier: a closed hat (on the Percussion kit, the shaker) on every 16th no time-keeper plays,
    open accents on the and-of-4s if those were all taken, and ghost snares (congas) before the
    backbeats."""
    hat, accent, ghost = (46, 54, 38) if perc else (42, 46, 38)
    taken = {round(b * 4) for b, n, v in notes if n in time}
    out = [list(x) for x in notes]
    free = [st for st in range(32) if st not in taken]
    for st in free:
        out.append([st / 4, hat, 56 if st % 2 else 70])
    if not free:
        out = [x for x in out if not (x[1] in time and round(x[0] * 4) in (14, 30))] + [[3.5, accent, 100], [7.5, accent, 100]]
    for b in (1.75, 5.75, 7.25):
        if not any(n == ghost and abs(x - b) < 0.01 for x, n, _ in out):
            out.append([b, ghost, 50])
    return sorted(out)


def pickup(notes, perc=False):
    """A short pickup at the end of bar 2: toms (congas and bongos on the Percussion kit)."""
    hi, lo = (37, 38) if perc else (45, 43)
    out = [list(x) for x in notes if x[0] < 7]
    return sorted(out + [[7.0, hi, 90], [7.25, hi, 80], [7.5, lo, 95], [7.75, lo, 105]])


def moved_kick(notes, kick=36):
    """The kick pushed: a pickup into beat 3 of bar 2, an and-of-4 in it, and one off beat 2."""
    out = [list(x) for x in notes if not (x[1] == kick and abs(x[0] - 6) < 0.01)]
    for b, v in ((5.75, 98), (6.5, 112), (7.5, 84), (1.75, 70)):
        if not any(n == kick and abs(x - b) < 0.01 for x, n, _ in out):
            out.append([b, kick, v])
    return sorted(out)


def stripped(notes, time, kick=36):
    """Back to the bones: no ghost notes, the time-keepers on 8ths only, and bar 2's kick sparse."""
    out = []
    for b, n, v in notes:
        if v < 50:
            continue
        if n in time and abs(b * 2 - round(b * 2)) > 0.01:
            continue
        if n == kick and b >= 4 and abs(b - round(b)) > 0.01:
            continue
        out.append([b, n, v])
    return out if len(out) >= 4 else [list(x) for x in notes if x[2] >= 30]


def variations(notes, kit):
    perc = kit == 'Percussion'
    time = TIME_PERCUSSION if perc else TIME
    tries = [busier(notes, time, perc), moved_kick(notes), stripped(notes, time),
             pickup(notes, perc), busier(moved_kick(notes), time, perc), pickup(stripped(notes, time), perc)]
    out, seen = [], {tuple(map(tuple, sorted(notes)))}
    for v in tries:                                  # three, each unlike the groove and each other
        key = tuple(map(tuple, sorted(v)))
        if key not in seen and len(out) < 3:
            seen.add(key)
            out.append(v)
    return out


def fill_of(parts):
    """A fill bar: each part one bar long, plus an optional last character, its landing on the
    next downbeat."""
    body, land = [], []
    for k, s in parts:
        s = s.replace(' ', '')
        if len(s) % BPB == 1:
            if s[-1] != '.':
                land.append([BPB, k, min(127, int(s[-1]) * 14)])
            s = s[:-1]
        body.append((k, s))
    return sorted(grid(body, BPB) + land)


def show(name, notes, length):
    names = {36: 'K', 38: 'S', 40: 'RS', 37: 'X', 39: 'Cl', 42: 'CH', 44: 'PH', 46: 'OH', 41: 'T1', 45: 'T3', 47: 'T4', 49: 'Cr', 51: 'Rd', 54: 'Tb'}
    print(f'  {name}')
    for note in sorted({n for _, n, _ in notes}):
        row = ['.'] * (length * 4)
        for b, n, v in notes:
            i = round(b * 4)
            if n == note and i < len(row):
                row[i] = str(min(9, v * 10 // 128))
        print(f'   {names.get(note, note):>3} ' + ' '.join(''.join(row[i:i + 16]) for i in range(0, len(row), 16)))


def main():
    root = Path(sys.argv[1])
    PER_KIT = 32                                       # a kit's page: all 32 pads
    kits = {}
    for row, name, path, kit, *nudge in PICKS:
        kits.setdefault(kit, []).append(name)
    for name, bpm, swing, kit, *_ in ELECTRONIC + PERCUSSION:
        kits.setdefault(kit, []).append(name)
    def count(kit, name):                              # how many in its set: 32 over the kit's grooves
        names = kits[kit]
        return PER_KIT // len(names) + (names.index(name) < PER_KIT % len(names))

    grooves, sets = [], 0
    def add(name, row, kit, bpm, swing, notes, fill, k):
        grooves.append({'name': name if k == 0 else f'{name} {k + 1}', 'row': row, 'bpm': bpm, 'swing': swing, 'kit': kit,
                        'bars': 2, 'notes': notes, 'fill': fill, 'set': sets})
    for row, name, path, kit, *nudge in PICKS:
        for k, (bpm, swing, notes, fill) in enumerate(extract(root / path, *(nudge or [0]), n=count(kit, name))):
            add(name, row, kit, bpm, swing, notes, fill, k)
        sets += 1
    for rows, group in ((3, ELECTRONIC), (1, PERCUSSION)):
        for name, bpm, swing, kit, notes, fill in group:
            n, f = grid(notes, 2 * BPB), fill_of(fill)
            for k, v in enumerate([n] + variations(n, kit)):
                if k < count(kit, name):
                    add(name, rows, kit, bpm, swing, v, f, k)
            sets += 1

    if '--show' in sys.argv:
        for g in grooves:
            print(f"{g['name']}  {g['bpm']} BPM  swing {g['swing']}  {g['kit']}")
            show('groove', g['notes'], 2 * BPB)
            show('fill', g['fill'], BPB + 1)

    # The browser's 32 (the first of each of the first 24 recorded and 8 programmed sets) keep
    # their places: it shows those on its 32 pads. The rest follow, for the Mac's kit pages, which
    # show a kit's grooves set by set (`set`).
    firsts = [g for g in grooves if g['set'] < 24 + 0 and g['name'] in [p[1] for p in PICKS[:24]]] \
        + [g for g in grooves if g['name'] in [e[0] for e in ELECTRONIC[:8]]]
    rest = [g for g in grooves if not any(g is f for f in firsts)]
    order = sorted(firsts, key=lambda g: g['row']) + sorted(rest, key=lambda g: (g['kit'], g['set']))
    body = ',\n'.join('  ' + json.dumps(g, separators=(',', ':')) for g in order)
    OUT.write_text(
        '// Generated by tools/build_grooves.py: don\'t edit. The recorded grooves are from the Groove MIDI\n'
        '// Dataset (Magenta, CC BY 4.0); the electronic and percussion ones are programmed. Each names\n'
        '// the kit it was made for and its set (a groove and its variations). Notes: [beat, GM drum\n'
        '// note, velocity].\n'
        f'export default [\n{body},\n];\n')
    print(f'wrote {OUT} ({OUT.stat().st_size} bytes, {len(order)} grooves)')


if __name__ == '__main__':
    main()
