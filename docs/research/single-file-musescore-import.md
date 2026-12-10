# Single-file MuseScore import

## Agreed first release

**Add piece… → choose a saved MuseScore file → choose “I play this part” → prepare the rehearsal.** Clicking **Add piece…** on the Score library screen opens the file picker immediately. The only file the performer supplies is one saved MuseScore score (`.mscz`). After the performer selects their part, Virtual Conductor generates the WAV, MIDI and MusicXML internally. Selecting **Solo Horn** tells Virtual Conductor which part to silence in the performance WAV and which music to retain as the solo reference. The musician can complete the import inside Virtual Conductor using the installed MuseScore renderer. When preparation succeeds, save the piece in the library and open the conductor with the chosen solo staff selected. Playback stays stopped until the performer presses **Start**.

- The performer chooses one solo part written entirely on one dedicated staff. A solo part spanning multiple staves, such as a piano grand staff, is outside the first release. Accompaniment parts may span multiple staves. Trust that selection and mute every note on the staff in the performance WAV. Separating two players who share a staff is outside the scope of this import. Simultaneous notes are valid solo writing and must never trigger a shared-staff check, warning or rejection.
- Render the accompaniment from a working copy with the selected part muted. Preserve the saved mix of the remaining parts, including other horns.
- Keep the selected part’s notes and timing in the MIDI and MusicXML used for following and entrance cues. The source score stays available for normal playback and editing.
- When the solo-muted accompaniment and its timing are ready for playback, save the revision even if live following or entrance cues are unavailable. Before playback, tell the performer which features are unavailable for that revision. They can still play along at the prepared tempo.
- If the selected part cannot be identified for muting or the accompaniment render fails, explain the problem and keep the import out of the library until preparation succeeds.

Use **Add revision…** as the single action for creating another named rehearsal setup under a piece. Remove the separate **Add version…** choice. A performer can use the same score to prepare a revision for Horn 2 and later reopen Horn 1 with its own accompaniment and cues ready to play. When the selected solo part changes, the new revision starts with empty wait points and pedal passages. When the solo part stays the same, carry those settings forward at the corresponding musical locations. A revision for a different solo part starts at the playback tempos saved in MuseScore. Practice tempo edits stay with the revision where the performer made them.

After saving edits in MuseScore, choose **Add revision…** and select the updated `.mscz`. Preselect the previous solo part when it can be identified reliably and allow the performer to change it. Otherwise, ask the performer to select it again before rendering. Prepare the new revision with its own accompaniment and keep the previous revision playable. Saving the score in MuseScore alone does not update the rehearsal.

**Acceptance check.** Start on the Score library screen and click **Add piece…**. Verify the first prompt asks for one MuseScore file and the entire flow requires just that file. Import a score with an audible solo horn and a separate orchestral horn part. Confirm the conductor opens with Solo Horn selected and playback stopped. Press **Start**. At an exposed solo entrance, listen for the absence of the recorded solo attack and check that the conductor still expects the live entrance at the written beat. At the orchestral horn’s entrance, confirm that it is audible at its saved level. Reopen the piece from the library and check the same passage.

Also import a solo violin staff containing double stops. Verify import succeeds without a warning about multiple players, both pitches are absent from the WAV, and both are retained in the score reference.

## Library verification, December 10, 2026

The packaged app was exercised through **Score library → Add piece… → I play this part → Prepare rehearsal → Start** on macOS 27.2.1 with MuseScore Studio 4.7.8. The synthetic score has two exposed horn parts, a violin double stop and a two-staff piano. The conductor opened stopped with Solo Horn selected, played, and reopened from its shelf cover. **Add revision…** preselected Solo Horn. Choosing Orchestral Horn reversed the mute, and switching back restored the first setup.

The following measurements are stereo RMS over quarter-second windows from the rendered WAVs. The orchestral horn fader was saved at −9 dB.

| WAV | Solo Horn attack, 0 s | Orchestral Horn, 4.5 s |
| --- | ---: | ---: |
| Full saved mix | 0.0248881 | 0.0109277 |
| Solo Horn muted | 0.0000000 | 0.0108303 |
| Orchestral Horn muted | 0.0248881 | 0.0000032 |

Run the fixture test with `VC_MUSESCORE_IMPORT_CHECK=1 swift test --filter MuseScoreImportTests`. It checks the written solo entrance and MIDI attack, both violin pitches, the source bytes, opposite mutes, and the restored settings. A separate revision test within this workflow lowers the orchestral horn by 12 dB and compares its new level to the original. Canceled preparation, a missing mute source and a silent render leave the previously playable revision available.

