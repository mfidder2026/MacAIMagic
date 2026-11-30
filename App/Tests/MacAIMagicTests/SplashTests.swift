import XCTest
@testable import MacAIMagic

/// Splash as a second engine (docs/RESEARCH.md section 32): which Macs, which models, and how it is downloaded.
final class SplashTests: XCTestCase {
    func testTheChipGenerationIsReadFromItsName() {
        XCTAssertEqual(SystemInfo.generation(of: "Apple M3 Max"), 3)
        XCTAssertEqual(SystemInfo.generation(of: "Apple M1"), 1)
        XCTAssertEqual(SystemInfo.generation(of: "Apple M5 Pro"), 5)
        XCTAssertEqual(SystemInfo.generation(of: "Apple M10 Ultra"), 10)
        XCTAssertNil(SystemInfo.generation(of: "Apple Silicon"))
    }

    func testOnlyAnM3OrNewerWithMacOS26Point4() {
        let new = OperatingSystemVersion(majorVersion: 26, minorVersion: 4, patchVersion: 0)
        XCTAssertNil(SplashRuntime.unavailableReason(chip: "Apple M3 Max", os: new))
        XCTAssertNil(SplashRuntime.unavailableReason(chip: "Apple M5", os: OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0)))
        XCTAssertNotNil(SplashRuntime.unavailableReason(chip: "Apple M1", os: new))
        XCTAssertNotNil(SplashRuntime.unavailableReason(chip: "Apple M2 Ultra", os: new))
        XCTAssertNotNil(SplashRuntime.unavailableReason(chip: "Apple M4", os: OperatingSystemVersion(majorVersion: 26, minorVersion: 3, patchVersion: 0)))
        XCTAssertNotNil(SplashRuntime.unavailableReason(chip: "Apple Silicon", os: new))
    }

    func testTheCatalogNamesSplashAndItsDrafts() throws {
        let c = ModelCatalog.shared
        let engine = try XCTUnwrap(c.engine("splash"))
        XCTAssertEqual(engine.version, "1.7.4")
        XCTAssertEqual(engine.sha256.count, 64)
        XCTAssertTrue(engine.url.contains("/releases/download/1.7.4/"))
        let withSplash = c.models.filter { $0.splash != nil }.map(\.id).sorted()
        XCTAssertEqual(withSplash, ["inkling-2-mini-q4", "qwen3.6-35b-a3b-heretic-q4", "qwen3.6-35b-a3b-q4", "qwen3.8-27b-q8"])
        for m in c.models.compactMap({ $0.splash.map { ($0, $0) } }).map(\.0) {
            XCTAssertEqual(Set(m.draft.map(\.local)), ["dflash2/config.json", "dflash2/model.safetensors"])
            for f in m.draft {
                XCTAssertEqual(f.sha256.count, 64, f.local)
                XCTAssertTrue(f.url.contains("/resolve/") && !f.url.contains("/resolve/main/"), "pinned to a commit: \(f.url)")
            }
        }
        // the Heretic is Qwen3.6 with other weights: the same draft
        XCTAssertEqual(c.model("qwen3.6-35b-a3b-heretic-q4")?.splash, c.model("qwen3.6-35b-a3b-q4")?.splash)
        XCTAssertNil(c.model("glm-5.3-flash-compact")?.splash)
    }

    func testTheDraftDownloadsUnderAKeyOfItsOwn() {
        XCTAssertEqual(ModelStore.splashKey("qwen3.6-35b-a3b-q4"), "splash:qwen3.6-35b-a3b-q4")
    }
}
