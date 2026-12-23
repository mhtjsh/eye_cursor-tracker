import XCTest
@testable import VoiceCore

final class VoiceTests: XCTestCase {
    func testEverydayPhrases() {
        let cases: [(String, VoiceCommand?)] = [
            ("Close.", .window(.close)), ("Minimise.", .window(.minimize)), ("Enlarge", .window(.enlarge)), ("Please make it bigger.", .window(.enlarge)), ("Full-screen.", .window(.fullScreen)),
            ("Click.", .click(.left)), ("Double click", .click(.double)), ("Click save.", .clickNamed("save")), ("Click on the Sign In button", .clickNamed("sign in")),
            ("Scroll down.", .scroll(.down)), ("Type Hello, Mohit!", .type("Hello, Mohit!")), ("Open Safari.", .openApp("safari")), ("Open new tab", .key(.newTab)), ("Go back", .key(.back)),
            ("Dictate.", .dictate), ("Stop listening", .sleep), ("Type", nil), ("", nil)]
        for (s, want) in cases { XCTAssertEqual(CommandParser.parse(s), want, s) }
    }
    func testTalkingNearTheMacDoesNothing() {
        for s in ["We should close the deal tomorrow", "I think it's a good idea to minimize the risk", "Can you enlarge on that point", "he said stop and then left", "that was seven dollars"] { XCTAssertNil(CommandParser.parse(s), s) }
        XCTAssertNil(CommandParser.parse("Seven."), "numbers only count while labels are shown")
        XCTAssertEqual(CommandParser.parse("Seven.", numbersShown: true), .number(7)); XCTAssertEqual(CommandParser.parse("twenty-three", numbersShown: true), .number(23))
    }
    func testBackToBackCommandsEachRunOnce() {
        var t = PhraseTracker(), got: [VoiceCommand] = []
        func add(_ h: [PhraseTracker.Hit]) { got += h.map(\.command) }
        add(t.update("Minimise.", isFinal: false, now: 0)); add(t.tick(0.1)); XCTAssertEqual(got, [])
        add(t.tick(0.45)); XCTAssertEqual(got, [.window(.minimize)])
        add(t.update("Minimise. Enlarge.", isFinal: false, now: 1)); add(t.tick(1.4)); add(t.update("Minimise. Enlarge.", isFinal: true, now: 2)); add(t.tick(3))
        XCTAssertEqual(got, [.window(.minimize), .window(.enlarge)])
    }
    func testCloseWaitsUntilTheSentenceIsOver() {
        var t = PhraseTracker()
        XCTAssertEqual(t.update("Close", isFinal: false, now: 0), []); XCTAssertEqual(t.tick(0.4), [])
        XCTAssertEqual(t.update("Close the deal tomorrow", isFinal: false, now: 0.5), []); XCTAssertEqual(t.tick(2), []); XCTAssertEqual(t.update("Close the deal tomorrow.", isFinal: true, now: 3), [])
    }
    func testClickWaitsForTheName() {
        var t = PhraseTracker()
        XCTAssertEqual(t.update("Click", isFinal: false, now: 0), []); XCTAssertEqual(t.tick(0.6), [])
        XCTAssertEqual(t.update("Click save", isFinal: false, now: 0.65), []); XCTAssertEqual(t.tick(1.5).map(\.command), [.clickNamed("save")])
        XCTAssertEqual(t.update("Click save.", isFinal: true, now: 2), [])
    }
    func testTypeThenPause() {
        var t = PhraseTracker()
        XCTAssertEqual(t.update("Type.", isFinal: true, now: 0), [])
        XCTAssertEqual(t.update("Close the door.", isFinal: false, now: 1), []); XCTAssertEqual(t.tick(2.5), [])
        XCTAssertEqual(t.update("Close the door.", isFinal: true, now: 3).map(\.command), [.type("Close the door.")])
        XCTAssertEqual(t.update("Close.", isFinal: true, now: 5).map(\.command), [.window(.close)])
    }
    func testTypedTextKeepsItsSentences() {
        var t = PhraseTracker()
        XCTAssertEqual(t.update("Type hello. How are you?", isFinal: true, now: 0).map(\.command), [.type("hello. How are you?")])
    }
    func testNamesMatchLabels() {
        XCTAssertEqual(NameMatcher.score(spoken: "save", label: "Save"), 1); XCTAssertEqual(NameMatcher.score(spoken: "log in", label: "Login"), 1)
        XCTAssertGreaterThan(NameMatcher.score(spoken: "save", label: "Save As…"), NameMatcher.score(spoken: "save", label: "Do you want to save"))
        XCTAssertGreaterThan(NameMatcher.score(spoken: "settings", label: "Setting"), 0.5); XCTAssertEqual(NameMatcher.score(spoken: "save", label: "Delete"), 0)
    }
}
