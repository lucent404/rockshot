//
//  BlockTranslator.swift
//  Rockshot
//
//  Translates many independent text blocks at once and keeps each result tied to
//  its block for both image translation and Annotate Auto Translate.
//

import Foundation
import Translation

/// One translated block; nil text means the engine returned nothing for it.
struct BlockTranslationOutput: Equatable {
  let texts: [String?]
  let sourceLanguageIdentifier: String?
}

@available(macOS 15.0, *)
enum AppleBlockTranslator {
  /// One batch for all blocks; `clientIdentifier` is the block index.
  static func run(_ blocks: [String], session: TranslationSession) async throws -> BlockTranslationOutput {
    guard !blocks.isEmpty else {
      return BlockTranslationOutput(texts: [], sourceLanguageIdentifier: nil)
    }

    let requests = blocks.enumerated().map { offset, text in
      TranslationSession.Request(sourceText: text, clientIdentifier: String(offset))
    }
    let responses = try await session.translations(from: requests)

    var texts = [String?](repeating: nil, count: blocks.count)
    for response in responses {
      guard let identifier = response.clientIdentifier, let offset = Int(identifier),
            texts.indices.contains(offset) else { continue }
      let translated = response.targetText.trimmingCharacters(in: .whitespacesAndNewlines)
      texts[offset] = translated.isEmpty ? nil : translated
    }

    return BlockTranslationOutput(
      texts: texts,
      sourceLanguageIdentifier: responses.first.map { $0.sourceLanguage.minimalIdentifier }
    )
  }
}

/// Translates blocks through a remote engine (custom endpoint or agent CLI) with a
/// JSON array in and out, so every result maps back to its block by id.
struct RemoteBlockTranslator {
  static let maxBlocksPerRequest = 40
  /// Each CLI run pays a start-up cost of seconds, so it takes bigger batches.
  static let maxBlocksPerCLIRequest = 120

  /// Characters per CLI run: OpenCode takes the prompt on argv (ARG_MAX ≈ 1 MB).
  static let maxCharactersPerCLIRequest = 60_000

  private let completer: TranslationPromptCompleter
  private let directEngine: RemoteTranslationEngine?
  private let blocksPerRequest: Int
  private var charactersPerRequest = Int.max

  init(
    model: CustomOCRModel,
    keychainStore: OCRKeychainStoring = OCRKeychainStore(),
    session: URLSessionProtocol = URLSession.shared,
    timeout: TimeInterval = 90
  ) {
    completer = .endpoint(model, keychainStore: keychainStore, session: session, timeout: timeout)
    directEngine = nil
    blocksPerRequest = Self.maxBlocksPerRequest
  }

  init(engine: RemoteTranslationEngine) {
    completer = .engine(engine, endpointTimeout: 90)
    directEngine = engine
    if case .agentCLI = engine {
      blocksPerRequest = Self.maxBlocksPerCLIRequest
      charactersPerRequest = Self.maxCharactersPerCLIRequest
    } else {
      blocksPerRequest = Self.maxBlocksPerRequest
    }
  }

  /// When a screenshot requests previews, report snapshots indexed like the input,
  /// including any finished chunks. Only the validated final response is cacheable.
  func translate(
    _ blocks: [String],
    to target: TranslationLanguage,
    onProgress: (@MainActor ([String?]) -> Void)? = nil
  ) async throws -> BlockTranslationOutput {
    try Task.checkCancellation()
    if directEngine == .freeGoogle {
      let translated = try await FreeWebTranslator.translateLines(blocks, targetLanguage: target.identifier)
      try Task.checkCancellation()
      let mapped: [String?] = translated.map { line in
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
      }
      return BlockTranslationOutput(texts: mapped, sourceLanguageIdentifier: nil)
    }
    var texts = [String?](repeating: nil, count: blocks.count)
    var firstError: Error?
    var translatedAny = false

    for range in Self.chunks(blocks, maxCount: blocksPerRequest, maxCharacters: charactersPerRequest) {
      try Task.checkCancellation()
      let chunk = Array(blocks[range])
      let prompt = Self.prompt(blocks: chunk, target: target)
      var preview: [String?]?
      do {
        let content: String
        if let onProgress, let stream = completer.stream {
          var reader = TranslationBlockStream(count: chunk.count)
          let completed = texts
          content = try await stream(prompt) { delta in
            guard !Task.isCancelled, reader.append(delta) else { return }
            var snapshot = completed
            snapshot.replaceSubrange(range, with: reader.texts)
            preview = snapshot
            onProgress(snapshot)
          }
        } else {
          content = try await completer.complete(prompt)
        }
        try Task.checkCancellation()
        let parsed = Self.parse(content, count: chunk.count)
        texts.replaceSubrange(range, with: parsed)
        if parsed.contains(where: { $0 != nil }) { translatedAny = true }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        try Task.checkCancellation()
        firstError = firstError ?? error
      }
      // Discard previews on transport failures, malformed JSON or conflicting IDs.
      if preview != texts, preview != nil || range.upperBound < blocks.count {
        onProgress?(texts)
      }
    }

    try Task.checkCancellation()
    if !translatedAny, let firstError {
      throw firstError
    }
    return BlockTranslationOutput(texts: texts, sourceLanguageIdentifier: nil)
  }

