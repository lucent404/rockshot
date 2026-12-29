//
//  TencentCOSConfiguration.swift
//  Rockshot
//
//  Non-sensitive settings and naming rules for automatic COS uploads.
//

import CryptoKit
import Foundation

nonisolated struct TencentCOSConfiguration: Codable, Equatable, Sendable {
  enum Clipboard: String, Codable, Sendable {
    case url, markdown, keepImage
  }

  var isEnabled = false
  var bucket = ""
  var region = "ap-guangzhou"
  var publicBaseURL = ""
  var prefix = ""
  var organizeByDate = true
  var filenameTemplate = "{filename}-{shortid}"
  var linkSuffix = ""
  var clipboard: Clipboard = .url

  func validate() throws {
    let key = try objectKey(filename: "Rockshot.png", data: Data())
    _ = try publicURL(for: key)
  }

  /// Build the raw key. The client encodes each path segment once, after signing.
  func objectKey(
    filename: String,
    data: Data,
    date: Date = Date(),
    shortID: String = String(UUID().uuidString.prefix(8)).lowercased()
  ) throws -> String {
    try objectKey(filename: filename, date: date, shortID: shortID) {
      Data(Insecure.MD5.hash(data: data))
    }
  }

  /// For file uploads, reuse the raw digest computed while reading the file in chunks.
  func objectKey(
    filename: String,
    md5: Data,
    date: Date = Date(),
    shortID: String = String(UUID().uuidString.prefix(8)).lowercased()
  ) throws -> String {
    guard md5.count == Insecure.MD5.Digest.byteCount else { throw ValidationError.name }
    return try objectKey(filename: filename, date: date, shortID: shortID) { md5 }
  }

  private func objectKey(filename: String, date: Date, shortID: String, digest: () -> Data) throws -> String {
    let template = filenameTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !filename.contains("/"), TencentCOSClient.isValidKey(filename), !template.contains("/")
    else { throw ValidationError.name }

    let (basename, suffix) = Self.splitFilename(filename)
    var stem = ""
    var md5: String?
    for segment in CustomUploaderTemplate.parse(template) {
      switch segment {
      case .literal(let text):
        guard !text.contains("{"), !text.contains("}") else { throw ValidationError.name }
        stem += text
      case .token("filename", nil):
        stem += basename
      case .token("shortid", nil):
        stem += shortID
      case .token("timestamp", nil):
        stem += String(Int64(date.timeIntervalSince1970))
      case .token("md5", nil):
        let hex = md5 ?? digest().map { String(format: "%02x", $0) }.joined()
        md5 = hex
        stem += hex
      default:
        throw ValidationError.name
      }
    }
    guard !stem.isEmpty, stem != ".", stem != "..", !stem.contains("/") else { throw ValidationError.name }
    let directory = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
      .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    var parts = directory.isEmpty ? [] : [directory]
    if organizeByDate {
      var calendar = Calendar(identifier: .gregorian)
      calendar.timeZone = .current
      parts.append(String(
        format: "%04d/%02d/%02d",
        calendar.component(.year, from: date), calendar.component(.month, from: date), calendar.component(.day, from: date)
      ))
    }
    parts.append(stem + suffix)
    let key = parts.joined(separator: "/")
    guard TencentCOSClient.isValidKey(key) else { throw ValidationError.name }
    return key
  }

  /// Keep the original separator and case. A leading dot alone is part of the basename.
  private static func splitFilename(_ filename: String) -> (String, String) {
    guard var dot = filename.lastIndex(of: "."), dot != filename.startIndex, !filename.hasSuffix(".")
    else { return (filename, "") }
    // A compression suffix wraps the file format, e.g. backup.tar.gz or export.sql.xz.
    let ext = filename[filename.index(after: dot)...].lowercased()
    if let previous = filename[..<dot].lastIndex(of: "."), previous != filename.startIndex,
      ["gz", "bz2", "xz", "zst", "lz", "lz4", "lzma", "br", "z"].contains(ext)
        || filename[previous...].lowercased() == ".d.ts" {
      dot = previous
    }
    return (String(filename[..<dot]), String(filename[dot...]))
  }

  func publicURL(for objectKey: String) throws -> URL {
    guard TencentCOSClient.isValidKey(objectKey) else { throw ValidationError.name }
    guard region.wholeMatch(of: #/[a-z]+(-[a-z0-9]+)+/#) != nil,
      let endpoint = try? TencentCOSClient.objectURL(bucket: bucket, region: region, objectKey: objectKey)
    else { throw ValidationError.storage }

    var url = endpoint
    let base = publicBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
    if !base.isEmpty {
      let address = base.contains("://") ? base : "https://" + base
      guard var components = URLComponents(string: address),
        let scheme = components.scheme?.lowercased(), ["https", "http"].contains(scheme),
        let host = components.host, host.contains("."),
        host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
          $0.wholeMatch(of: #/[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?/#) != nil
        }),
        (1...65535).contains(components.port ?? 443),
        components.user == nil, components.password == nil,
        components.query == nil, components.fragment == nil,
        !components.percentEncodedPath.lowercased().contains("%2f"),
        !components.path.contains("\\"), !Self.hasRelativeSegments(components.path)
      else { throw ValidationError.domain }
      while components.percentEncodedPath.hasSuffix("/") { components.percentEncodedPath.removeLast() }
      components.percentEncodedPath += endpoint.path(percentEncoded: true)
      guard let publicURL = components.url else { throw ValidationError.domain }
      url = publicURL
    }

    guard !linkSuffix.isEmpty else { return url }
    guard linkSuffix.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
      let decoded = linkSuffix.removingPercentEncoding, !decoded.contains("\\"),
      !Self.hasRelativeSegments(decoded), let result = URL(string: url.absoluteString + linkSuffix)
    else { throw ValidationError.suffix }
    return result
  }

  private static func hasRelativeSegments(_ path: String) -> Bool {
    path.split(separator: "/").contains { $0 == "." || $0 == ".." }
  }

  private enum ValidationError: LocalizedError {
    case storage, name, domain, suffix

    var errorDescription: String? {
      switch self {
      case .storage:
        L10n.string(
          "cloud-settings.cos-invalid-storage",
          defaultValue: "Enter a bucket name including the APPID and a valid region.",
          comment: "Invalid Tencent COS bucket or region"
        )
      case .name:
        L10n.string(
          "cloud-settings.cos-invalid-name",
          defaultValue: "Check the folder and filename template. Use supported variables and avoid empty or relative paths.",
          comment: "Invalid Tencent COS folder or filename"
        )
      case .domain:
        L10n.string(
          "cloud-settings.cos-invalid-domain",
          defaultValue: "Enter a domain or an HTTP(S) address without credentials, query parameters or a fragment.",
          comment: "Invalid Tencent COS public base URL"
        )
      case .suffix:
        L10n.string(
          "cloud-settings.cos-invalid-suffix",
          defaultValue: "The link suffix cannot contain whitespace or relative paths.",
          comment: "Invalid Tencent COS link suffix"
        )
      }
    }
  }
}
