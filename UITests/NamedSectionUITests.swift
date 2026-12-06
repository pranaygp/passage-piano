import XCTest

extension PassageUITests {
    @objc func testNamedSectionsRecallExactNotesAndPersistChangesAfterRelaunch() {
        let app = launch()
        let first = "Opening phrase"
        let second = "Second ending"
        let renamed = "Cadence"
        let end = app.staticTexts["rangeEndNoteValue"]

        func row(_ name: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@",
                                             "recallSection-", name + ",")).firstMatch
        }

        func openSections() {
            let button = app.buttons["rangeSections"]
            if !button.isHittable, app.buttons["More"].isHittable { app.buttons["More"].tap() }
            XCTAssertTrue(button.waitForExistence(timeout: 4))
            button.tap()
            XCTAssertTrue(app.buttons["addSavedSection"].waitForExistence(timeout: 4))
        }

        func saveName(_ name: String, replacing old: String? = nil) {
            let field = app.textFields["Section name"]
            XCTAssertTrue(field.waitForExistence(timeout: 4))
            field.tap()
            if let old {
                XCTAssertEqual(field.value as? String, old)
                field.typeKey("a", modifierFlags: .command)
            }
            field.typeText(name)
            XCTAssertEqual(field.value as? String, name)
            let save = app.buttons["saveSectionName"]
            XCTAssertTrue(app.frame.contains(save.frame))
            save.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertTrue(row(name).waitForExistence(timeout: 4))
        }

        func addSection(_ name: String) {
            app.buttons["addSavedSection"].tap()
            saveName(name)
        }

        func chooseAction(_ action: String, for name: String) {
            let options = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Options for " + name)).firstMatch
            XCTAssertTrue(options.waitForExistence(timeout: 4))
            options.tap()
            app.buttons[action].tap()
        }

        func recall(_ name: String, expecting expected: String) {
            row(name).tap()
            XCTAssertTrue(end.waitForExistence(timeout: 4))
            XCTAssertEqual(end.label, expected)
        }

        rangeButton(app).tap()
        tapRangeControl("rangeEndNotes", in: app)
        tapRangeControl("rangeEndPreviousNote", in: app)
        let firstEnd = end.label
        XCTAssertTrue(firstEnd.hasPrefix("End before "))
        openSections()
        addSection(first)
        let firstID = row(first).identifier
        app.buttons["closeSavedSections"].tap()
        XCTAssertEqual(end.label, firstEnd)

        tapRangeControl("rangeEndPreviousNote", in: app)
        let secondEnd = end.label
        XCTAssertNotEqual(secondEnd, firstEnd)
        openSections()
        addSection(second)
        XCTAssertTrue(row(first).exists)
        let secondID = row(second).identifier
        chooseAction("Rename", for: second)
        saveName(renamed, replacing: second)
        XCTAssertEqual(row(renamed).identifier, secondID)
        XCTAssertFalse(row(second).exists)
        app.buttons["closeSavedSections"].tap()

        tapRangeControl("rangeEndPreviousNote", in: app)
        let updatedEnd = end.label
        XCTAssertNotEqual(updatedEnd, secondEnd)
        openSections()
        chooseAction("Update to current range", for: renamed)
        recall(first, expecting: firstEnd)
        openSections()
        recall(renamed, expecting: updatedEnd)

        openSections()
        chooseAction("Delete", for: renamed)
        let confirmation = app.alerts.buttons["Delete"].firstMatch
        if confirmation.exists { confirmation.tap() } else { app.buttons["Delete"].tap() }
        XCTAssertTrue(row(renamed).waitForNonExistence(timeout: 4))
        XCTAssertTrue(row(first).exists)

        app.terminate()
        app.launch()
        XCTAssertTrue(rangeButton(app).waitForExistence(timeout: 8))
        rangeButton(app).tap()
        openSections()
        XCTAssertEqual(row(first).identifier, firstID)
        XCTAssertFalse(row(renamed).exists)
        recall(first, expecting: firstEnd)
    }
}
