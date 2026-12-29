//
//  TranslationBlockStream.swift
//  Rockshot
//

import Foundation

/// Reads the model's {"items":[...]} or bare array one item at a time. Only the
/// current item needs reparsing when the model extends a paragraph by a token.
/// The full response is still validated by RemoteBlockTranslator.parse.
struct TranslationBlockStream {
  private enum Phase { case prefix, items, finished }
  private var phase: Phase = .prefix
  private var buffer = ""
  private var depth = 0
  private var quoted = false
  private var escaped = false
  private var previewingText = false
  private var seen = Set<Int>()
  private(set) var texts: [String?]

  init(count: Int) {
    texts = Array(repeating: nil, count: count)
  }

  /// Returns true only when there is a change worth painting.
  mutating func append(_ delta: String) -> Bool {
    let previous = texts
    for scalar in delta.unicodeScalars {
      switch phase {
      case .prefix:
        // Ignore prose and Markdown fences. Do not show objects from an
        // unrelated array (for instance a model's list of alternatives).
        if scalar == "[" {
          phase = buffer.isEmpty || buffer == #"{"items":"# ? .items : .finished
          buffer.removeAll()
        } else if scalar == "{" || !buffer.isEmpty && !scalar.properties.isWhitespace {
          buffer.unicodeScalars.append(scalar)
        }
      case .items:
        consume(scalar)
      case .finished:
        break
      }
    }

    // Closing the current text temporarily lets Foundation handle escaped
    // quotes, line breaks and Unicode. An unfinished escape just waits.
    if previewingText, !escaped, let item = decode(buffer + "\"}") {
      texts[item.id] = seen.contains(item.id) ? nil : item.text
    }
    return previous != texts
  }

  private mutating func consume(_ scalar: Unicode.Scalar) {
    if depth > 0 || scalar == "{" || scalar == "[" {
      buffer.unicodeScalars.append(scalar)
    }
    if quoted {
      if escaped {
        escaped = false
      } else if scalar == "\\" {
        escaped = true
      } else if scalar == "\"" {
        quoted = false
        previewingText = false
      }
      return
    }
    switch scalar {
    case "\"":
      quoted = true
      // Only start previewing if the ID already exists and this string is
      // the text field. A partial string ID such as "1" could become "10".
      previewingText = depth == 1 && decode(buffer + "\"}") != nil
    case "{", "[":
      depth += 1
    case "}", "]":
      guard depth > 0 else {
        phase = .finished
        return
      }
      depth -= 1
      if depth == 0 {
        if let item = decode(buffer) {
          texts[item.id] = seen.insert(item.id).inserted ? item.text : nil
        }
        buffer.removeAll(keepingCapacity: true)
      }
    default:
      break
    }
  }

  private func decode(_ json: String) -> (id: Int, text: String?)? {
    guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) else { return nil }
    return RemoteBlockTranslator.decodedItem(object, count: texts.count)
  }
}
