# Working on Passage

## Git workflow

Work on `main`. Sync with `origin/main` before editing, preserve unrelated local work, and run the checks relevant to the change. Create signed commits (`git commit -S`) and push directly with `git push origin main`. Open a pull request only if the owner explicitly requests one for that change.

Changes to repository documentation or licensing can be delivered directly to GitHub. Use the device and TestFlight workflow below when shipping an app build.

## App architecture

- `StudioView` connects the SwiftUI workspace to `PracticeSession`, `PianoInput`, and `SongLibrary`. Route physical and on-screen key events through the same session. Preserve the input timestamp on each attack, including MIDI packets delivered together.
- `MIDIFile` builds a `PracticeScore` in quarter-note beats. Use its tempo and meter maps for timing and bar labels. Follow the engraved hand parts when verifying repertoire, especially where a voice crosses staves.
- `PracticeSession` owns transport, hand selection, scoring, and accompaniment. Wait for Notes starts ready to play and follows the learner’s recent pace. Strict Wait holds on a stray key and can recover when subsequent notes establish a new position. Allow Incorrect Notes advances with each attempted attack. Keep Tempo advances on the score clock. Listen plays the passage. `ScoreFollower` handles alignment and `PlayerPace` measures performed tempo. Accompaniment must never earn learner credit.
- `SongLibrary` stores the selected song, per-song practice settings and progress, and named sections. `MIDIFolder` and `FolderCache` handle Files and iCloud Drive imports. Preserve song IDs and older bookmarks when changing repertoire or persistence.

## Interface and testing

Keep the piano roll and range timeline full screen. Use native toolbars, SF Symbols, and Liquid Glass controls where available, with fallbacks for iOS 17. Keep song and bar information compact, controls reachable in both orientations on iPhone Duo, and text legible in light and dark mode. Support Dynamic Type and VoiceOver.

The range timeline supports pinch to zoom, bar snapping, and holding an edge for individual notes. Preview changes as the player adjusts the range, save selections immediately, and keep named sections available across sessions. Other-hand sound and visibility are independent controls.

Use Xcode 27.1 or later. List destinations, then substitute an available simulator ID in the test command. Add `-only-testing:PassageTests` or `-only-testing:PassageUITests` for a focused run.

```sh
xcodebuild -project Passage.xcodeproj -scheme Passage -showdestinations
xcodebuild test -project Passage.xcodeproj -scheme Passage \
  -destination 'platform=iOS Simulator,id=<simulator-id>' -parallel-testing-enabled NO
```

## Repertoire and delivery

The public app (`gp.pranay.passage.piano`) includes the Mutopia edition of Chopin’s *Minute Waltz* and the original study *Harbor Lights*. Verify redistribution rights before adding repertoire and record the edition, source, and edits in [MUSIC.md](MUSIC.md). Keep purchased scores, transcriptions, personal imports, and screenshots or fixtures containing them out of Git and public builds. The separate personal edition (`gp.pranay.passage`) holds the owner’s purchased arrangement.

The [Passage Noncommercial License](LICENSE) covers the original code and assets. Before incorporating someone else’s code, music, or artwork, verify that its terms also allow the owner’s planned commercial App Store distribution. Record any attribution or separate permission that the release relies on.

### Shipping an app build

1. Update the shared changes in the personal checkout, preserving its bundle ID, repertoire, and saved data. Install the signed personal build over paired Wi-Fi first. Verify the bundle ID and installed build number on the phone.
2. Archive the public project with a new build number. Inspect the exported app’s bundle ID, signature, and bundled music before uploading to App Store Connect. Keep signing material outside the repository.
3. Add the build to the existing Friends TestFlight group and submit for external beta review when required. For a sharing or availability request, verify the specific build’s external status and open the existing public invitation. Report what the friend can install.
