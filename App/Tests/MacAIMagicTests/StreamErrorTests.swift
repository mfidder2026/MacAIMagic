import XCTest
@testable import MacAIMagic

/// An error the engine sends inside the stream is an error, not an empty answer (2026-12-12: the Studio's second engine
/// ran out of GPU memory and every answer read as "the model stopped without working").
final class StreamErrorTests: XCTestCase {
    func testLlamaServerErrorInTheStream() {
        let json: [String: Any] = ["error": ["code": 500, "message": "Compute error.", "type": "server_error"]]
        XCTAssertEqual(ChatClient.streamError(json), "Compute error.")
    }

    func testAnOrdinaryChunkIsNoError() {
        let json: [String: Any] = ["choices": [["delta": ["content": "hoi"]]]]
        XCTAssertNil(ChatClient.streamError(json))
        XCTAssertNil(ChatClient.streamError(["timings": ["predicted_per_second": 40.0]]))
    }

    func testAPlainErrorText() {
        XCTAssertEqual(ChatClient.streamError(["error": "engine is recovering"]), "engine is recovering")
    }

    func testAStudioAgentGetsAtMost64KContext() {
        XCTAssertEqual(AppState.studioAgentContext, 65_536)
    }
}
