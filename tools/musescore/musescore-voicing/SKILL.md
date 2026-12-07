---
name: musescore-voicing
description: Choose and audition chamber or orchestral MuseSounds, adjust MuseScore mixer balance, capture a named mixer preset, or reuse one on another score while retaining performer adjustments.
---

## Horn chamber music preferences

For horn with strings, start with the MuseSounds edition of **Spitfire Chamber Strings** throughout the ensemble. Assign first and second violins to their respective chairs when both are present. Give two viola parts separate mixer channels and positions with the same viola patch. Use **Berlin Brass Horn 1** for the featured horn. For a second player, start with Berlin Brass Horn 2 and check the balance of exposed duets. The [Mozart quintet preset](presets/mozart-horn-quintet.json) captures the approved Rondo sounds, levels, pan, and sends. Supply it with `--preset` for a matching quintet, or map individual roles for a different lineup. Use the established Strauss preset for its own orchestration.

Listen for a round horn tone, a clear entrance at piano, and an accent that settles into the sustain. Balance the horn against the combined strings in an actual quiet passage. If an accent triggers an edgy sample, try a gentler playback dynamic and shape the release before changing the overall horn fader. Preserve the printed marking when changing its playback interpretation. Treat gains as score-specific.

For a reference performance, compare the same movement at matched loudness. Check repeat choices, phrase timing, fermatas, and horn attacks against the recording. For auditions, offer each distinct MuseSounds patch once and switch at the same musical position.

## Mixer workflow

Use Python 3 with `scripts/mixer.py` relative to this skill. For a new score with the Strauss orchestration, open `presets/Strauss Horn Concerto Orchestra.mscz` and Save As. Its single empty measure carries the 17-part setup. To voice an existing score use the JSON preset and the commands below.

1. Inspect the target and the latest owner-adjusted mix. Compare the saved MSCZ with any newer sibling MSCZ autosave if the score is open. Match roles by part name, including solo horn versus second horn and main versus divisi cellos. Record resource ID, pack, gain, balance, sends and buses. Preserve explicit owner level changes. The Strauss preset captures the Spitfire Solo Horn at +6 dB.
2. Select voices from libraries installed and playable on this machine. Check a known working score or the Mixer for the exact resource and player. Pair distinct chairs where available. Preserve transposition, staff notation, dynamics and sound flags when changing a patch. MIDI programs identify fallback families. The MuseSounds sampler assignment controls Studio audio.
3. Capture or apply to a fresh path. Full application requires all roles and matching instruments and copies the buses. Explicit mapping applies selected roles and leaves the target buses in place. A mapping permits a different target instrument definition, so confirm the target register and section size before using it. Track mute and solo states survive application. Review active solos and mutes before rendering.

```sh
python3 scripts/mixer.py inspect "working.mscz"
python3 scripts/mixer.py capture "working.mscz.autosave" "my-orchestra.json" --name "My Orchestra"
python3 scripts/mixer.py apply "input.mscz" "voiced.mscz"
python3 scripts/mixer.py apply "input.mscz" "solo-adjusted.mscz" --map "Solo Horn in E♭=Horn Solo"
```

Supply `--preset PATH` to apply another captured preset. For several roles pass one mapping per role. A track reported as “profile default” has no explicit saved patch. Initialize its desired sound in Studio before capturing that mixer.

4. Reopen the result, inspect the saved assignments, then render with the adjacent toolkit’s `render.py SCORE NEW_DIRECTORY wav` using Python 3. WAV gets its own Studio process. If a batch export failed after writing notation or MIDI, retry audio separately in a fresh directory. Check waveform level, clipping, and entrances in the mix. For overlapping instruments, use a disposable copy with staggered sustained notes or render isolated tracks and check energy in each expected interval. Listen for attacks, balance, room and release. Disclose any checks limited to file inspection or signal analysis.

Resolve the installed skill directory to its real path to find the toolkit. The preset files contain sound assignments and settings. Playback on another machine requires the corresponding sound libraries.
