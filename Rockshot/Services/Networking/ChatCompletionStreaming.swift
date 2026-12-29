//
//  ChatCompletionStreaming.swift
//  Rockshot
//
//  Streaming text-only counterpart of OpenAICompatibleChatClient.complete.
//  Tools, thinking blocks and event metadata never reach the translation UI.
//

import Foundation

extension OpenAICompatibleChatClient {
  /// Delivers only the new text in each event, returning the full answer at EOF.
  @MainActor
  func stream(
    messages: [ChatCompletionMessage],
    onDelta: @escaping @MainActor (String) -> Void
  ) async throws -> String {
    try Task.checkCancellation()
    let body = try completionBody(messages: messages)
    let key = keychainStore.readKey(for: model.id)
    let request: URLRequest
    let usesOAuth = AIProviderOAuthService.isEncodedCredentials(key)
    if usesOAuth, let key {
      request = try await OpenAIResponsesOAuthAdapter.makeResponsesRequest(
        body, storedCredentials: key, model: model, keychainStore: keychainStore, session: session, timeout: timeout
      )
    } else {
      var post = try postRequest(jsonBody: body, explicitKey: key)
      if post.url?.lastPathComponent == "responses" {
        post.httpBody = try OpenAIResponsesOAuthAdapter.convertOpenAIChatBodyToResponsesData(
          body, fallbackModel: model.modelIdentifier
        )
      } else {
        guard var payload = try JSONSerialization.jsonObject(with: body) as? [String: Any] else {
          throw RemoteOCRError.invalidResponse
        }
        payload["stream"] = true
        post.httpBody = try JSONSerialization.data(withJSONObject: payload)
      }
      post.setValue("text/event-stream", forHTTPHeaderField: "Accept")
      request = post
    }

    do {
      try Task.checkCancellation()
      return try await readStream(request, onDelta: onDelta)
    } catch RemoteOCRError.httpStatus(let code, let detail)
              where !usesOAuth && ChatTextStream.unsupported(status: code, detail: detail) {
      // Retry once only if the provider rejected streaming before any output.
      try Task.checkCancellation()
      let answer = try await complete(messages: messages)
      try Task.checkCancellation()
      onDelta(answer)
      return answer
    } catch let error as URLError {
      if error.code == .cancelled || Task.isCancelled { throw CancellationError() }
      throw RemoteOCRError.unreachable(error)
    }
  }

  @MainActor
  private func readStream(_ request: URLRequest, onDelta: @MainActor (String) -> Void) async throws -> String {
    var stream = ChatTextStream()
    if let urlSession = session as? URLSession {
      let (bytes, response) = try await urlSession.bytes(for: request)
      defer { bytes.task.cancel() }
      guard let http = response as? HTTPURLResponse else { throw RemoteOCRError.invalidResponse }
      if [401, 403].contains(http.statusCode) { throw RemoteOCRError.unauthorized }
      if !(200...299).contains(http.statusCode) {
        var preview = Data()
        for try await byte in bytes.prefix(512) { preview.append(byte) }
        throw ChatTextStream.failure(http.statusCode, preview)
      }

      for try await line in bytes.lines {
        try Task.checkCancellation()
        if try stream.consume(line, onDelta: onDelta) { break }
      }
    } else {
      // Injected data-only transports run through exactly the same event decoder.
      let (data, response) = try await session.data(for: request)
      guard let http = response as? HTTPURLResponse else { throw RemoteOCRError.invalidResponse }
      guard (200...299).contains(http.statusCode) else { throw ChatTextStream.failure(http.statusCode, data) }
      for line in String(decoding: data, as: UTF8.self).components(separatedBy: .newlines) {
        try Task.checkCancellation()
        if try stream.consume(line, onDelta: onDelta) { break }
      }
    }
    try Task.checkCancellation()
    return try stream.finish(onDelta: onDelta)
  }
}

@MainActor
private struct ChatTextStream {
  private var text = ""
  private var bufferedJSON = ""
  private var completedText = ""

  static func unsupported(status: Int, detail: String) -> Bool {
    if status == 406 { return true }
    return [400, 415, 422, 501].contains(status) && detail.range(of: #"\bstream(?:ing)?\b"#, options: [.regularExpression, .caseInsensitive]) != nil
  }

  static func failure(_ status: Int, _ data: Data) -> RemoteOCRError {
    if status == 401 || status == 403 { return .unauthorized }
    return .httpStatus(status, String(decoding: data.prefix(512), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
  }

  /// Returns true once the server signals that it is finished.
  mutating func consume(_ raw: String, onDelta: @MainActor (String) -> Void) throws -> Bool {
    let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !line.isEmpty else { return false }
    guard line.hasPrefix("data:") else {
      // Some gateways ignore the stream flag and return a normal (possibly pretty-printed) object.
      if !bufferedJSON.isEmpty || line.first == "{" { bufferedJSON += line }
      return false
    }
    let value = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
    guard !value.isEmpty else { return false }
    if value == "[DONE]" { return true }
    guard let event = try? JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any] else {
      throw RemoteOCRError.invalidResponse
    }
    if let error = event["error"], !(error is NSNull) { throw RemoteOCRError.invalidResponse }

    let piece: String?
    switch event["type"] as? String {
    case "response.failed", "response.incomplete", "error":
      throw RemoteOCRError.invalidResponse
    case "response.output_text.delta":
      piece = event["delta"] as? String
    case "response.output_text.done", "response.content_part.done", "response.output_item.done", "response.completed":
      if let response = event["response"] as? [String: Any], response["status"] as? String == "failed" {
        throw RemoteOCRError.invalidResponse
      }
      if text.isEmpty, completedText.isEmpty {
        switch OpenAIResponsesOAuthAdapter.parseResponsesStream(line) {
        case .success(let output): completedText = output.text
        case .failure: throw RemoteOCRError.invalidResponse
        }
      }
      return event["type"] as? String == "response.completed"
    case "content_block_start":
      let block = event["content_block"] as? [String: Any]
      piece = block?["type"] as? String == "text" ? block?["text"] as? String : nil
    case "content_block_delta":
      let delta = event["delta"] as? [String: Any]
      piece = delta?["type"] as? String == "text_delta" ? delta?["text"] as? String : nil
    case "message_stop":
      return true
    default:
      let choices = event["choices"] as? [[String: Any]]
      let first = choices?.first { ($0["index"] as? Int ?? 0) == 0 }
      let delta = first?["delta"] as? [String: Any]
      if text.isEmpty, let message = first?["message"] as? [String: Any], let content = message["content"] as? String {
        completedText = content
      }
      if let parts = delta?["content"] as? [[String: Any]] {
        piece = parts.compactMap { $0["text"] as? String }.joined()
      } else {
        piece = delta?["content"] as? String
      }
    }
    if let piece, !piece.isEmpty {
      text += piece
      onDelta(piece)
      try Task.checkCancellation()
    }
    return false
  }

  func finish(onDelta: @MainActor (String) -> Void) throws -> String {
    if !text.isEmpty { return text }
    var answer = completedText
    if answer.isEmpty, !bufferedJSON.isEmpty {
      if let decoded = try? OpenAICompatibleChatClient.decodeCompletion(Data(bufferedJSON.utf8)) {
        answer = decoded
      } else if case .success(let output) = OpenAIResponsesOAuthAdapter.parseResponsesStream(bufferedJSON) {
        answer = output.text
      }
    }
    guard !answer.isEmpty else { throw RemoteOCRError.invalidResponse }
    onDelta(answer)
    return answer
  }
}
