//
//  TencentCOSClient.swift
//  Rockshot
//
//  Tencent COS XML API, single PUT. Custom domains are for share links only.
//

import CryptoKit
import Foundation

nonisolated struct TencentCOSClient: Sendable {
  typealias ProgressHandler = @Sendable (Double) -> Void

  // Larger objects require multipart upload. https://cloud.tencent.com/document/product/436/7749
  private static let maxPUTSize: Int64 = 5 * 1024 * 1024 * 1024
  private let sessionConfiguration: URLSessionConfiguration

  init(sessionConfiguration: URLSessionConfiguration = .ephemeral) {
    self.sessionConfiguration = sessionConfiguration
  }

  private static let unreserved = CharacterSet(
    charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
  )

  static func isValidKey(_ objectKey: String) -> Bool {
    guard (1...850).contains(objectKey.utf8.count), !objectKey.contains("\\"),
      objectKey.utf8.allSatisfy({ $0 >= 32 && $0 != 127 }),
      objectKey.firstMatch(of: #/%0[aAdD]/#) == nil
    else { return false }
    return objectKey.split(separator: "/", omittingEmptySubsequences: false)
      .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
  }

  /// Accept a raw key. Encode its path exactly once, keeping directory separators.
  static func objectURL(bucket: String, region: String, objectKey: String) throws -> URL {
    guard bucket.utf8.count <= 63, region.utf8.count <= 63,
      bucket.wholeMatch(of: #/[a-z0-9][a-z0-9-]*-[0-9]+/#) != nil,
      region.wholeMatch(of: #/[a-z0-9][a-z0-9-]*/#) != nil, !region.hasSuffix("-")
    else { throw CloudError.signingFailed(L10n.CloudOperation.bucketValidationFailed) }

    guard isValidKey(objectKey),
      let path = objectKey.addingPercentEncoding(withAllowedCharacters: unreserved.union(.init(charactersIn: "/"))),
      let url = URL(string: "https://\(bucket).cos.\(region).myqcloud.com/\(path)")
    else { throw CloudError.signingFailed(L10n.CloudOperation.invalidRequestURLOrMethod) }
    return url
  }

  @concurrent
  func upload(
    data: Data, contentType: String, objectKey: String, bucket: String, region: String,
    secretID: String, secretKey: String, sessionToken: String = "", progress: ProgressHandler? = nil
  ) async throws {
    try Task.checkCancellation()
    try Self.validateSize(Int64(data.count))
    let request = try Self.makeRequest(
      md5: Data(Insecure.MD5.hash(data: data)), contentType: contentType, objectKey: objectKey,
      bucket: bucket, region: region,
      secretID: secretID, secretKey: secretKey, sessionToken: sessionToken, date: Date()
    )
    try await send(request, source: .data(data), progress: progress)
  }

  /// Hash once for both the name template and Content-MD5. Keep large files on disk.
  static func fileMD5(at url: URL) throws -> Data {
    try Task.checkCancellation()
    let size = try checkedFileSize(at: url)
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    var hasher = Insecure.MD5()
    var bytesRead: Int64 = 0
    while true {
      try Task.checkCancellation()
      guard let chunk = try autoreleasepool(invoking: { try file.read(upToCount: 1024 * 1024) }),
        !chunk.isEmpty
      else { break }
      bytesRead += Int64(chunk.count)
      try validateSize(bytesRead)
      hasher.update(data: chunk)
    }
    guard bytesRead == size else { throw CocoaError(.fileReadCorruptFile) }
    return Data(hasher.finalize())
  }

  private static func validateSize(_ size: Int64) throws {
    guard size <= maxPUTSize else { throw CloudError.fileTooLarge(provider: "COS", limitBytes: maxPUTSize) }
  }

  private static func checkedFileSize(at url: URL) throws -> Int64 {
    guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    guard attributes[.type] as? FileAttributeType == .typeRegular,
      let size = (attributes[.size] as? NSNumber)?.int64Value
    else { throw CocoaError(.fileReadUnsupportedScheme) }
    try validateSize(size)
    return size
  }

  @concurrent
  func upload(
    fileURL: URL, md5: Data, contentType: String, objectKey: String, bucket: String, region: String,
    secretID: String, secretKey: String, sessionToken: String = "", progress: ProgressHandler? = nil
  ) async throws {
    try Task.checkCancellation()
    // The file may have been replaced or resized since the digest was computed.
    _ = try Self.checkedFileSize(at: fileURL)
    let request = try Self.makeRequest(
      md5: md5, contentType: contentType, objectKey: objectKey, bucket: bucket, region: region,
      secretID: secretID, secretKey: secretKey, sessionToken: sessionToken, date: Date()
    )
    try await send(request, source: .file(fileURL), progress: progress)
  }

  private enum UploadSource: Sendable {
    case data(Data)
    case file(URL)
  }

  private func send(_ request: URLRequest, source: UploadSource, progress: ProgressHandler?) async throws {
    try Task.checkCancellation()
    let session = URLSession(configuration: sessionConfiguration)
    defer { session.finishTasksAndInvalidate() }

    let delegate = UploadDelegate(progress: progress)
    progress?(0)
    let body: Data
    let response: URLResponse
    do {
      switch source {
      case .data(let data):
        (body, response) = try await session.upload(for: request, from: data, delegate: delegate)
      case .file(let url):
        (body, response) = try await session.upload(for: request, fromFile: url, delegate: delegate)
      }
    } catch {
      try Task.checkCancellation()
      // Discard the underlying request, URL and any echoed credentials.
      throw CloudError.networkError(URLError((error as? URLError)?.code ?? .unknown))
    }
    guard let http = response as? HTTPURLResponse else { throw CloudError.invalidResponse }
    guard http.statusCode == 200 else {
      throw CloudError.uploadFailed(
        statusCode: http.statusCode, message: HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
      )
    }
    // PUT Object succeeds with an empty body. Reject XML errors even under HTTP 200.
    guard body.isEmpty else { throw CloudError.invalidResponse }
    progress?(1)
  }

  // COS V5: https://cloud.tencent.com/document/product/436/7778
  static func makeRequest(
    md5: Data, contentType: String, objectKey: String, bucket: String, region: String,
    secretID: String, secretKey: String, sessionToken: String, date: Date
  ) throws -> URLRequest {
    let url = try objectURL(bucket: bucket, region: region, objectKey: objectKey)
    guard md5.count == Insecure.MD5.Digest.byteCount else { throw CloudError.invalidResponse }
    try TencentCOSCredentials(secretID: secretID, secretKey: secretKey, sessionToken: sessionToken).validate()
    guard let host = url.host, !contentType.isEmpty, contentType.utf8.allSatisfy({ (33...126).contains($0) })
    else { throw CloudError.signingFailed(L10n.CloudOperation.invalidRequestURLOrMethod) }

    var headers = [
      "content-md5": md5.base64EncodedString(),
      "content-type": contentType,
      "host": host,
      "x-cos-forbid-overwrite": "true",
    ]
    if !sessionToken.isEmpty { headers["x-cos-security-token"] = sessionToken }

    var request = URLRequest(url: url)
    request.httpMethod = "PUT"
    var canonicalHeaders: [String] = []
    let names = headers.keys.sorted()
    for name in names {
      guard let value = headers[name], let encoded = value.addingPercentEncoding(withAllowedCharacters: unreserved)
      else { throw CloudError.invalidCredentials }
      request.setValue(value, forHTTPHeaderField: name)
      canonicalHeaders.append("\(name)=\(encoded)")
    }

    // Sign the decoded path with an empty query line. COS takes the first
    // HMAC as lowercase hex text for the second HMAC key.
    let now = Int(date.timeIntervalSince1970)
    let keyTime = "\(now - 60);\(now + 300)"
    let httpString = "put\n/\(objectKey)\n\n\(canonicalHeaders.joined(separator: "&"))\n"
    let digest = hex(Insecure.SHA1.hash(data: Data(httpString.utf8)))
    let signKey = hmac(key: secretKey, message: keyTime)
    let signature = hmac(key: signKey, message: "sha1\n\(keyTime)\n\(digest)\n")
    let authorization = "q-sign-algorithm=sha1&q-ak=\(secretID)&q-sign-time=\(keyTime)&q-key-time=\(keyTime)"
      + "&q-header-list=\(names.joined(separator: ";"))&q-url-param-list=&q-signature=\(signature)"
    request.setValue(authorization, forHTTPHeaderField: "Authorization")
    return request
  }

  private static func hmac(key: String, message: String) -> String {
    let key = SymmetricKey(data: Data(key.utf8))
    return hex(HMAC<Insecure.SHA1>.authenticationCode(for: Data(message.utf8), using: key))
  }

  private static func hex(_ bytes: some Sequence<UInt8>) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
  }

  private final class UploadDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    private let progress: ProgressHandler?

    init(progress: ProgressHandler?) {
      self.progress = progress
    }

    func urlSession(
      _: URLSession, task _: URLSessionTask, didSendBodyData _: Int64,
      totalBytesSent: Int64, totalBytesExpectedToSend: Int64
    ) {
      guard totalBytesExpectedToSend > 0 else { return }
      // Reserve completion for the server's successful PUT response.
      progress?(min(0.99, max(0, Double(totalBytesSent) / Double(totalBytesExpectedToSend))))
    }

    func urlSession(
      _: URLSession,
      task _: URLSessionTask,
      willPerformHTTPRedirection _: HTTPURLResponse,
      newRequest _: URLRequest,
      completionHandler: @escaping (URLRequest?) -> Void
    ) {
      completionHandler(nil)
    }
  }
}
