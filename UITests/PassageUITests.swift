import XCTest

@MainActor
final class PassageUITests: XCTestCase {
    func launch(demo: Bool = false, arguments: [String] = []) -> XCUIApplication {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launchEnvironment["PASSAGE_UI_TEST_LIBRARY"] = UUID().uuidString
        if demo { app.launchEnvironment["PASSAGE_UI_TEST_DEMO"] = "1" }
        app.launch()
        XCTAssertTrue(songTitle(demo ? "Harbor Lights" : "Valse du petit chien (Minute Waltz)", in: app).waitForExistence(timeout: 10))
        return app
    }

    private func element(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func songTitle(_ title: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@ AND label == %@", "songTitle", title)).firstMatch
    }

    func rangeButton(_ app: XCUIApplication) -> XCUIElement {
        element("bars", in: app)
    }

    private func closeSettings(_ app: XCUIApplication) {
        let done = app.buttons["doneSettings"]
        if !done.isHittable { app.swipeDown() }
        if done.isHittable { done.tap() }
        else { app.buttons["Sheet Grabber"].swipeDown() }
    }

    private func showSettings(_ app: XCUIApplication) {
        let settings = app.buttons["settings"]
        if !settings.isHittable { app.buttons["More"].tap() }
        settings.tap()
        XCTAssertTrue(app.buttons["doneSettings"].waitForExistence(timeout: 4))
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<5 where !element.isHittable { app.swipeUp() }
        XCTAssertTrue(element.isHittable)
    }

    func tapRangeControl(_ id: String, in app: XCUIApplication) {
        let button = app.buttons[id]
        XCTAssertTrue(button.waitForExistence(timeout: 3), id)
        XCTAssertTrue(button.isHittable, id)
        button.tap()
    }

    private func backFromRange(_ app: XCUIApplication) {
        let back = element("BackButton", in: app)
        XCTAssertTrue(back.isHittable)
        back.tap()
    }

    func testCompactPianoHeaderKeepsSongBarInputAndRangeOnOneLine() {
        let app = launch()
        let device = XCUIDevice.shared
        let reportedOrientation = device.orientation
        let startingOrientation = reportedOrientation.isValidInterfaceOrientation ? reportedOrientation
            : (app.frame.height >= app.frame.width ? UIDeviceOrientation.portrait : .landscapeLeft)
        defer { device.orientation = startingOrientation }

        // The Duo cover display may keep its interface portrait while the device rotates.
        let isDuo = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] == "iPhone19,4"
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            device.orientation = orientation
            let isPortrait = orientation == .portrait
            let rotated = NSPredicate { _, _ in
                let frame = app.frame
                return isPortrait ? frame.height > frame.width : frame.width > frame.height
            }
            let layout = XCTNSPredicateExpectation(predicate: rotated, object: app)
            if !isDuo { XCTAssertEqual(XCTWaiter.wait(for: [layout], timeout: 5), .completed) }
            assertCompactHeader(in: app)
        }
    }

    private func assertCompactHeader(in app: XCUIApplication) {
        let title = element("songTitle", in: app), bar = element("currentBar", in: app)
        let input = element("currentInput", in: app), range = rangeButton(app)
        let header = [title, bar, input, range]
        for item in header {
            XCTAssertTrue(item.exists)
            XCTAssertFalse(item.frame.isEmpty, item.identifier)
            XCTAssertTrue(app.frame.contains(item.frame), item.identifier)
        }
        let frames = header.map(\.frame)
        let overlap = frames.map(\.maxY).min()! - frames.map(\.minY).max()!
        XCTAssertGreaterThanOrEqual(overlap, frames.map(\.height).min()! / 2, "Header items must share a row: \(frames)")
        XCTAssertTrue(input.isHittable)
        XCTAssertTrue(range.isHittable)
        XCTAssertFalse(input.frame.intersects(range.frame))
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", "Practice range")).firstMatch.exists)
    }

    func testPianoOpensArmedAndRestartsFromTheSidebar() {
        let app = launch()
        let feedback = element("feedback", in: app)
        XCTAssertFalse(app.buttons["transport"].exists)
        XCTAssertTrue(feedback.label.hasSuffix("A♭4"))
        app.buttons["key-68"].tap()
        XCTAssertTrue(feedback.label.hasSuffix("G4"))

        let restart = app.buttons["fullscreenRestart"]
        let settings = app.buttons["settings"]
        XCTAssertTrue(restart.isHittable)
        XCTAssertTrue(settings.isHittable)
        XCTAssertFalse(restart.frame.intersects(app.buttons["key-67"].frame))
        restart.tap()
        XCTAssertTrue(feedback.label.hasSuffix("A♭4"))
        app.buttons["key-68"].tap()
        XCTAssertTrue(feedback.label.hasSuffix("G4"))
        showSettings(app)
        app.buttons["doneSettings"].tap()
        app.buttons["key-67"].tap()
        XCTAssertTrue(feedback.label.hasSuffix("A♭4"))
    }

    func testAllowIncorrectNotesAdvancesOnAWrongKeyAtMyOwnPace() {
        let app = launch()
        let score = element("learnScore", in: app)
        let feedback = element("feedback", in: app)
        let wrongKey = app.buttons["key-69"]
        let toggle = app.switches["allowIncorrectNotes"]
        func tapSwitch() {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
                .withOffset(CGVector(dx: -20, dy: 0)).tap()
        }

        wrongKey.tap()
        XCTAssertTrue(feedback.label.hasSuffix("A♭4"))
        showSettings(app)
        XCTAssertEqual(toggle.value as? String, "0")
        tapSwitch()
        XCTAssertEqual(toggle.value as? String, "1")
        app.buttons["doneSettings"].tap()
        XCTAssertFalse(app.buttons["transport"].exists)
        wrongKey.tap()
        XCTAssertTrue(feedback.label.hasSuffix("G4"))
        XCTAssertEqual(score.value as? String, "0 out of 1 correct, 0 percent")
        app.buttons["key-67"].tap()
        XCTAssertTrue(feedback.label.hasSuffix("A♭4"))
        XCTAssertEqual(score.value as? String, "1 out of 2 correct, 50 percent")
        showSettings(app)
        app.terminate()
        app.launch()
        XCTAssertTrue(feedback.waitForExistence(timeout: 8))
        XCTAssertTrue(feedback.label.hasSuffix("A♭4"))
        app.buttons["fullscreenRestart"].tap()
        wrongKey.tap()
        XCTAssertTrue(feedback.label.hasSuffix("G4"))
        showSettings(app)
        XCTAssertEqual(toggle.value as? String, "1")
        tapSwitch()
        app.buttons["doneSettings"].tap()
        wrongKey.tap()
        XCTAssertTrue(feedback.label.hasSuffix("A♭4"))
    }

    func testLearnScoreIncludesWrongKeysAndPersistsAcrossLaunch() {
        let app = launch()
        let score = element("learnScore", in: app)
        app.buttons["key-69"].tap()
        XCTAssertEqual(score.value as? String, "0 out of 1 correct, 0 percent")
        app.buttons["key-68"].tap()
        app.buttons["key-67"].tap()
        XCTAssertEqual(score.value as? String, "2 out of 3 correct, 67 percent")
        showSettings(app)
        app.terminate()
        app.launch()
        XCTAssertTrue(score.waitForExistence(timeout: 8))
        XCTAssertEqual(score.value as? String, "2 out of 3 correct, 67 percent")
        app.buttons["fullscreenRestart"].tap()
        XCTAssertTrue(score.waitForNonExistence(timeout: 4))
    }

    func testTwoHandTogglesAndWholeSongOverview() {
        let app = launch(demo: true)
        let feedback = element("feedback", in: app)
        XCTAssertTrue(feedback.label.hasSuffix("D3 + D4"))
        app.buttons["key-50"].tap()
        XCTAssertTrue(feedback.label.hasSuffix("D4"))
        app.buttons["key-62"].tap()
        XCTAssertTrue(feedback.label.hasSuffix("F4"))
        showSettings(app)
        let left = app.buttons["handLeft"], right = app.buttons["handRight"]
        reveal(left, in: app)
        XCTAssertTrue(left.isSelected && right.isSelected)
        left.tap()
        XCTAssertFalse(left.isSelected)
        XCTAssertTrue(right.isSelected)
        app.buttons["doneSettings"].tap()
        XCTAssertTrue(feedback.label.hasSuffix("D4"))

        rangeButton(app).tap()
        tapRangeControl("wholeSongRange", in: app)
        backFromRange(app)
        XCTAssertTrue(rangeButton(app).label.contains("1–8"))
        app.buttons["key-62"].tap()
        XCTAssertTrue(feedback.label.hasSuffix("F4"))
        showSettings(app)
        reveal(left, in: app)
        left.tap()
        XCTAssertTrue(left.isSelected && right.isSelected)
    }

    func testSingleHandGuidesCanBeHeardOrShownIndependently() {
        let app = launch(demo: true)
        let left = app.buttons["handLeft"]
        let sound = app.switches["playOtherHand"]
        let visual = app.switches["showOtherHand"]
        let roll = element("feedback", in: app)
        func toggle(_ control: XCUIElement) {
            reveal(control, in: app)
            control.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
                .withOffset(CGVector(dx: -20, dy: 0)).tap()
        }

        showSettings(app)
        reveal(left, in: app)
        XCTAssertFalse(sound.exists)
        left.tap()
        XCTAssertEqual(sound.label, "Auto-play left hand")
        XCTAssertEqual(visual.label, "Show left hand")
        XCTAssertEqual(sound.value as? String, "0")
        XCTAssertEqual(visual.value as? String, "0")
        closeSettings(app)
        let solo = roll.screenshot().pngRepresentation

        showSettings(app)
        toggle(sound)
        XCTAssertEqual(visual.value as? String, "0")
        XCTAssertFalse(app.sliders["Playback speed"].exists)
        closeSettings(app)
        XCTAssertEqual(roll.screenshot().pngRepresentation, solo, "Hearing the guide should keep it hidden.")

        showSettings(app)
        toggle(visual)
        toggle(sound)
        closeSettings(app)
        XCTAssertNotEqual(roll.screenshot().pngRepresentation, solo)
        XCTAssertTrue(roll.label.hasSuffix("D4"))
        XCTAssertEqual(app.buttons["key-62"].value as? String, "Right hand")
        XCTAssertFalse((app.buttons["key-50"].value as? String ?? "").contains("Left hand"))
        let guideScreenshot = XCTAttachment(screenshot: app.screenshot())
        guideScreenshot.name = "Right-hand practice with left-hand guide"
        guideScreenshot.lifetime = .keepAlways
        add(guideScreenshot)

        app.terminate()
        app.launch()
        showSettings(app)
        reveal(visual, in: app)
        XCTAssertEqual(sound.value as? String, "0")
        XCTAssertEqual(visual.value as? String, "1")
        if !left.isHittable { app.swipeDown() }
        left.tap()
        XCTAssertFalse(visual.exists)
        app.buttons["handRight"].tap()
        XCTAssertEqual(sound.label, "Auto-play right hand")
        XCTAssertEqual(visual.label, "Show right hand")
    }

    func testDraggingTheFullscreenTimelineSavesThePhraseOnBack() {
        let app = launch()
        let overview = rangeButton(app)
        let initial = overview.label
        overview.tap()
        let chart = element("practiceRangeOverview", in: app)
        XCTAssertTrue(chart.waitForExistence(timeout: 5))
        let workspace = element("rangeWorkspace", in: app)
        XCTAssertTrue(workspace.exists)
        let frame = chart.frame.intersection(workspace.frame)
        let preview = element("rangePreviewToggle", in: app)
        let transportIsBesideCanvas = preview.frame.midX < frame.minX || preview.frame.midX > frame.maxX
        let transportIsAboveOrBelowCanvas = preview.frame.midY < frame.minY || preview.frame.midY > frame.maxY
        // A native sidebar or bottom toolbar may be included in the workspace accessibility frame.
        XCTAssertGreaterThanOrEqual(frame.width, workspace.frame.width * (transportIsBesideCanvas ? 0.70 : 0.94))
        // The closed Duo also reports both reserved top/bottom safe areas in this frame.
        let minimumHeight = transportIsAboveOrBelowCanvas ? workspace.frame.height * 0.70
            : workspace.frame.height - max(64, workspace.frame.height * 0.06)
        XCTAssertGreaterThanOrEqual(frame.height, minimumHeight)
        XCTAssertGreaterThan(frame.width, app.frame.width * 0.70)
        XCTAssertGreaterThan(frame.height, app.frame.height * 0.70)
        XCTAssertFalse(app.scrollViews.containing(.any, identifier: "practiceRangeOverview").firstMatch.exists)
        for id in ["rangeStartNotes", "rangeEndNotes"] {
            let control = element(id, in: app)
            XCTAssertTrue(control.isHittable, id)
            XCTAssertTrue(frame.contains(CGPoint(x: control.frame.midX, y: control.frame.midY)), id)
        }
        XCTAssertTrue(preview.isHittable)
        XCTAssertTrue(app.frame.contains(preview.frame))
        XCTAssertTrue(element("BackButton", in: app).exists)
        XCTAssertFalse(app.buttons["Sheet Grabber"].exists)
        let start = chart.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.5))
        let end = chart.coordinate(withNormalizedOffset: CGVector(dx: 0.62, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: end)
        backFromRange(app)
        XCTAssertTrue(overview.waitForExistence(timeout: 4))
        XCTAssertNotEqual(overview.label, initial)

        let edited = overview.label
        app.terminate()
        app.launch()
        XCTAssertTrue(overview.waitForExistence(timeout: 8))
        XCTAssertEqual(overview.label, edited)
    }

    func testZoomAndPreciseNoteCutPersistWhenTerminatedInsideTimeline() {
        let app = launch()
        app.buttons["key-68"].tap()
        let feedback = element("feedback", in: app)
        let score = element("learnScore", in: app)
        let feedbackBeforeZoom = feedback.label
        let scoreBeforeZoom = score.value as? String
        XCTAssertTrue(feedbackBeforeZoom.hasSuffix("G4"))
        XCTAssertEqual(scoreBeforeZoom, "1 out of 1 correct, 100 percent")
        let overview = rangeButton(app)
        overview.tap()
        let chart = element("practiceRangeOverview", in: app)
        let window = element("rangeViewport", in: app)
        XCTAssertTrue(window.waitForExistence(timeout: 4))
        let wholeWindow = window.label
        let selection = element("selectedBarRange", in: app)
        let originalRange = selection.label
        for id in ["rangeZoomIn", "rangeZoomOut", "rangeZoomReset"] {
            XCTAssertFalse(app.buttons[id].exists)
        }
        chart.pinch(withScale: 2.5, velocity: 2)
        let zoomedWindow = window.label
        XCTAssertNotEqual(zoomedWindow, wholeWindow)
        XCTAssertTrue(element("rangePanOverview", in: app).exists)
        XCTAssertEqual(selection.label, originalRange)
        chart.pinch(withScale: 0.5, velocity: -0.5)
        XCTAssertNotEqual(window.label, zoomedWindow)
        chart.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleTap()
        XCTAssertEqual(window.label, wholeWindow)
        XCTAssertEqual(selection.label, originalRange)
        backFromRange(app)
        XCTAssertTrue(feedback.waitForExistence(timeout: 4))
        XCTAssertEqual(feedback.label, feedbackBeforeZoom)
        XCTAssertEqual(score.value as? String, scoreBeforeZoom)
        overview.tap()

        // Cut the opening bar just before its second note.
        tapRangeControl("rangeStartNotes", in: app)
        tapRangeControl("rangeStartNextNote", in: app)
        let start = app.staticTexts["rangeStartNoteValue"]
        XCTAssertTrue(start.label.contains("G4"), start.label)
        XCTAssertTrue(start.label.contains("bar 1"), start.label)
        let exactStart = start.label

        tapRangeControl("rangeEndNotes", in: app)
        tapRangeControl("rangeEndPreviousNote", in: app)
        let end = app.staticTexts["rangeEndNoteValue"]
        let exactEnd = end.label
        XCTAssertTrue(exactEnd.hasPrefix("End before "), exactEnd)

        // A note-level edit is saved as soon as it is made, without navigating Back.
        app.terminate()
        app.launch()
        XCTAssertTrue(overview.waitForExistence(timeout: 8))
        XCTAssertTrue(overview.label.contains("From G4"), overview.label)
        XCTAssertTrue(overview.label.contains("Before "), overview.label)
        XCTAssertTrue(element("feedback", in: app).label.hasSuffix("G4"))
        overview.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 4))
        XCTAssertEqual(start.label, exactStart)
        XCTAssertEqual(end.label, exactEnd)
    }

    func testRangeAudioUpdatesAndReplaysIndependentlyOfPractice() {
        let app = launch()
        let feedback = element("feedback", in: app)
        app.buttons["key-68"].tap()
        XCTAssertTrue(feedback.label.hasSuffix("G4"))
        let overview = rangeButton(app)
        let original = overview.label
        overview.tap()

        let toggle = app.buttons["rangePreviewToggle"], replay = app.buttons["rangePreviewReplay"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 4))
        XCTAssertEqual(toggle.label, "Pause preview")
        toggle.tap()
        XCTAssertEqual(toggle.label, "Play preview")
        replay.tap()
        XCTAssertEqual(toggle.label, "Pause preview")
        backFromRange(app)
        XCTAssertTrue(feedback.waitForExistence(timeout: 4))
        XCTAssertEqual(overview.label, original)
        XCTAssertTrue(feedback.label.hasSuffix("G4"))
        XCTAssertEqual(element("learnScore", in: app).value as? String, "1 out of 1 correct, 100 percent")

        overview.tap()
        toggle.tap()
        tapRangeControl("rangeEndIncrease", in: app)
        XCTAssertEqual(toggle.label, "Play preview")
        replay.tap()
        tapRangeControl("rangeEndIncrease", in: app)
        XCTAssertEqual(toggle.label, "Pause preview")
        backFromRange(app)
        XCTAssertTrue(overview.waitForExistence(timeout: 4))
        XCTAssertNotEqual(overview.label, original)
    }

    func testCompletedPassShowsMeasuredTempoFromVaryingAttacks() async throws {
        let app = launch(demo: true)
        showSettings(app)
        let left = app.buttons["handLeft"]
        reveal(left, in: app)
        left.tap()
        closeSettings(app)
        // Play the two-bar right-hand phrase. Deliberately linger on the first two melodic notes.
        let notes = [[62], [65], [69], [67], [62, 65], [64], [62]]
        let delays = [0, 1_150, 720, 270, 120, 450, 160]
        for (pitches, delay) in zip(notes, delays) {
            if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
            for pitch in pitches { app.buttons["key-\(pitch)"].tap() }
        }

        let result = element("phraseResult", in: app)
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertTrue(result.label.contains("100% accuracy"))
        XCTAssertTrue((result.value as? String)?.contains("beats per minute") == true)
        let completion = XCTAttachment(screenshot: app.screenshot())
        completion.name = "Piano roll at passage completion"
        completion.lifetime = .keepAlways
        add(completion)
        result.tap()
        XCTAssertTrue(app.staticTexts["paceComparison"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["paceComparison"].label.contains("×"))
        XCTAssertTrue(app.staticTexts["Steadiness"].exists)
        XCTAssertTrue(element("writtenTempo", in: app).exists)
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = "Performed tempo across a two-bar passage"
        image.lifetime = .keepAlways
        add(image)
        let device = XCUIDevice.shared
        let originalOrientation = device.orientation
        device.orientation = .landscapeLeft
        defer { device.orientation = originalOrientation.isValidInterfaceOrientation ? originalOrientation : .portrait }
        let close = app.buttons["closePaceResults"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in close.isHittable }, object: close)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed)
        close.tap()
        app.buttons["fullscreenRestart"].tap()
        XCTAssertFalse(result.exists)
    }

    func testRepeatingWaitKeepsThePreviousPassResultsWhilePlayingAgain() {
        let app = launch(demo: true)
        showSettings(app)
        let right = app.buttons["handRight"]
        reveal(right, in: app)
        right.tap()
        closeSettings(app)
        app.buttons["fullscreenRepeat"].tap()
        for pitch in [50, 57, 46, 53, 50] { app.buttons["key-\(pitch)"].tap() }

        let lastPass = app.buttons["lastTempoScore"]
        XCTAssertTrue(lastPass.waitForExistence(timeout: 4))
        lastPass.tap()
        XCTAssertTrue(app.staticTexts["4/4 correct"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["paceComparison"].exists)
    }

    func testKeepTempoContinuesThroughMissesAndShowsEndScore() {
        let app = launch()
        showSettings(app)
        app.buttons["style-In Time"].tap()
        app.buttons["doneSettings"].tap()
        let transport = app.buttons["transport"]
        XCTAssertTrue(transport.waitForExistence(timeout: 4))
        transport.tap()
        let result = app.descendants(matching: .any)["phraseResult"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 20))
        XCTAssertTrue(result.label.contains("0%"))
        XCTAssertTrue(result.label.contains("notes hit"))
        result.tap()
        XCTAssertTrue(app.staticTexts["paceInsufficient"].waitForExistence(timeout: 3))
        XCTAssertFalse(element("writtenTempo", in: app).exists)
        app.buttons["closePaceResults"].tap()
        app.buttons["fullscreenRestart"].tap()
        XCTAssertFalse(result.exists)
        XCTAssertEqual(transport.label, "Pause")
    }

    func testModesAreReachableFromThePianoAndWorkAfterReturningToTheApp() {
        let app = launch()
        let menu = app.buttons["quickPracticeMode"]
        let range = rangeButton(app).label
        XCTAssertTrue(menu.isHittable)
        menu.tap()
        app.buttons["Listen"].tap()
        let transport = app.buttons["transport"]
        XCTAssertEqual(transport.label, "Pause")
        transport.tap()
        menu.tap()
        app.buttons["Keep tempo"].tap()
        XCTAssertEqual(transport.label, "Start count-in")
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.tap()
        app.buttons["Wait for notes"].tap()
        XCTAssertFalse(transport.exists)
        XCTAssertEqual(rangeButton(app).label, range)
        app.buttons["key-68"].tap()
        XCTAssertTrue(element("feedback", in: app).label.hasSuffix("G4"))
    }

    func testListenPausesAndRepeatCanBeToggledBesideTheRoll() {
        let app = launch()
        showSettings(app)
        app.buttons["style-Listen"].tap()
        app.buttons["doneSettings"].tap()
        let transport = app.buttons["transport"], repeatButton = app.buttons["fullscreenRepeat"]
        repeatButton.tap()
        XCTAssertEqual(repeatButton.label, "Turn repeat off")
        transport.tap()
        XCTAssertEqual(transport.label, "Pause")
        transport.tap()
        XCTAssertEqual(transport.label, "Resume")
    }

    func testHiddenNoteHintsSurviveRelaunchAndCanBeRestored() {
        let app = launch()
        let feedback = element("feedback", in: app)
        func toggleHints(_ label: String) {
            let button = app.buttons[label]
            if !button.isHittable { app.buttons["More"].tap() }
            XCTAssertTrue(button.isHittable)
            button.tap()
        }

        XCTAssertTrue(feedback.label.hasSuffix("A♭4"))
        toggleHints("Hide notes for memory practice")
        let hiddenFeedback = feedback.label
        XCTAssertTrue(hiddenFeedback.hasPrefix("Step 1 of "), hiddenFeedback)
        app.terminate()
        app.launch()
        XCTAssertTrue(feedback.waitForExistence(timeout: 8))
        XCTAssertEqual(feedback.label, hiddenFeedback)
        toggleHints("Show note hints")
        XCTAssertTrue(feedback.label.hasSuffix("A♭4"))
    }

    func testRetiredScalePreferenceLeavesTheRollAndAccidentalsUnchanged() {
        let preference = "-Passage.highlightScale"
        let app = launch(demo: true, arguments: [preference, "NO"])
        let accidental = app.buttons["key-61"]
        let roll = element("feedback", in: app)
        let keyImage = accidental.screenshot().pngRepresentation
        let rollImage = roll.screenshot().pngRepresentation

        app.terminate()
        app.launchArguments = [preference, "YES"]
        app.launch()
        XCTAssertTrue(accidental.waitForExistence(timeout: 8))
        XCTAssertTrue(accidental.screenshot().pngRepresentation == keyImage)
        XCTAssertTrue(roll.screenshot().pngRepresentation == rollImage)
        XCTAssertFalse((accidental.value as? String ?? "").localizedCaseInsensitiveContains("scale"))
        XCTAssertEqual(app.buttons["key-50"].value as? String, "Left hand")
        XCTAssertEqual(app.buttons["key-62"].value as? String, "Right hand")
        showSettings(app)
        XCTAssertFalse(app.switches["highlightScale"].exists)
    }

    func testSelectedSongModeHandsSpeedRepeatAndRangeSurviveAFullRelaunch() {
        let app = launch(demo: true)
        app.buttons["library"].tap()
        let title = "Valse du petit chien (Minute Waltz)"
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 4))
        row.tap()
        XCTAssertTrue(songTitle(title, in: app).waitForExistence(timeout: 4))

        showSettings(app)
        let mode = app.buttons["style-In Time"]
        mode.tap()
        let left = app.buttons["handLeft"], right = app.buttons["handRight"]
        reveal(left, in: app)
        left.tap()
        XCTAssertFalse(left.isSelected)
        XCTAssertTrue(right.isSelected)
        let speed = app.sliders["Playback speed"]
        reveal(speed, in: app)
        let initialSpeed = speed.value as? String
        speed.adjust(toNormalizedSliderPosition: 0.75)
        let chosenSpeed = speed.value as? String
        XCTAssertNotNil(chosenSpeed)
        XCTAssertNotEqual(chosenSpeed, initialSpeed)
        closeSettings(app)

        let repeatButton = app.buttons["fullscreenRepeat"]
        repeatButton.tap()
        XCTAssertEqual(repeatButton.label, "Turn repeat off")
        let overview = rangeButton(app)
        let initialRange = overview.label
        overview.tap()
        tapRangeControl("rangeEndIncrease", in: app)
        backFromRange(app)
        XCTAssertTrue(overview.waitForExistence(timeout: 4))
        let chosenRange = overview.label
        XCTAssertNotEqual(chosenRange, initialRange)

        app.terminate()
        app.launch()
        XCTAssertTrue(songTitle(title, in: app).waitForExistence(timeout: 8))
        XCTAssertEqual(overview.label, chosenRange)
        XCTAssertEqual(repeatButton.label, "Turn repeat off")
        XCTAssertTrue(app.buttons["quickPracticeMode"].label.contains("Keep tempo"))
        showSettings(app)
        XCTAssertTrue(mode.isSelected)
        reveal(left, in: app)
        XCTAssertFalse(left.isSelected)
        XCTAssertTrue(right.isSelected)
        reveal(speed, in: app)
        XCTAssertEqual(speed.value as? String, chosenSpeed)
    }

    func testEnteredPhraseAndPracticePositionSurviveRelaunch() {
        let app = launch(demo: true)
        let title = "First measure"
        app.buttons["library"].tap()
        let enterPhrase = app.buttons["enterPhrase"]
        reveal(enterPhrase, in: app)
        enterPhrase.tap()
        let name = app.textFields["Phrase name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        app.buttons["entry-key-60"].tap()
        app.buttons["Add note"].tap()
        app.buttons["entry-key-64"].tap()
        name.tap()
        name.typeText(title)
        app.buttons["Save"].tap()
        XCTAssertTrue(songTitle(title, in: app).waitForExistence(timeout: 5))
        app.buttons["key-60"].tap()
        XCTAssertTrue(element("feedback", in: app).label.hasSuffix("E4"))
        showSettings(app)
        app.terminate()
        app.launch()
        XCTAssertTrue(songTitle(title, in: app).waitForExistence(timeout: 5))
        app.buttons["key-64"].tap()
        let result = app.descendants(matching: .any)["phraseResult"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 3))
        XCTAssertTrue(result.label.contains("100%"))
    }
}
