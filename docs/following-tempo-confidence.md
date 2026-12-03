# Following tempo confidence

## Accepted behavior

During the owner's rehearsal, the accompaniment accelerated around measure 27
although the MIDI and score stayed at approximately 108 BPM. A local diagnostic
reproduced the tracker mistaking sounds for later notes and treating those jumps
as faster playing. The owner approved holding the last trusted tempo whenever
the match is uncertain.

- Uncertain note matches must not accelerate or slow the orchestra, either through
  the tempo estimate or through correction of its position relative to the soloist.
- A consistent phrase must still allow genuine tempo changes within the chosen
  tolerance. The score's written tempo changes continue to apply.
- Small expressive changes remain responsive. A large change needs more evidence
  than three sustained-note attacks; while it is unconfirmed, carry the established
  pulse through the notes and any following solo rest.
- Missed or wrong notes must not leave the tracker permanently ahead of the player.
- While confidence is being recovered, hold the current playback rate. Start and
  manually cued returns continue to use the planned tempo.
- Existing free-following, wait-point, and manual cadenza behavior is preserved.
- Existing local diagnostic reports remain readable. The owner's score, audio,
  following settings, and tempo tolerance are not changed by this fix.

## Evidence

The saved diagnostic replay reproduced every recognition decision. The recorded
positions imply playback around 94 BPM before the mistake and 128–129 BPM afterward;
these are inferred transport rates, not measurements of acoustic output. No tempo
command or capture interruption occurred at the mistaken measure-27 matches.
The underlying reason for the first differing pitch readings was not established.
The private rehearsal report and its audio remain on the owner's Mac.

## Implementation and verification

Accompanied reacquisition stays near the sounding accompaniment. Plausible
immediate-next-note evidence remains available outside that window so a slow or
fast long-note phrase can establish its tempo before playback has caught up.
Doubtful matches
may recover a nearby earlier position instead of locking the search ahead.
Skipped/backwards matches begin a new timing phrase; rejected pitches contribute
no timing evidence. Tempo and position correction require at least three ordered
attacks spanning 0.6 seconds, with both the phrase fit and individual intervals
consistent. Long notes can establish a phrase; normal onset jitter is allowed.
Free following keeps its existing recognition behavior.

Changes greater than 12% relative to the tracker's established pace now need at
least four coherent attacks. For sparse phrases, the short fitting window retains
only three attacks, so the next attack must produce a coherent estimate within 5%
of the pending estimate. Sustaining a pitch cannot supply this confirmation.
Inconsistent timing, rejected pitches, skipped/backwards matches, and recognition
resets discard the pending estimate. Smaller adjustments retain the three-attack
rule. This deliberately adds an attack of latency to large changes on long notes;
it does not disable following them or reduce the user's tempo tolerance.

Synthetic regressions cover the original forward-match acceleration through the
live playback controller, missed-note recovery, backwards recovery, short and
uneven recovery phrases, long notes, and genuine faster/slower playing. Legacy
diagnostic files still decode. The private rehearsal was also replayed using both
its recorded transport positions and a simulated transport driven by the updated
controller. Neither replay accelerated through the problem passage. This is
software replay evidence; a new horn rehearsal is still the musical check.

## Sustained-note slowdown verification (2026-11-18)

The owner's later diagnostic captured three half-note attacks establishing a
0.775 rate against the planned 108 BPM, followed by a solo rest. The notes were
already interpreted with their correct lengths. The short phrase was accepted
too readily as a new tempo, and playback carried that slowdown into the rest.
The report also contains capture interruptions; the focused continuous replay
uses the uninterrupted interval at quarters 211–218 and does not replay across
those interruptions. There is no opted-in audio in this report, so the reason for
the detected attack timing is not established.

The original replay failed at 0.745–0.961 times planned tempo. With additional
confirmation it holds 0.961 throughout the passage while recognizing the notes.
Synthetic live-controller tests cover three half notes followed by a solo rest,
both apparent slowdown and acceleration, and small genuine tempo changes.
Further tests check that a fourth consistent attack permits a large change,
contradictory timing does not, pending confirmation survives diagnostic encoding,
and extended long-note phrases still reach their performed tempo. The earlier
measure-27 observation and audio replays also pass. Private reports remain local.

The complete Swift suite passed: 162 tests passed and four opt-in hardware tests
were skipped. The warnings-as-errors build passed. The signed release was installed
in Applications; its bundled replay passed all three private cases, and the app
opened Ready with the owner's score, solo staff, following setting, and output
selection restored. The 36 checked local data/export files were unchanged and
preferences were semantically unchanged (the recent-rehearsal JSON was re-encoded).
A new microphone/headphone rehearsal has not been performed for this change.

## Frequent yellow holds in the first-page rehearsal (2026-11-18)

The 11:18 rehearsal reached measure 57 with ±30% tempo tolerance. In the saved
excerpts, the controller spent about 50 seconds holding tempo during accompanied
playing while a pitch match was less than 0.2 seconds old. Position recognition can continue while the controller
waits for enough consistent attacks to change the orchestra's pace.

