import XCTest
@testable import MacAIMagic

private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")

/// draw_image: a picture of the image model to a C64 sprite (RESEARCH section 42).
@MainActor
final class StudioSpriteTests: XCTestCase {
    /// A picture of `w` x `h` on magenta with rectangles of a colour.
    private func picture(_ w: Int, _ h: Int, _ parts: [(CGRect, (Double, Double, Double))]) -> SpriteConverter.Picture {
        var rgb = [(Double, Double, Double)](repeating: (255, 0, 255), count: w * h)
        for (rect, c) in parts {
            for y in Int(rect.minY)..<Int(rect.maxY) { for x in Int(rect.minX)..<Int(rect.maxX) { rgb[y * w + x] = c } }
        }
        return SpriteConverter.Picture(width: w, height: h, rgb: rgb)
    }

    func testAFigureBecomesAMulticolourSprite() throws {
        // a green body with a yellow head and black feet, in the middle of a 240 x 240 picture
        let p = picture(240, 240, [(CGRect(x: 90, y: 40, width: 60, height: 40), (190, 200, 110)),
                                   (CGRect(x: 80, y: 80, width: 80, height: 100), (90, 140, 70)),
                                   (CGRect(x: 80, y: 180, width: 80, height: 20), (0, 0, 0))])
        let s = try XCTUnwrap(SpriteConverter.convert(p, format: .c64Multicolor))
        XCTAssertEqual(s.rows.count, 21)
        XCTAssertTrue(s.rows.allSatisfy { $0.count == 12 })
        XCTAssertEqual(Set(s.colors), [0, 5, 7], "black, green and yellow of the 16")
        let letter = { (c: Int) in Character(["A", "B", "C"][s.colors.firstIndex(of: c)!]) }
        XCTAssertEqual(s.rows[0].filter { $0 != "." }.allSatisfy { $0 == letter(7) }, true, "the head on top is yellow")
        XCTAssertTrue(s.rows[20].contains(letter(0)), "the feet at the bottom are black")
        XCTAssertTrue(s.rows[10].contains(letter(5)))
        XCTAssertTrue(s.rows[10].hasPrefix("."), "the narrow figure is centred: transparent at the sides")
        XCTAssertEqual(s.bytes.count, 63)
    }

    func testTheBytesFollowTheC64() {
        // one row: A B C . then transparent; 01 10 11 00 = $6c
        var rows = Array(repeating: String(repeating: ".", count: 12), count: 21)
        rows[0] = "ABC........."
        let s = PixelSprite(format: .c64Multicolor, colors: [0, 5, 7], rows: rows)
        XCTAssertEqual(Array(s.bytes.prefix(3)), [0x6c, 0, 0])
        XCTAssertTrue(s.bytes.dropFirst(3).allSatisfy { $0 == 0 })
        var hires = Array(repeating: String(repeating: ".", count: 24), count: 21)
        hires[0] = "A.......AAAAAAAA.......A"
        XCTAssertEqual(Array(PixelSprite(format: .c64Hires, colors: [1], rows: hires).bytes.prefix(3)), [0x80, 0xff, 0x01])
        XCTAssertTrue(s.text.contains("01, shared $D025"))
    }

    func testTidyingRemovesLoosePixelsAndFillsHoles() {
        var rows = Array(repeating: String(repeating: ".", count: 12), count: 21)
        rows[0] = "A..........."   // alone: goes
        rows[5] = "...BBB......"
        rows[6] = "...B.B......"   // a hole inside: filled with B
        rows[7] = "...BCB......"   // C between B on all sides... only 3: stays
        rows[8] = "...BBB......"
        let t = SpriteConverter.tidy(PixelSprite(format: .c64Multicolor, colors: [0, 5, 7], rows: rows))
        XCTAssertEqual(t.rows[0], String(repeating: ".", count: 12))
        XCTAssertEqual(t.rows[6], "...BBB......")
        var speck = Array(repeating: String(repeating: ".", count: 12), count: 21)
        speck[1] = "BBB........."; speck[2] = "BCB........."; speck[3] = "BBB........."
        XCTAssertEqual(SpriteConverter.tidy(PixelSprite(format: .c64Multicolor, colors: [0, 5, 7], rows: speck)).rows[2], "BBB.........")
    }

    func testAnEmptyPictureHasNoSprite() {
        XCTAssertNil(SpriteConverter.convert(picture(64, 64, []), format: .c64Multicolor))
        XCTAssertEqual(SpriteConverter.combinations(16, 3).count, 560)
        XCTAssertEqual(SpriteFormat.named("C64 multicolor"), .c64Multicolor)
        XCTAssertEqual(SpriteFormat.named("c64_hires"), .c64Hires)
        XCTAssertNil(SpriteFormat.named("nes"))
    }

    /// A hero FLUX.2 klein drew for the comparison (seed 1, halved): the same three colours as the Python converter
    /// chose at full size, black, green and yellow.
    func testAFluxPicture() throws {
        let p = try XCTUnwrap(SpriteConverter.Picture(url: fixtures.appendingPathComponent("flux-hero.png")))
        let s = try XCTUnwrap(SpriteConverter.convert(p, format: .c64Multicolor))
        XCTAssertEqual(Set(s.colors), [0, 5, 7])
        let filled = s.rows.joined().filter { $0 != "." }.count
        XCTAssertGreaterThan(filled, 80, "a figure, not a few dots")
        XCTAssertLessThan(filled, 200, "not the whole box")
        let png = try XCTUnwrap(SpriteConverter.png(s))
        XCTAssertEqual(Array(png.prefix(4)), [0x89, 0x50, 0x4e, 0x47])
    }

    /// The designer may draw only where it may write.
    func testDrawingKeepsToTheRolesFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sprite-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let designer = StudioDefaults.roles.first { $0.id == "vormgever" }!
        let run = StudioRun(role: designer, lead: UUID(), isLead: false, imageModel: "FLUX")
        func call(_ path: String) -> ToolCall {
            ToolCall(id: "1", name: StudioTools.draw, arguments: "{\"description\":\"a hero\",\"path\":\"\(path)\"}")
        }
        WorkspaceTools.$current.withValue(folder.path) {
            XCTAssertNil(run.refusal(for: call("gfx/hero.png")))
            XCTAssertNotNil(run.refusal(for: call("src/hero.png")))
        }
        XCTAssertTrue(designer.prompt.contains("draw_image"))
    }
}

/// By hand: MACAIMAGIC_SPRITE_DIR=<folder of pictures> swift test --filter StudioSpriteBatch writes <name>-sprite.txt and
/// <name>-sprite.png beside each PNG, as draw_image does.
final class StudioSpriteBatch: XCTestCase {
    func testConvertAFolder() throws {
        guard let dir = ProcessInfo.processInfo.environment["MACAIMAGIC_SPRITE_DIR"] else { throw XCTSkip("MACAIMAGIC_SPRITE_DIR not set") }
        let folder = URL(fileURLWithPath: dir)
        for url in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            where url.pathExtension == "png" && !url.lastPathComponent.contains("-sprite") {
            let p = try XCTUnwrap(SpriteConverter.Picture(url: url))
            let s = SpriteConverter.tidy(try XCTUnwrap(SpriteConverter.convert(p, format: .c64Multicolor)))
            let base = url.deletingPathExtension().path
            try (s.text + "\n").write(toFile: base + "-sprite.txt", atomically: true, encoding: .utf8)
            try SpriteConverter.png(s)?.write(to: URL(fileURLWithPath: base + "-sprite.png"))
        }
    }
}
