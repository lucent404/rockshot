//
//  TranslationBlockStreamTests.swift
//  RockshotTests
//

import XCTest
@testable import Rockshot

@MainActor
final class TranslationBlockStreamTests: XCTestCase {
  func testPreviewsWithinATextAndMapsOutOfOrderItemsByID() {
    var stream = TranslationBlockStream(count: 3)
    XCTAssertFalse(stream.append("```json\n{ \"items\" : ["))
    XCTAssertTrue(stream.append(#"{"id":"2","text":"先"#))
    XCTAssertEqual(stream.texts, [nil, nil, "先"])
    XCTAssertTrue(stream.append("翻译"))
    XCTAssertEqual(stream.texts, [nil, nil, "先翻译"])
    XCTAssertTrue(stream.append(#""},{"id":0,"text":"后"}]}"#))
    XCTAssertEqual(stream.texts, ["后", nil, "先翻译"])
    XCTAssertFalse(stream.append("\n```"))
  }

  func testEscapesBracketsAndUnicodeAcrossFragments() {
    var stream = TranslationBlockStream(count: 1)
    XCTAssertTrue(stream.append(#"[{"id":0,"text":"A"#))
    XCTAssertFalse(stream.append("\\"))
    XCTAssertEqual(stream.texts, ["A"])
    XCTAssertTrue(stream.append(#"n\"{[文]}\"\\"#))
    XCTAssertEqual(stream.texts, ["A\n\"{[文]}\"\\"])
    XCTAssertFalse(stream.append(#"\uD83D\uD"#))
    XCTAssertTrue(stream.append("E80"))
    XCTAssertEqual(stream.texts, ["A\n\"{[文]}\"\\🚀"])
    XCTAssertFalse(stream.append(#""}]"#))
  }

  func testWaitsForACompleteIDAndRemovesDuplicateTranslations() {
    var stream = TranslationBlockStream(count: 11)
    XCTAssertFalse(stream.append(#"[{"text":"先","id":"1"#))
    XCTAssertTrue(stream.append(#"0"},{"id":99,"text":"越界"}"#))
    XCTAssertNil(stream.texts[1])
    XCTAssertEqual(stream.texts[10], "先")
    XCTAssertTrue(stream.append(#",{"id":10,"text":"冲突"}]"#))
    XCTAssertTrue(stream.texts.allSatisfy { $0 == nil })
  }

  func testUnrelatedJSONCannotPaintText() {
    var stream = TranslationBlockStream(count: 1)
    XCTAssertFalse(stream.append(#"{"debug":[{"id":0,"text":"ignored"}]}"#))
    XCTAssertNil(stream.texts[0])
  }

  func testStreamedSSEPreservesEarlierChunksAndPartialText() async throws {
    let count = RemoteBlockTranslator.maxBlocksPerRequest
    let data1 = try Self.sse([#"[{"id":1,"text":"保存"}]"#])
    let data2 = try Self.sse([#"{"items":[{"id":0,"text":"打"#, #"开"}]}"#])
    let session = MockURLSession { request in
      let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
      return MockURLSession.makeResponse(statusCode: 200, data: body.contains("last-label") ? data2 : data1)
    }
    let blocks = (0..<count).map { "label-\($0)" } + ["last-label"]
    var previews: [[String?]] = []
    let output = try await translator(session).translate(blocks, to: TranslationLanguage(identifier: "zh-Hans")) {
      previews.append($0)
    }
    XCTAssertEqual(session.requests.count, 2)
    XCTAssertTrue(previews.contains { $0[1] == "保存" && $0[count] == "打" })
    XCTAssertEqual(output.texts[1], "保存")
    XCTAssertEqual(output.texts[count], "打开")
    XCTAssertNil(output.texts[0])
    XCTAssertEqual(previews.last, output.texts)
  }

  func testTruncatedJSONRetractsUnconfirmedPreview() async throws {
    let body = try Self.sse([#"[{"id":0,"text":"半截"#])
    let session = MockURLSession { _ in MockURLSession.makeResponse(statusCode: 200, data: body) }
    var previews: [[String?]] = []
    let output = try await translator(session).translate(["fragment"], to: TranslationLanguage(identifier: "zh-Hans")) {
      previews.append($0)
    }
    XCTAssertEqual(previews, [["半截"], [nil]])
    XCTAssertEqual(output.texts, [nil])
  }

  func testOrdinaryBlockTranslationDoesNotRequestStreaming() async throws {
    let data = try JSONSerialization.data(withJSONObject: [
      "choices": [["message": ["content": #"[{"id":0,"text":"保存"}]"#]]],
    ])
    let session = MockURLSession { _ in MockURLSession.makeResponse(statusCode: 200, data: data) }
    let output = try await translator(session).translate(["Save"], to: TranslationLanguage(identifier: "zh-Hans"))
    XCTAssertEqual(output.texts, ["保存"])
    let body = try XCTUnwrap(session.requests.first?.httpBody)
    let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
    XCTAssertNotEqual(json["stream"] as? Bool, true)
  }

  func testCancellationStopsFurtherPreviewsAndSkipsNextChunk() async throws {
    let data = try Self.sse([#"[{"id":0,"text":"取"#, #"消"}]"#])
    let session = MockURLSession { _ in MockURLSession.makeResponse(statusCode: 200, data: data) }
    let blocks = Array(repeating: "Cancel", count: RemoteBlockTranslator.maxBlocksPerRequest + 1)
    var previews = 0
    let task = Task {
      try await translator(session).translate(blocks, to: TranslationLanguage(identifier: "zh-Hans")) { _ in
        previews += 1
        withUnsafeCurrentTask { $0?.cancel() }
      }
    }
    do {
      _ = try await task.value
      XCTFail("Cancelled translation returned a final result")
    } catch is CancellationError {}
    XCTAssertEqual(previews, 1)
    XCTAssertEqual(session.requests.count, 1)
  }

  private func translator(_ session: MockURLSession) -> RemoteBlockTranslator {
    let model = CustomOCRModel(id: UUID(), name: "Test", baseURL: "https://example.invalid/v1", modelIdentifier: "test")
    return RemoteBlockTranslator(model: model, keychainStore: FakeOCRKeychainStore(), session: session)
  }

  private static func sse(_ fragments: [String]) throws -> Data {
    let events = try fragments.map { fragment in
      let data = try JSONSerialization.data(withJSONObject: ["choices": [["delta": ["content": fragment]]]])
      return "data: " + String(decoding: data, as: UTF8.self) + "\n\n"
    }
    return Data((events.joined() + "data: [DONE]\n\n").utf8)
  }
}
