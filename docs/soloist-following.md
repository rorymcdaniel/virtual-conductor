# Soloist following

The performer confirmed this design on 2026-10-31. The initial integrated
implementation is available through **Live following…** in the app.

## Confirmed decisions

- The performer configures wait points directly in the app by measure and beat.
- Accompaniment must wait for the soloist at these points before continuing.
- A wait releases when the app recognizes the expected solo entrance, rather
  than any new note or incidental sound.
- The performer enters the measure and beat in the app; the app infers the
  expected pitch from the solo part in MusicXML at that location.
- An on-time expected entrance lets accompaniment continue seamlessly through
  the wait point. It pauses only if that entrance has not occurred.
- When a wait point follows a caesura rendered into the accompaniment WAV,
  listening for the entrance begins as soon as the score reaches the pause.
  The player can lengthen a written grace note and cue the orchestra with
  its principal note, even while the recorded pause still has time to run.
- While waiting, accompaniment falls silent rather than sustaining the
  preceding sound. This is an initial decision to revisit after testing.
- Between wait points, tempo following is bounded by a global, configurable
  tolerance, defaulting to ±10% of the planned tempo at the current location.
- The tempo tolerance is a firm limit. If the soloist slows below the allowed
  minimum between wait points, accompaniment keeps moving at that minimum,
  even if it gets ahead of the soloist. It does not stop to recover alignment.
- If tracking becomes uncertain between wait points, accompaniment holds its
  current playback rate while listening for a consistent phrase. It keeps moving
  within the chosen tolerance, and written tempo changes still apply. This replaces
  the original return-to-planned-tempo fallback; see [tempo confidence](following-tempo-confidence.md).
- When tracking recovers, accompaniment restores alignment through gradual
  tempo adjustments within the configured tolerance. It must not skip or
  replay music to catch up: continuity for the listener takes priority over
  immediate alignment.
- The intended listening setup uses headphones, including open-back headphones
  with modest accompaniment leakage and the solo instrument prominent at the
  microphone. Speaker playback is outside the initial scope. Recognition with
  headphone leakage needs real-world testing.
- Right Arrow, already sent by the performer's foot pedal, manually releases a
  wait when entrance recognition fails.