The run also logged 49 recognition timing resets, 24 of them within 25 ms of
the preceding reset. The earlier implementation compared microphone sample count
with the time the UI polled for audio. Delaying one read of an intact synthetic
phrase by 60 ms reproduced two resets and left its last note in Holding tempo.
On the Scarlett 2i2 at 48 kHz, a check with occasional delayed reads delivered
112 batches with continuous capture timestamps. The previous calculation would
have reset ten times. The original reports lack individual tap timestamps, so
which rehearsal resets represented real input gaps remains unknown.

The live input now publishes complete blocks with their capture timestamps.
The regression checks recognition of all four synthetic attacks and recovery of
Following status. Separate checks cover gaps inside and between batches, stale
input at a wait, and queue overflow. The banner keeps a recent pitch match mint
while showing Holding tempo, and turns yellow as the app listens for a missing
match. A new horn rehearsal is still needed to measure the effect across the page.

## Picking up a quicker pulse after measure seven

Two afternoon rehearsals on November 18 captured the accompaniment holding a
slow pace after the horn's attacks had sped up. In measures 25–26, recognizing
the same written note twice discarded the earlier attacks used to estimate
tempo. In measure 29, an uneven earlier attack outweighed four more recent
attacks that established a quicker pace.

The accompanied follower now keeps a note's original onset when it recognizes
that same note again. If the full phrase gives an inconsistent tempo estimate,
the follower checks the four latest consecutive attacks with the same timing and
minimum-duration requirements. A written repeated note still supplies a new
attack. An isolated breath still leaves the established pulse in place.

At the end of the two affected excerpts, continuous replay at the saved ±30%
tolerance showed the following commanded rates, relative to the written tempo.

| Excerpt | Previous follower | Updated follower |
| --- | --- | --- |
| Measures 25–26 | 78–89% | 93–94% |
| Measure 29 into 30 | 75% | 91–93% |

Both opening-phrase replays and the earlier steady-horn and half-note regression
cases passed. These excerpts contain detected pitches and attack times. The
effect across a complete live performance still needs a rehearsal.

## Expressive grace notes

The follower reads the grace pitches attached to each principal note on the
selected MusicXML staff. In accompanied playing it listens for the ornament near
the written beat, carries its current pace while the ornament sounds, and starts
estimating the next phrase from the principal. This also disambiguates a
principal that repeats a half-beat later. At an explicit wait on that beat, the
principal releases the orchestra. Playing the principal directly also works.

The checked rehearsal excerpts did not contain the owner's grace-note passages.
Generated audio using the concerto's solo pitches and written timing exercised
40, 150, and 250 ms ornaments in measures 157, 158, 163, and 164. Each principal
and its next four notes matched in order. The same check at the measure 156,
beat 4 wait released on the principal for all three durations. These checks
exercise pitch detection and tracking in software. The musical feel with live
horn and headphones still needs a rehearsal.

## Following a pickup after a longer note (2026-11-28)

In measure 5, the microphone picked up the written triplets after a lengthened
note. The orchestra was already about a beat ahead. The tracker selected later
occurrences of two pitches and lost the timing evidence from the continuing
figure. It now prefers the next written note when the last two intervals
support that reading. A longer gap can still indicate a genuine skip.

In measure 25, the tracker recognized the quicker eighth notes while playback
was still easing toward their tempo. When the soloist is ahead and a confirmed
phrase calls for a faster rate, the orchestra now picks up that pace sooner.
The position correction and the performer's tempo tolerance still bound the
response.

| Continuous rehearsal replay | Previous | Updated |
| --- | --- | --- |
| Measure 5, attacks matched over nine triplets | 5 | 9, in score order |
| Measure 5, rate through the final two triplets | 77% of planned tempo | 93–94% |
| Measure 26, commanded tempo at the horn downbeat | 94 BPM | 98 BPM |

Both the saved pitch observations and fresh analysis of the microphone excerpts
reproduced the pickups. The measure 5 replay still puts the orchestra roughly
a beat ahead across the triplets. In the live measure 34 excerpt, the orchestra
started beat 3 half a beat ahead and the horn drew level by measure 35, beat 2.
The last recognized attack of the run was measure 41, beat 3. The private
comparison cases are in `.scratch/nov28-following/rehearsal.json`. A fresh
horn rehearsal is needed to judge the feel of the changes.

## Slowing down after the measure 35 pickup

In the next run, the horn's detected attacks from measure 36, beat 4 through
measure 37, beat 4 covered four beats in 2.42 seconds, about 99 BPM. Playback
held near 113 BPM for almost five seconds. A 40 ms pitch reading on the way
to the measure 37 downbeat resembled the following beat. The tracker jumped
there early, missed the downbeat and lost the evidence for the slower pulse.
This report contains pitch observations and playback commands only.

During accompanied playing, a pitch between the current and expected notes
gets a brief confirmation window if it would skip ahead of the soloist's
projected position. A sustained skip keeps its original onset. After a stretched
note, three coherent attacks behind the orchestra can establish a slower pace.
A large tempo change still needs another confirming attack.