A repeat fixture opened at 120 BPM with the selected horn muted and a pre-Start notice explaining that live following and long-rest cues were unavailable. Start reached Performing. After quitting and reopening, the app displayed the same notice and selected part. With the double-stop fixture, long-rest cues remained available while following was unavailable.

These tests measured digital audio and exercised transport. Listening on the owner's concert score, with its installed sounds, headphones and live instrument, remains an owner trial.

## Companion and command-line workflows before library import

Virtual Conductor already prepares a rehearsal from one local `.mscz`. From **Score library**, choose **Open conductor** (or **Return to conductor**) → **MuseScore rehearsal…**. On first use, choose **Install / update MuseScore companion**, then reload and enable the Virtual Conductor plugin in MuseScore. Open and save the score in MuseScore with the desired accompaniment mix. Run **Plugins → Virtual Conductor** and leave its connection window open. Back in Virtual Conductor, choose **Choose saved score…**, select the same file, then **Prepare rehearsal**. To keep the prepared files in the library, return to **Score library → Save current rehearsal…**. [Rehearsal guide](../musescore-rehearsal.md) · [Conductor controls](../../Sources/VirtualConductor/MainView.swift) · [Library controls](../../Sources/VirtualConductor/ScoreLibraryView.swift)

The app checks that the saved score matches the open score, copies the saved file, and uses the installed MuseScore to export from the copy. The WAV supplies the accompaniment sound, MIDI provides performance timing and notes, and MusicXML supplies written parts, measures and rests for score-aware features. The companion also lets **Keep it** apply an interpretation to the open score as an undoable edit. [Preparation and export](../../Sources/VirtualConductor/MuseScoreLink.swift) · [Score preparation](../../Sources/VirtualConductor/ScorePreparation.swift) · [Rehearsal guide](../musescore-rehearsal.md)

For a saved file without the live companion, the repository already has a command-line fallback. From the checkout, run the following with the path to the score and a new output directory. Then import the generated files together through the existing export importer. This automates the three exports but still leaves a manual import. The helper runs a separate MuseScore process for each format. This is the path that worked in earlier testing when a multi-output job crashed. [Render helper](../../tools/musescore/render.py) · [Earlier export measurements](musescore-integration.md) · [MuseScore converter documentation](https://handbook.musescore.org/appendix/command-line-usage)

```sh
python3 tools/musescore/render.py '/path/to/Piece.mscz' '/path/to/new-export-folder' mid wav musicxml
```

On December 10, 2026, a synthetic export check on the installed MuseScore Studio 4.7.8 produced all three formats at both 120 and 60 BPM. The exported files passed content checks, the WAVs contained frames, and the source score hashes stayed unchanged. The check exercised the renderer. The companion window, the solo mute and the sound of the owner's orchestra still need a rehearsal trial. [Synthetic export check](../../Scripts/check-musescore-musicxml-export.py)

## Further options

| Option | What the musician gains | Work and tradeoffs |
| --- | --- | --- |
| Use a bundled score reader and synthesizer | A machine could import a score without a separate MuseScore installation. | Largest change. Community WebAssembly ports can generate MusicXML, MIDI and WAV, with SF2/SF3 SoundFonts for audio. A compatible MuseScore 4 fork and a bundled sound library would need validation. Playback would have a different sound path from the user's local MuseSounds and VSTs. |

The agreed import workflow can build on [the existing exporter](../../Sources/VirtualConductor/MuseScoreLink.swift), [the library workflow](../../Sources/VirtualConductor/ScoreLibraryView.swift) and [the tempo-transfer tool](../../Scripts/transfer-performance-tempo.py). For the alternative renderer, see the [webmscore project](https://github.com/LibreScore/webmscore) and [MuseScore 4 port](https://github.com/crespinl/webmscore). MuseScore documents how sounds and effects depend on the installed instruments and plugins. [MuseSounds](https://handbook.musescore.org/sound-and-playback/musesounds) · [VST instruments and mixer settings](https://handbook.musescore.org/sound-and-playback/working-with-vst-and-vsti)

Direct import inherits the conductor’s current 4/4 requirement. Cues also depend on matching written and played positions, with limits for pickups, repeats and jumps. [MIDI reader](../../Sources/ConductorCore/MIDI.swift) · [Rehearsal guide](../musescore-rehearsal.md)
