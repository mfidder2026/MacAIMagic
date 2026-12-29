import XCTest
@testable import MacAIMagic

/// What came from WinAIMagic up to 1.14.61.
@MainActor
final class TakenOver1461Tests: XCTestCase {
    /// The engine fetches a picture by its address itself, from this Mac: a program on the shared /v1 sends the picture along.
    func testAProgramOnTheSharedAddressNamesNoPictureByItsAddress() {
        func fine(_ s: String) -> Bool { ShareServer.bringsItsOwnMedia(Data(s.utf8)) }
        XCTAssertTrue(fine(#"{"messages":[{"role":"user","content":"Lees http://192.168.1.1/ eens"}]}"#), "an address in the text is only text")
        XCTAssertTrue(fine(#"{"messages":[{"role":"user","content":[{"type":"image_url","image_url":{"url":"data:image/png;base64,AAAA"}}]}]}"#))
        XCTAssertTrue(fine(#"{"tools":[{"function":{"parameters":{"properties":{"url":{"description":"http://…"}}}}}]}"#))
        for bad in [#"{"messages":[{"content":[{"type":"image_url","image_url":{"url":"http://127.0.0.1:8080/x.png"}}]}]}"#,
                    #"{"messages":[{"content":[{"type":"image_url","image_url":" HTTPS://example.com/x.png"}]}]}"#,
                    #"{"messages":[{"content":[{"type":"image_url","image_url":{"url":"file:///etc/passwd"}}]}]}"#,
                    #"{"messages":[{"content":[{"\u0069mage_url":{"url":"\u0068ttp://10.0.0.1/"}}]}]}"#,
                    #"{"messages":[{"content":[{"type":"input_audio","input_audio":{"data":"http://10.0.0.1/a.wav"}}]}]}"#, "geen json"] {
            XCTAssertFalse(fine(bad), bad)
        }
    }

    /// At home IPv6 gives the printer a public address: it is inside all the same.
    func testTheNetworkTheMacIsOnIsItsOwn() async {
        let home = WebTools.Network([0x2a, 0x02, 0, 1, 0, 2, 0, 3, 0, 0, 0, 0, 0, 0, 0, 5], mask: [UInt8](repeating: 0xFF, count: 8) + [UInt8](repeating: 0, count: 8))
        XCTAssertTrue(home.holds([0x2a, 0x02, 0, 1, 0, 2, 0, 3, 9, 9, 9, 9, 9, 9, 9, 9]))
        XCTAssertFalse(home.holds([0x2a, 0x02, 0, 1, 0, 2, 0, 4, 0, 0, 0, 0, 0, 0, 0, 5]))
        XCTAssertFalse(home.holds([1, 1, 1, 1]))
        let vpn = WebTools.Network([5, 6, 7, 8], mask: [0x80, 0, 0, 0])
        XCTAssertTrue(vpn.holds([5, 6, 7, 8]))
        XCTAssertFalse(vpn.holds([5, 6, 7, 9]), "half the internet is not the own network")
        XCTAssertTrue(WebTools.ownNetworks().contains { $0.holds([127, 0, 0, 1]) })
        let open = await WebTools.isPrivate(URL(string: "http://1.1.1.1/")!)
        XCTAssertFalse(open)
    }

    func testThePillSaysWhyInAFewWords() {
        XCTAssertEqual(EngineStatusPill.gist("Er is te weinig geheugen. Sluit andere apps."), "Er is te weinig geheugen")
        XCTAssertEqual(EngineStatusPill.gist("kort\ntweede regel"), "kort")
        XCTAssertLessThanOrEqual(EngineStatusPill.gist(String(repeating: "lang ", count: 40)).count, 60)
    }

    /// A small model can go on filling a list until its answer is cut off.
    func testEveryListOfTheReportHasAMost() throws {
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(MeetingReporter.schema.json.utf8)) as? [String: Any])
        var lists = 0
        func look(_ v: Any) {
            if let d = v as? [String: Any] {
                if d["type"] as? String == "array" { lists += 1; XCTAssertNotNil(d["maxItems"]) }
                d.values.forEach(look)
            } else if let a = v as? [Any] { a.forEach(look) }
        }
        look(json)
        XCTAssertGreaterThan(lists, 6)
    }
}
