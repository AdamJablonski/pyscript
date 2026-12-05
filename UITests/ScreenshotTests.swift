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

    // MARK: Screens

    /// Diagnostics: what the app shows right after opening a project.
    func test00OpenProjectTimeline() {
        _ = app.staticTexts["To-do"].waitForExistence(timeout: 10)
        app.staticTexts["To-do"].firstMatch.tap()
        usleep(300_000)
        shot("90-debug-0.3s")
        sleep(1)
        shot("91-debug-1.3s")
        sleep(3)
        shot("92-debug-4.3s")
        print("DEBUG-TREE-START")
        print(app.debugDescription.split(separator: "\n").prefix(80).joined(separator: "\n"))
        print("DEBUG-TREE-END")
    }

    func test01ProjectsAndTemplates() {
        _ = app.staticTexts["To-do"].waitForExistence(timeout: 10)
        shot("01-projects")
        tap(app.buttons["Add"].firstMatch)
        tap(app.buttons["New project"].firstMatch)
        _ = app.navigationBars["New project"].waitForExistence(timeout: 5)
        shot("02-new-project")
    }

    func test02EditorFilesAndRun() {
        openProject("To-do")
        sleep(2) // editor web view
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
            field.typeText("Buy train tickets\n")
            field.typeText("Charge headphones\n")
        }
        sleep(1)
        shot("05-run")
    }

    func test03AssistantProposesAnEdit() {
        openProject("To-do")
        tap(app.buttons["assistant-button"].firstMatch)
        let input = app.textFields["Ask or describe a change…"].firstMatch
        if input.waitForExistence(timeout: 10) {
            input.tap()
            input.typeText("Rename the list for my commute")
            shot("06-assistant")
            app.buttons["arrow.up.circle.fill"].firstMatch.tap()
        }
        // The review sheet opens when the reply contains an edit.
        if app.navigationBars["Review changes"].waitForExistence(timeout: 20) {
            shot("07-review-diff")
            tap(app.buttons["Apply"].firstMatch)
            sleep(1)
            shot("08-after-apply")
        } else {
            shot("07-assistant-reply")
        }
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
            let start = app.webViews.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
            start.press(forDuration: 0.1, thenDragTo: app.webViews.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)))
            sleep(1)
        }
        shot("10-game")
    }

    func test06Settings() {
        tap(app.buttons["Settings"].firstMatch)
        _ = app.navigationBars.firstMatch.waitForExistence(timeout: 5)
        shot("11-settings")
        if tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'AI model'")).firstMatch, timeout: 5) {
            sleep(1)
            shot("12-ai-models")
            app.navigationBars.buttons.firstMatch.tap()
        }
        if tap(app.buttons["Python"].firstMatch, timeout: 5) {
            sleep(1)
            shot("13-python")
        }
    }

    func test07Git() {
        openProject("Text Tool")
        tap(app.buttons["more-button"].firstMatch)
        if tap(app.buttons["Git…"].firstMatch, timeout: 5) {
            sleep(2)
            shot("14-git")
            let initialize = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Create Git repository'")).firstMatch
            if initialize.waitForExistence(timeout: 5) {
                initialize.tap()
                sleep(3)
                shot("15-git-changes")
            }
        }
    }
}