In continuous replay seeded just before the measure 37 entrance, the updated
follower recognized the downbeat. From beat 4 into measure 38, commanded tempo
fell to 93–97 BPM, compared with 114 BPM in the previous replay. The median
position error at the same two attacks fell from 1.56 beats to 1.11 beats.
The orchestra was already ahead entering the excerpt. The private cases are
in `.scratch/nov28-slowdown/rehearsal.json`. Live playing feel remains to be
checked on the horn.

## Sixteenth-note figures and late long notes (2026-12-02)

In the Strauss rehearsal, a 30 ms pitch change just after the measure 163
downbeat advanced the tracker to the next sixteenth. In measure 164, a 40 ms
transition from the first sixteenth resembled the fourth. During accompanied
playing, the tracker now briefly confirms an implausibly early pitch change.
The confirmation is capped at 60 ms and half the candidate note's duration.
A confirmed note keeps its original onset. After a brief pitch dropout, the
tracker can continue the sounding note when the orchestra is still there and
reaching the same pitch later would require skipping intervening notes.

With the recorded accompaniment positions, both the saved observations and
fresh analysis of the microphone audio matched 12 of the 14 written attacks
in score order across measures 163–164. Two attacks remained unconfirmed.
The earlier tracker jumped forward and backward in both measures. Median
timing error in the continuous audio replay remained about 0.30 beats.

In measures 179–182 the orchestra got ahead of the horn on longer notes.
Two consecutive attacks more than 200 ms behind can now ease playback within
the existing four-percentage-point position correction. This requires at
least 600 ms between attacks and spacing within 12% of the established pulse.
A skipped note, a written rest between the attacks, or a single late entrance
cannot supply that evidence. A new phrase tempo still needs independent
confirmation.

Continuous replay recognized the same ten attacks and reduced median timing
error from 0.344 to 0.293 beats. The measure 78–81 audio replay matched all
18 attacks with a median error of 0.090 beats in both versions. These are
software measurements. Listening through the headphones in a fresh rehearsal
remains the check on musical feel.

## Returning from a held entrance and following a repeated pitch (December 2 evening)

In the 5:33 p.m. rehearsal, the orchestra was slowing to close a gap before
the wait at measure 156, beat 4. Its last command was about 71% of planned
tempo, although the horn had established a pulse near 82%. On recognizing
the cue, both were on the same beat. Continuing the old correction left the
orchestra behind through the next figure.

At a held wait approached with a recent, reliable horn pulse, the follower
now remembers that pulse. After the recognized entrance, at least two more
matched attacks spanning at least one beat can show which pace fits. The app
eases back toward the remembered pulse only when it better predicts the new
attacks. This comparison ends within four beats, or sooner if the tracker
establishes a new tempo. A pedal cue, free passage, or microphone interruption
discards the pending comparison.

A local replay fed the saved pitch observations through the live controller
and simulated accompaniment clock. Across the same six pitch observations in
measure 157, median absolute timing error fell from 0.59 to 0.32 beats in the
5:33 p.m. rehearsal. The morning excerpt measured 0.12 beats in both builds.
The evening cue released on the same observation in both replays.

In the 5:05 p.m. run the horn entered measure 163 about 0.63 beats ahead.
After two distinct notes, the tracker mistook the third sixteenth for a
backward jump to the downbeat. Two successive intervals that fit the played
figure now distinguish that repeated pitch from its earlier occurrence.
Continuous replay followed the four opening sixteenths in order. The orchestra
was still 0.42 beats behind at the last matched attack of measure 164,
compared with 0.54 beats before the change.

Both shorter evening runs reported stale or backlogged microphone input
during the written rest in measure 169. The saved data ends at those incidents
and contains no audio or batch timing to identify their cause. Future notices
include the buffered duration and age of the newest sample when the batch was
rejected. The replay measurements exclude physical input and output latency.

## A single stretched beat in measure 33 (December 3)

In the rehearsal capture, three successive quarter-note intervals lasted about
590, 810 and 630 ms. Two overlapping three-attack estimates both included the
810 ms beat. Each interpreted it as evidence for a slower pulse even though
the neighboring beats were close to the established pace.

When estimating a slowdown from just two intervals, the follower now holds its
pace if one interval exceeds 125% of its expected duration and the other is
under 105%. Each comparison uses the interval's written duration at the
established pulse. A continuing slowdown can still establish a new tempo.

In the measure 33 replay, from the next downbeat through the following dotted
quarter, commanded tempo was 94–98 BPM, previously 83–86 BPM. Both microphone
audio and saved pitch observations reproduced the change. On the audio replay
the two checked attacks had a median position error of 0.17 beats, previously
0.07. Across the longer measures 25–36 observation replay, both builds made
56 matches and median error went from 0.16 to 0.17 beats.

Another December 3 excerpt still reached 80 BPM on long notes around measure
38. A change that released the position correction earlier worsened alignment
in an earlier late-entry rehearsal and was set aside. An older measure 37–38
replay also dips to 85.2% of planned tempo against its 86% lower bound on both
builds. A fresh horn rehearsal remains the check on playing feel.
