import XCTest
@testable import MacAIMagic

final class AppLogTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("applog-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    func testAnErrorIsWrittenWithTimeAreaAndIndentedLines() throws {
        let log = folder.appendingPathComponent("app.log")
        AppLog.write("FOUT", "Gesprek", "first\nsecond", to: log)
        AppLog.flush()
        let text = try String(contentsOf: log, encoding: .utf8)
        XCTAssertTrue(text.contains("[FOUT] Gesprek: first\n    second\n"), text)
        XCTAssertTrue(text.hasPrefix("20"), text)
    }

    func testALongLogKeepsItsNewestHalfFromAWholeLine() throws {
        let log = folder.appendingPathComponent("app.log")
        let line = String(repeating: "x", count: 99)
        for i in 0..<(AppLog.maxBytes / 100 + 50) { AppLog.write("info", "t", "\(i) \(line)", to: log) }
        AppLog.flush()
        let text = try String(contentsOf: log, encoding: .utf8)
        XCTAssertLessThanOrEqual(text.utf8.count, AppLog.maxBytes)
        XCTAssertTrue(text.hasPrefix("20"), String(text.prefix(80)))
        XCTAssertTrue(text.contains("\(AppLog.maxBytes / 100 + 49) "))
    }

    func testTheAppLogComesFirstThenTheNewest() throws {
        let fm = FileManager.default
        for (name, age) in [("engine.log", 100.0), ("image.log", 10.0), ("app.log", 1000.0), ("notes.txt", 0.0)] {
            let u = folder.appendingPathComponent(name)
            fm.createFile(atPath: u.path, contents: Data("x\n".utf8))
            try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: u.path)
        }
        XCTAssertEqual(AppLog.files(in: folder).map(\.lastPathComponent), ["app.log", "image.log", "engine.log"])
    }

    func testTheTailStartsOnAWholeLine() throws {
        let u = folder.appendingPathComponent("engine.log")
        try Data("aaaa\nbbbb\ncccc\n".utf8).write(to: u)
        XCTAssertEqual(AppLog.tail(u, bytes: 7), "cccc\n")
        XCTAssertEqual(AppLog.tail(u), "aaaa\nbbbb\ncccc\n")
    }

    func testANewStartKeepsTheLogOfTheRunBefore() throws {
        let u = folder.appendingPathComponent("engine.log")
        try Data("crash\n".utf8).write(to: u)
        EngineController.keepPrevious(u)
        XCTAssertFalse(FileManager.default.fileExists(atPath: u.path))
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("engine.previous.log"), encoding: .utf8), "crash\n")
    }
}