- **Follow written cadenzas** uses the selected solo staff and orchestral rests
  to establish free passages. **Use pedal passages** gives the performer control
  over the return for an improvised or personal cadenza. Both modes keep the
  performer’s entered free passages and wait points. See the
  [current cadenza controls](../README.md#live-soloist-following).
- In these passages, free following tracks the performer's position through
  the written solo part, allowing extreme rubato and pauses beyond the global
  tempo tolerance.
- At the start of a configured solo passage, the clicks end on
  the written boundary. The preceding orchestral sound can ring out in the WAV
  while the conductor follows the soloist. The release ends when the recording
  goes quiet or the next orchestral entrance is reached.
- After a freely followed passage, the orchestra returns at the planned tempo,
  then resumes following within the global tolerance. Extreme rubato at the
  end of the solo passage does not determine the orchestral return tempo.
- The planned-tempo return also applies when the solo part has a rest at the
  orchestral re-entry. Proposed timing is to count the written rest at planned
  tempo after recognizing the final solo note's end; the exact recognition and
  timing behavior needs validation.
- Initially, free following is restricted to unaccompanied passages. Manually
  enabling it while orchestral audio is sounding is deferred and may be
  reconsidered after testing.
- If the app loses the soloist's position during free following, the orchestra
  remains silent until tracking recovers or Right Arrow cues the orchestral
  return. It must not return on a timer while tracking is uncertain.
- Provide a prominent, hard-to-miss visual indication when the app loses the
  soloist's position. This is especially important during initial testing.
- Clearly distinguish "Waiting for you" during a recognized deliberate pause
  from "Tracking lost" when the app is uncertain of the soloist's position.
  Both states must be prominent and readable while playing.
  Entering a configured solo passage keeps the ordinary Following display.
  After a matched note releases, allow the written rest and one beat for a
  breath before displaying a wait. Explicit wait points still cue immediately.
- Following must tolerate occasional wrong or missed notes by recognizing
  position from the surrounding phrase. At an explicit wait point, the
  expected entrance remains required unless the performer uses Right Arrow.
- For this feature, score notation and MusicXML fermatas do not create wait
  points. Direct configuration is preferred for reliable, explicit performance
  control.
- Live following has an on/off switch for fixed-playback rehearsal and
  comparison testing. Existing pedal-controlled cadenzas work in either mode.

## Acceptance checks

- Exercise both on-time and delayed expected entrances, unrelated notes, and
  Right Arrow release at configured wait points.
- Verify bounded tempo changes, continuous playback during loss and recovery
  of tracking, and tolerance of occasional wrong or missed notes.
- Verify configured free-passage boundaries, extreme rubato and pauses,
  planned-tempo return, and silence during uncertain free following.
- Verify cadenza precedence, following disabled, and visibly distinct waiting
  and tracking-lost states.
- Test with the performer's open-back headphones and microphone. Assess audible
  return latency, recognition reliability, and audio quality during tempo
  changes; document remaining real-world limitations.

## Engineering details to validate

- Entrance recognition and return timing, including solo rests before re-entry.
- Tracking confidence, fallback timing, and smoothing of tempo adjustments.
- MusicXML interpretation and alignment with the accompaniment recording.

## Initial implementation and practical limits

- Pitch-preserving time stretching adjusts the existing WAV and its clicks
  together. The conducting position uses the adjusted playback clock.
- Start opens the selected microphone and waits for it to deliver audio before
  the preparatory gesture. A USB input that briefly stops while being connected
  gets a startup retry on the same device. The full configured count-in follows.
- Live following receives each microphone render block through an audio sink.
  The [Scarlett 2i2 measurements](research/scarlett-live-input-latency.md)
  describe the effect on input latency. To repeat the delivery-age check on an
  authorized device, run
  `VC_LATENCY_INPUT="Scarlett 2i2 USB" swift test --filter testLiveMicrophoneDeliveryLatencyOnThisMac`.
- Live analysis uses a bounded microphone queue, shared 40 ms pitch-analysis
  windows at 10 ms sample-clock intervals, and local phrase matching. It tolerates nearby skipped/wrong notes and detects
  repeated-pitch articulation from amplitude dips. It is not a general-purpose
  score follower for arbitrary jumps, multiphonics, or chords.
- MusicXML concert pitches include chromatic and octave transposition. The
  existing import constraints still apply: linear 4/4, no pickups, repeats,
  jumps, grace notes that add time to the measure, or unsupported playback ornaments.
  Ordinary grace notes leave the written beat grid intact. Export matching
  accounts for their MIDI attacks and for repeated pitches in marked single-note
  or chord tremolos. Unsupported
  scores retain fixed playback; following explains why it cannot start.
- Explicit waits accept fractional beats but must coincide with a solo note
  attack. An attack recognized just before its boundary queues adjacent audio
  continuously. Later recognition starts the prepared return immediately;
  microphone analysis and output latency remain audible timing limits. Truly
  simultaneous reactive entrances cannot be guaranteed before instrument tests.
- After the final solo note releases, any remaining notated rest is counted at
  the planned tempo. When the solo has a note at the orchestral return, that
  entrance supplies the return cue. Right Arrow remains the fallback.
- If the orchestral return lies inside a sustained solo note, there is no
  observable attack or release at that internal beat. The app displays an
  explicit pedal cue request rather than guessing the duration of extreme
  rubato inside that note.
- A quiet microphone cannot always distinguish a deliberate pause from a
  missed note or an undetected instrument. The display reports the recognizer's
  confidence, not certain knowledge of the performer's intention.
- Headphone leakage has a synthetic signal test. Real horn playing, actual
  open-back headphone leakage, and perceived orchestral stretching quality
  remain unvalidated. Repeated identical notes without detectable articulation
  and ambiguous repeated phrases are particular cases to try.
- Live following and long-rest cues share the current solo staff. A reread or
  **Keep it** can retain that selection when the app can establish that it is
  still the same score. Saving **Live following…** stores the staff, wait
  points, free passages, and enable switch against the exact MIDI and MusicXML
  bytes. Changed exports without saved settings for that exact pair start with
  following off and no saved instructions, even when the staff is retained.
  The tempo tolerance is global. Original scores, WAV exports, and recorded
  takes are never changed by live following.

## Reproducible checks

`swift test` covers concert-pitch extraction, configured free passages, cadenza
precedence, pitch detection with synthetic leakage, bounded tempo and fallback,
repeated-pitch articulation, capture overflow, and live transport transitions.
The live transport tests inject a microphone and audio clock; one feeds synthetic
PCM through the streaming analysis path to release an expected entrance.

For a disposable app fixture, run `python3 Scripts/generate-following-fixture.py`.
Load the three files in `.build/following-smoke/`, select **Solo**, and enable
following. Add a free passage from measure 1 beat 1 to measure 3 beat 1. Measures 1–2 are unaccompanied; the orchestra enters at measure 3.
The written solo repeats C4–D4–E4–F4 in concert pitch. A wait at measure 3, beat 1
expects C4. No user music is included in this fixture.

Validation on 2026-10-31: the full suite passed with warnings treated as errors
(93 tests, one opt-in hardware check skipped). The release app builds and
launches. Automated UI inspection reached the new main-window control, but the
existing export picker kept its confirmation button disabled for the generated
MIDI. File-type-filter experiments did not resolve it and were reverted; a full
loaded-score UI walkthrough remains unverified. Real microphone/device binding,
instrument recognition, and perceived audio timing still need an owner trial.

Strauss opening replay, 2026-10-31. The orchestra starts at planned tempo on
the recognized return. A steady lead-in within the tolerance can guide the
next tempo adjustments even while the soloist holds the return note. Uneven
or extreme rubato still leaves the return at planned tempo until fresh attacks
establish a pace.

A local check used the matching Strauss exports and a synthetic horn playing
the written opening at 94%, 100%, and 106% of planned tempo, with 10% tolerance.
The check rendered the accompaniment WAV offline through Apple's pitch-preserving
time stretch at the rates commanded by the follower. It compared 21 distinct
orchestral attack positions against the horn timeline, measuring the two exposed
entrances by their rise from silence and locating the others by matching short
stretches of the recorded sound to the source WAV. Approximate worst absolute
offsets changed from 96 to 51 ms, 68 to 48 ms, and 168 to 52 ms, respectively.
The replay excludes physical microphone and headphone latency.

Beat detection was revised on 2026-11-12 to preserve every analysis frame in
batched microphone delivery and share articulation/pitch analysis with Record
interpretation. See [reproduction, acceptance checks, and limits](beat-detection-validation.md).
