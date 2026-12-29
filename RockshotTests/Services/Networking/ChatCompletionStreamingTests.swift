import Foundation
import XCTest
@testable import Rockshot

@MainActor
final class ChatCompletionStreamingTests: XCTestCase {
  private let messages = [ChatCompletionMessage(role: "user", text: "Translate")]

  private func client(
    session: URLSessionProtocol,
    kind: EndpointProtocolKind = .openAICompatible,
    key: String = "fixture"
  ) -> OpenAICompatibleChatClient {
    let model = CustomOCRModel(
      name: "Test", baseURL: "https://stream.fixture.invalid/v1", modelIdentifier: "example", protocolKind: kind
    )
    let keychain = FakeOCRKeychainStore()
    keychain.seedKey(key, for: model.id)
    return OpenAICompatibleChatClient(
      model: model, keychainStore: keychain, session: session, timeout: 4, environment: [:]
    )
  }

  private func reply(_ source: String) -> MockURLSession {
    MockURLSession { _ in MockURLSession.makeResponse(statusCode: 200, data: Data(source.utf8)) }
  }

  func testChatDeltasKeepWhitespaceAndSkipReasoningOtherChoicesAndUsage() async throws {
    let session = reply("""
    : ping
    data: {"choices":[{"delta":{"role":"assistant","reasoning_content":"hidden"}}]}

    data: {"choices":[{"index":0,"delta":{"content":"你 "}},{"index":1,"delta":{"content":"other"}}]}
    data: {"choices":[{"delta":{"content":[{"type":"text","text":"好"}]}}]}
    data: {"choices":[],"usage":{"total_tokens":42}}
    data: [DONE]
    """)
    var deltas: [String] = []
    let result = try await client(session: session).stream(messages: messages) { deltas.append($0) }
    XCTAssertEqual(result, "你 好")
    XCTAssertEqual(deltas, ["你 ", "好"])
    let request = try XCTUnwrap(session.requests.first)
    XCTAssertEqual(request.url?.path, "/v1/chat/completions")
    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
    XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/event-stream")
    let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any]
    XCTAssertEqual(body?["stream"] as? Bool, true)
  }

  func testAnthropicOnlyForwardsTextDeltas() async throws {
    let session = reply("""
    event: content_block_delta
    data: {"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"hidden"}}
    data: {"type":"content_block_start","content_block":{"type":"text","text":"Hello"}}
    data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"!"}}
    data: {"type":"message_stop"}
    """)
    var deltas: [String] = []
    let result = try await client(session: session, kind: .anthropicMessages).stream(messages: messages) {
      deltas.append($0)
    }
    XCTAssertEqual(result, "Hello!")
    XCTAssertEqual(deltas, ["Hello", "!"])
    let request = try XCTUnwrap(session.requests.first)
    XCTAssertEqual(request.url?.path, "/v1/messages")
    XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "fixture")
    XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
  }

  func testOAuthResponsesNeverRepeatCompletedText() async throws {
    let session = reply("""
    data: {"type":"response.output_text.delta","delta":"分"}
    data: {"type":"response.output_text.delta","delta":"段"}
    data: {"type":"response.output_text.done","text":"分段"}
    data: {"type":"response.completed","response":{"status":"completed"}}
    """)
    let credentials = OAuthAccountCredentials(
      kind: .codex, clientID: AIProviderOAuthService.codexClientID, access: "token", refresh: "refresh",
      expiresAtMs: AIProviderOAuthService.nowMilliseconds() + 3_600_000, accountID: "acct_1", email: nil, plan: nil
    )
    let api = client(session: session, key: AIProviderOAuthService.encodeCredentials(credentials))
    var deltas: [String] = []
    let result = try await api.stream(messages: messages) { deltas.append($0) }
    XCTAssertEqual(result, "分段")
    XCTAssertEqual(deltas, ["分", "段"])
    let request = try XCTUnwrap(session.requests.first)
    XCTAssertTrue(request.url?.path.hasSuffix("/responses") == true)
    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token")
  }

  func testJSONOnlyServerDeliversOneAnswerWithoutSecondRequest() async throws {
    let session = reply("""
    {
      "choices": [{"message": {"content": "一次"}}]
    }
    """)
    var deltas: [String] = []
    let result = try await client(session: session).stream(messages: messages) { deltas.append($0) }
    XCTAssertEqual(result, "一次")
    XCTAssertEqual(deltas, ["一次"])
    XCTAssertEqual(session.requests.count, 1)
  }

  func testUnsupportedStreamFlagFallsBackToNormalRequestOnce() async throws {
    let session = MockURLSession { request in
      let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any]
      if body?["stream"] as? Bool == true {
        return MockURLSession.makeResponse(statusCode: 400, data: Data("stream unsupported".utf8))
      }
      return MockURLSession.makeResponse(statusCode: 200, data: Data(#"{"choices":[{"message":{"content":"ok"}}]}"#.utf8))
    }
    var deltas: [String] = []
    let result = try await client(session: session).stream(messages: messages) { deltas.append($0) }
    XCTAssertEqual(result, "ok")
    XCTAssertEqual(deltas, ["ok"])
    XCTAssertEqual(session.requests.count, 2)
  }

  func testErrorEventNeverCommitsOrRetriesPartialOutput() async {
    let session = reply("""
    data: {"choices":[{"delta":{"content":"partial"}}]}
    data: {"error":{"message":"broken stream"}}
    """)
    var deltas: [String] = []
    do {
      _ = try await client(session: session).stream(messages: messages) { deltas.append($0) }
      XCTFail("Stream should fail")
    } catch {
      XCTAssertEqual(error as? RemoteOCRError, .invalidResponse)
    }
    XCTAssertEqual(deltas, ["partial"])
    XCTAssertEqual(session.requests.count, 1)
  }

  func testURLSessionDeliversFirstTokenBeforeEOFAndCancelsOnDismiss() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [OpenStreamFixture.self]
    configuration.timeoutIntervalForResource = 4
    let session = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel() }
    let api = client(session: session)
    var deltas: [String] = []
    let task = Task {
      try await api.stream(messages: messages) { piece in
        deltas.append(piece)
        withUnsafeCurrentTask { $0?.cancel() }
      }
    }
    do {
      _ = try await task.value
      XCTFail("Expected cancellation while the response was still open")
    } catch is CancellationError {
      XCTAssertEqual(deltas, ["早"])
    }
  }
}

/// Sends a split UTF-8 sequence and deliberately never finishes the HTTP response.
private final class OpenStreamFixture: URLProtocol {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}
  override func startLoading() {
    let response = HTTPURLResponse(
      url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
      headerFields: ["Content-Type": "text/event-stream"]
    )!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    let bytes = Data((#"data: {"choices":[{"delta":{"content":"早"}}]}"# + "\n\n").utf8)
    let split = bytes.firstIndex(of: 0xE6)! + 1
    client?.urlProtocol(self, didLoad: bytes.prefix(split))
    client?.urlProtocol(self, didLoad: bytes.suffix(from: split))
  }
}