  /// Consecutive ranges of at most `maxCount` blocks and (past the first block) `maxCharacters`.
  static func chunks(_ blocks: [String], maxCount: Int, maxCharacters: Int) -> [Range<Int>] {
    var ranges: [Range<Int>] = []
    var start = 0
    var characters = 0
    for (index, block) in blocks.enumerated() {
      let count = index - start
      if count > 0, count >= maxCount || characters + block.count > maxCharacters {
        ranges.append(start..<index)
        start = index
        characters = 0
      }
      characters += block.count
    }
    if start < blocks.count { ranges.append(start..<blocks.count) }
    return ranges
  }

  static func prompt(blocks: [String], target: TranslationLanguage) -> String {
    let items = blocks.enumerated().map { ["id": $0.offset, "text": $0.element] as [String: Any] }
    let json = (try? JSONSerialization.data(withJSONObject: ["items": items], options: [.sortedKeys]))
      .flatMap { String(data: $0, encoding: .utf8) } ?? "{\"items\":[]}"
    return """
    Translate each item's "text" into \(target.englishName) (\(target.identifier)). \
    The items are separate pieces of text from one screenshot (labels, buttons, paragraphs). \
    Keep each item's line breaks. Keep numbers, URLs, code, product names and placeholders unchanged. \
    Reply with JSON only, using the same ids. Put "id" before "text" in each item, exactly as shown: \
    {"items":[{"id":0,"text":"..."}]}

    \(json)
    """
  }

  /// Reads `{"items":[{"id":..,"text":..}]}` (or a bare array), tolerating code fences
  /// and text around the JSON. Ids outside `0..<count` are ignored.
  static func parse(_ content: String, count: Int) -> [String?] {
    var texts = [String?](repeating: nil, count: count)
    guard let data = extractJSON(from: content).data(using: .utf8),
          let object = try? JSONSerialization.jsonObject(with: data) else { return texts }

    let items: [Any]
    if let dictionary = object as? [String: Any], let array = dictionary["items"] as? [Any] {
      items = array
    } else if let array = object as? [Any] {
      items = array
    } else {
      return texts
    }

    var seen = Set<Int>()
    for item in items {
      guard let (id, text) = decodedItem(item, count: count) else { continue }
      guard seen.insert(id).inserted else {
        // Conflicting IDs have no reliable destination. Keep the source visible.
        texts[id] = nil
        continue
      }
      texts[id] = text
    }
    return texts
  }

  static func decodedItem(_ object: Any, count: Int) -> (id: Int, text: String?)? {
    guard let item = object as? [String: Any], let text = item["text"] as? String else { return nil }
    let id = (item["id"] as? Int) ?? (item["id"] as? String).flatMap(Int.init)
    guard let id, (0..<count).contains(id) else { return nil }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return (id, trimmed.isEmpty ? nil : trimmed)
  }

  private static func extractJSON(from content: String) -> String {
    let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
    let openers: [Character] = ["{", "["]
    guard let start = trimmed.firstIndex(where: { openers.contains($0) }) else { return trimmed }
    let closer: Character = trimmed[start] == "{" ? "}" : "]"
    guard let end = trimmed.lastIndex(of: closer), end > start else { return trimmed }
    return String(trimmed[start...end])
  }
}
