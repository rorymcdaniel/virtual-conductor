# Conducting the brass quintet scores

The December 2026 inventory covers 20 MuseScore archives in the Brass Quintet Scores folder. I read the time signatures on every staff of the main score inside each archive. All staves agreed on the changes. I counted each written measure once, carrying its meter forward until the next signature. The 1,218 measures include both pickups and exclude extra passes through repeats. Nine scores change meter, so a file can appear on several rows. The identifiers below are the prefixes of the original filenames.

| Meter | Files | Written bars | Score identifiers | Usual conducting pulse |
| --- | ---: | ---: | --- | --- |
| 2/2 | 2 | 83 | 01, 04 | Two half notes |
| 2/4 | 2 | 73 | 14, 18 | Two quarter notes |
| 3/4 | 7 | 284 | 01, 03, 05, 06, 09, 14, 17 | Three quarters, or one dotted half at speed |
| 4/4 | 12 | 416 | 02, 03, 04, 05, 05b, 06, 07, 12, 13, 14, 15, 16 | Four quarters |
| 5/4 | 1 | 5 | 06 | Five quarters grouped 3+2 or 2+3 |
| 6/4 | 1 | 8 | 05b | Two dotted halves in compound duple, with a different reading for 05b below |
| 3/8 | 2 | 157 | 08, 19 | One dotted quarter at speed, three eighths when slow |
| 6/8 | 4 | 187 | 01, 10, 11, 13 | Two dotted quarters, or six eighths when slow |
| 9/8 | 1 | 5 | 11 | Three dotted quarters, or nine eighths when very slow |

## Reading the gesture

From the conductor's perspective, two goes down and up, three goes down, out and up, and four goes down, in, out and up. The same shape can represent different note values. For example, changing from 2/2 to 4/4 preserves bar length in quarters but doubles the number of strokes. [Open Music Theory, simple meter and conducting patterns](https://rwu.pressbooks.pub/musictheory/chapter/simple-meter-and-time-signatures/)

Fast triple time can use a single downbeat and rebound. In compound time, give three subdivisions to each main beat and preserve the main accents when showing subdivisions. A five-beat bar combines the two- and three-beat gestures in the order suggested by the phrase. The choice depends on tempo and phrasing, with no universal speed threshold. [Karl Gehrkens, *Essentials in Conducting*, chapter III](https://en.wikisource.org/wiki/Essentials_in_Conducting/Chapter_3) · [*Music in Motion*, compound meter patterns](https://pressbooks.pub/musicinmotion/chapter/chapter-7-compound-meter-beat-patterns/)

## Decisions suggested by the scores

The examples below use one-based bar order in the main score. They are musical interpretations of the source files.

- **01 English Carol Medley** moves from half note = 120 in 2/2 to dotted half = 120 in 3/4 at bar 24. One beat per 3/4 bar preserves that pulse. Bars 40–50 are in 6/8. Cut time returns at bar 51. The first ending at bar 63 uses 6/8 again before the repeat to bar 44. The second ending at bar 64 is in 2/2.
- **05b Lo! How a Rose E’er Blooming** marks half note = 56. Three half-note strokes on quarters 1, 3 and 5 make that marking visible through the 6/4 bars. This is a score-specific reading. The conventional 6/4 grouping places two dotted halves on 1 and 4. [LilyPond Music Glossary, hemiola](https://lilypond.org/doc/v2.24/Documentation/music-glossary.pdf#page=40) · [Ohio State conducting analysis with an example of 6/4 in three](https://etd.ohiolink.edu/acprod/odb_etd/ws/send_file/send?accession=osu1588781838113734&disposition=inline#page=117)
- **06 Huron Carol** uses 5/4 at bars 10, 21, 32, 43 and 50. The upper line at bar 10 gives six eighths followed by a half note. Similar divisions recur across the parts, suggesting 3+2 with a secondary emphasis on quarter 4. The bass at bar 10 outlines 2+3, so five clear quarters help both groups.
- **08 Bring a Torch, Jeannette, Isabella** explicitly requests one beat per bar at dotted quarter = 60. **19 We Wish You a Merry Christmas** marks dotted quarter = 80, also suggesting one in 3/8.
- **11 Sussex Carol** inserts 9/8 at bars 20, 35, 57, 59 and 61. Add a third dotted-quarter stroke on eighth 7 and return to two next bar.
- **10 I Saw Three Ships** opens with one eighth in 6/8. **15 Have Yourself a Merry Little Christmas** opens with one quarter in 4/4. These pickups occupy the last written subdivision of their nominal bars, with the first full downbeat immediately after.

## Checking saved rehearsals

The early quintet imports used uniform 4/4 or 6/8 to work around the meters available then. Some paired two written bars into one playback bar. Changing the gesture alone cannot restore those barlines. Use the original MIDI timing and matching MusicXML with one measure per performed bar. Keep the original horn-free audio aligned with the pickup. For *Have Yourself a Merry Little Christmas*, use the unpadded recording so that the opening quarter falls on beat four of measure 0.

For *English Carol Medley*, the recording plays written bars 1–39, 24–63, 44–62, 64–68, 1–21 and 69–75. The conductor counts 131 measures and changes meter at these playback numbers.

| Playback measures | Written meter | Gesture |
| --- | --- | --- |
| 1–23 | 2/2 | Two halves |
| 24–55 | 3/4 | One dotted half |
| 56–66 | 6/8 | Two dotted quarters |
| 67–78 | 2/2 | Two halves |
| 79–86 | 6/8 | Two dotted quarters |
| 87–131 | 2/2 | Two halves |

*O Come, O Come, Emmanuel* repeats measures 33–39 after the first 39. With these repeats, the 20 rehearsals contain 1,281 playback measures. Compare every staff against that order, including the two pickups, and check that each full measure starts on a conducted downbeat.
