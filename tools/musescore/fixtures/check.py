# /// script
# dependencies = ["mido", "scipy"]
# ///
"""Check MIDI and a standalone WAV export of the horn-and-divisi fixture."""
import argparse
from collections import Counter
from pathlib import Path

import mido
import numpy as np
from scipy.io import wavfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("midi", type=Path)
parser.add_argument("wav", type=Path)
args = parser.parse_args()
mid = mido.MidiFile(args.midi)
attacks, releases, tempos = Counter(), Counter(), {}
for track in mid.tracks:
    tick = 0
    for msg in track:
        tick += msg.time
        beat = tick / mid.ticks_per_beat
        if msg.type == "set_tempo":
            tempos[beat] = round(mido.tempo2bpm(msg.tempo))
        if msg.type in ("note_on", "note_off"):
            events = attacks if msg.type == "note_on" and msg.velocity else releases
            events[(msg.note, beat)] += 1

# Three quarter beats per bar. The printed C4 horn sounds as E-flat 3.
expected = {(51, 0): 1, (55, 3): 1, (50, 6): 1}
assert attacks == expected, attacks
# Studio releases on the last tick before the following bar.
for pitch, beat in [(51, 6), (55, 6), (50, 9)]:
    assert sum(n for (p, b), n in releases.items()
               if p == pitch and abs(b - beat) <= 1.01 / mid.ticks_per_beat) == 1, releases
assert tempos[0] == 72 and tempos[6] < 90 and 90 in tempos.values(), tempos

rate, samples = wavfile.read(args.wav)
signal = samples.astype(float)
if np.issubdtype(samples.dtype, np.signedinteger):
    signal /= -float(np.iinfo(samples.dtype).min)
# Exposed horn, overlapping main cello, then exposed divisi cello.
for seconds in (0.6, 3.1, 5.8):
    segment = signal[int(seconds * rate):int((seconds + 0.4) * rate)]
    assert len(segment) and np.mean(segment ** 2) > 1e-10, seconds
print("Verified sounding pitches, tied release, both cello entries, tempos, fermata and WAV activity.")
