import XCTest

/// Walks through the app and attaches screenshots (exported by CI to the `cider-screenshots` branch).
/// Each test launches the app with `-uiTesting`, which loads demo projects and a scripted mock model.
final class ScreenshotTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = true
        app = XCUIApplication()
        app.launchArguments = ["-uiTesting"]
        app.launch()
    }

    // MARK: Helpers

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @discardableResult
    private func tap(_ element: XCUIElement, timeout: TimeInterval = 10) -> Bool {
        guard element.waitForExistence(timeout: timeout) else {
            XCTFail("Missing: \(element)")
            return false
        }
        element.tap()
        return true
    }

    /// The simulator shows a one-time "slide to type" tip over the keyboard.
    private func dismissKeyboardTip() {
        let button = app.buttons["Continue"].firstMatch
        if button.waitForExistence(timeout: 2) { button.tap() }
    }

    private func openProject(_ name: String) {
        // List rows are matched by their visible name; the identifier is not always exposed on the cell.
        let byID = app.buttons["project.\(name)"].firstMatch
        let row = byID.waitForExistence(timeout: 3) ? byID : app.staticTexts[name].firstMatch
        tap(row)
        if !app.buttons["run-button"].waitForExistence(timeout: 10) {
            XCTFail("Workspace for \(name) did not open")
        }
    }

    /// Waits for text to appear anywhere in the running app's web view.
    private func waitForWebText(_ text: String, timeout: TimeInterval) -> Bool {
        let predicate = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)
        return app.webViews.descendants(matching: .any).matching(predicate).firstMatch.waitForExistence(timeout: timeout)
    }

    /// Waits for text anywhere on screen (labels of any element, including rows and buttons).
    private func waitForText(_ text: String, timeout: TimeInterval) -> Bool {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
            .waitForExistence(timeout: timeout)
    }

    // MARK: Screens

    func test01ProjectsAndTemplates() {
        XCTAssertTrue(app.staticTexts["To-do"].waitForExistence(timeout: 10), "demo projects were not listed")
        for name in ["Comet Dodge", "Commute Log", "Text Tool", "Hello Python"] {
            XCTAssertTrue(app.staticTexts[name].exists, "\(name) is not listed")
        }
        shot("01-projects")
        tap(app.buttons["Add"].firstMatch)
        tap(app.buttons["New project"].firstMatch)
        XCTAssertTrue(app.navigationBars["New project"].waitForExistence(timeout: 5), "New project screen did not open")
        XCTAssertTrue(app.descendants(matching: .any)["template.todo-pwa"].waitForExistence(timeout: 5),
                      "templates are not offered")
        shot("02-new-project")
    }

    func test02EditorFilesAndRun() {
        openProject("To-do")
        // Wait for CodeMirror to render the file before taking the picture.
        if !waitForWebText("doctype", timeout: 15) { XCTFail("Editor did not show index.html") }
        sleep(1)
        shot("03-editor")
        if tap(app.buttons["files-button"].firstMatch) {
            sleep(1)
            shot("04-files")
            tap(app.buttons["Done"].firstMatch)
        }
        tap(app.buttons["run-button"].firstMatch)
        let field = app.webViews.textFields.firstMatch
        if field.waitForExistence(timeout: 10) {
            field.tap()
            dismissKeyboardTip()
            field.typeText("Buy train tickets\n")
            field.typeText("Charge headphones\n")
            // The app itself must have added the items (its JavaScript ran).
            XCTAssertTrue(waitForWebText("Charge headphones", timeout: 5), "the to-do app did not add the item")
        } else {
            XCTFail("The to-do app did not run")
        }
        sleep(1)
        shot("05-run")
    }

    func test03AssistantProposesAnEdit() {
        openProject("To-do")
        tap(app.buttons["assistant-button"].firstMatch)
        let input = app.textFields["Ask or describe a change…"].firstMatch
        guard input.waitForExistence(timeout: 10) else {
            XCTFail("The assistant did not open")
            return
        }
        input.tap()
        dismissKeyboardTip()
        input.typeText("Rename the list for my commute")
        shot("06-assistant")
        tap(app.buttons["arrow.up.circle.fill"].firstMatch)
        // The scripted model always replies with an edit, so the review sheet must open.
        guard app.navigationBars["Review changes"].waitForExistence(timeout: 20) else {
            shot("07-assistant-reply")
            XCTFail("The edit was not offered for review")
            return
        }
        XCTAssertTrue(waitForText("Train to-do", timeout: 5), "the diff does not show the new line")
        shot("07-review-diff")
        tap(app.buttons["Apply"].firstMatch)
        // The applied edit is in the file: the editor shows the new heading.
        XCTAssertTrue(waitForWebText("Train to-do", timeout: 10), "the edit was not applied to index.html")
        sleep(1)
        shot("08-after-apply")
    }

    func test04PythonDataApp() {
        openProject("Commute Log")
        tap(app.buttons["run-button"].firstMatch)
        // First run downloads Pyodide, pandas and matplotlib.
        let ready = waitForWebText("trips from data.csv", timeout: 240)
        if !ready { XCTFail("The Python app did not finish") }
        sleep(2)
        shot("09-python-data")
    }

    func test05Game() {
        openProject("Comet Dodge")
        tap(app.buttons["run-button"].firstMatch)
        if tap(app.webViews.buttons["Play"].firstMatch) {
            // The Play button belongs to the start screen; it goes away once the game runs.
            XCTAssertTrue(app.webViews.buttons["Play"].firstMatch.waitForNonExistence(timeout: 5), "the game did not start")
            let start = app.webViews.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
            start.press(forDuration: 0.1, thenDragTo: app.webViews.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)))
            sleep(1)
        }
        shot("10-game")
    }

    func test06Settings() {
        tap(app.buttons["Settings"].firstMatch)
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5), "Settings did not open")
        shot("11-settings")
        if tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'AI model'")).firstMatch, timeout: 5) {
            sleep(1)
            shot("12-ai-models")
            app.navigationBars.buttons.firstMatch.tap()
        }
        if tap(app.buttons["Python"].firstMatch, timeout: 5) {
            XCTAssertTrue(waitForText("Packages for offline use", timeout: 5), "Python settings are incomplete")
            sleep(1)
            shot("13-python")
        }
    }

    func test08FocusMode() {
        openProject("Notes")
        XCTAssertTrue(waitForWebText("Notes", timeout: 15), "the note did not load")
        tap(app.buttons["more-button"].firstMatch)
        tap(app.buttons["Focus mode"].firstMatch, timeout: 5)
        // Only the text and a faint word count remain.
        XCTAssertTrue(app.descendants(matching: .any)["focus-word-count"].waitForExistence(timeout: 5),
                      "focus mode did not open")
        XCTAssertFalse(app.buttons["run-button"].exists, "the toolbar is still shown")
        XCTAssertFalse(app.navigationBars.buttons["Projects"].exists)
        sleep(1)
        shot("16-focus-mode")
        tap(app.buttons["focus-exit"].firstMatch)
        XCTAssertTrue(app.buttons["run-button"].waitForExistence(timeout: 5), "leaving focus mode did not restore the toolbar")
    }

    func test07Git() {
        openProject("Text Tool")
        tap(app.buttons["more-button"].firstMatch)
        if tap(app.buttons["Git…"].firstMatch, timeout: 5) {
            sleep(2)
            shot("14-git")
            let initialize = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Create Git repository'")).firstMatch
            guard initialize.waitForExistence(timeout: 5) else {
                XCTFail("Git did not offer to create a repository")
                return
            }
            initialize.tap()
            // A new repository lists the project's files as changes to commit.
            XCTAssertTrue(waitForText("tool.js", timeout: 10), "the new repository shows no changes")
            sleep(1)
            shot("15-git-changes")
        }
    }
}
