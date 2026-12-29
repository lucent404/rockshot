//
//  TencentCOSClientTests.swift
//  RockshotTests
//

import CryptoKit
import Foundation
import XCTest
import os.lock
@testable import Rockshot

final class TencentCOSClientTests: XCTestCase {
  private let bucket = "examplebucket-1250000000"
  private let region = "ap-beijing"
  private let key = "2026/12/28/旅行 照片(1)+#100%?.png"
  private let host = "examplebucket-1250000000.cos.ap-beijing.myqcloud.com"

  func testSignsRawKeyAndSendsPercentEncodedPath() throws {
    // Independent test vectors computed using Python hmac, hashlib and urllib.parse.quote.
    let request = try makeRequest()
    XCTAssertEqual(request.httpMethod, "PUT")
    XCTAssertEqual(
      request.url?.absoluteString,
      "https://\(host)/2026/12/28/%E6%97%85%E8%A1%8C%20%E7%85%A7%E7%89%87%281%29%2B%23100%25%3F.png"
    )
    XCTAssertEqual(request.value(forHTTPHeaderField: "Host"), host)
    XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "image/png")
    XCTAssertEqual(request.value(forHTTPHeaderField: "Content-MD5"), "mQ/fVh815F3k6TAUm8m0eg==")
    XCTAssertEqual(request.value(forHTTPHeaderField: "x-cos-forbid-overwrite"), "true")
    XCTAssertNil(request.value(forHTTPHeaderField: "x-cos-acl"))
    XCTAssertNil(request.value(forHTTPHeaderField: "x-cos-security-token"))
    XCTAssertEqual(
      request.value(forHTTPHeaderField: "Authorization"),
      "q-sign-algorithm=sha1&q-ak=testID&q-sign-time=1699999940;1700000300&q-key-time=1699999940;1700000300"
        + "&q-header-list=content-md5;content-type;host;x-cos-forbid-overwrite&q-url-param-list="
        + "&q-signature=d627e0ef4181055685d8517ab0630c1fa4aeb27f"
    )
  }

  func testTemporaryTokenIsSignedAndOnlySentAsHeader() throws {
    let token = "sample-token+/="
    let request = try makeRequest(sessionToken: token)
    XCTAssertEqual(request.value(forHTTPHeaderField: "x-cos-security-token"), token)
    XCTAssertNil(request.url?.query)
    let auth = try XCTUnwrap(request.value(forHTTPHeaderField: "Authorization"))
    XCTAssertTrue(auth.contains(";x-cos-security-token&"))
    XCTAssertTrue(auth.hasSuffix("q-signature=f8a0c45f0ca0aedfaa28e039d19399833bf17807"))
    XCTAssertFalse(auth.contains(token))
    XCTAssertFalse(auth.contains("testSecret"))
  }

  func testRejectsUnsafeHostsHeadersAndPaths() {
    for invalid in ["", "name", "n-123.example", "n@x-123", "n/xyz-123", "n-123\n"] {
      XCTAssertThrowsError(try TencentCOSClient.objectURL(bucket: invalid, region: region, objectKey: key))
    }
    for invalid in ["", "bad#host", "bad.example", "ap-x:8080", "ap-x/", "ap-x?"] {
      XCTAssertThrowsError(try TencentCOSClient.objectURL(bucket: bucket, region: invalid, objectKey: key))
    }
    for invalid in ["", "/a", "a//b", "a/../b", "a/./b", "a\\b", "a\nb", "a%0Ab", "a%0db"] {
      XCTAssertThrowsError(try TencentCOSClient.objectURL(bucket: bucket, region: region, objectKey: invalid))
    }
    let fullKey = String(repeating: "图", count: 282) + ".png"
    XCTAssertTrue(TencentCOSClient.isValidKey(fullKey))
    XCTAssertFalse(TencentCOSClient.isValidKey("a" + fullKey))
    XCTAssertThrowsError(try makeRequest(secretID: "testID&q-signature=x"))
    XCTAssertThrowsError(try makeRequest(sessionToken: "test\r\nx-cos-acl: public-read"))
    XCTAssertThrowsError(try makeRequest(contentType: "image/png\nx-cos-acl: public-read"))
  }

  func testPUTOnlyAcceptsEmptySuccessfulResponseAndRefusesRedirects() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [COSStubProtocol.self]
    let client = TencentCOSClient(sessionConfiguration: config)
    let events = OSAllocatedUnfairLock(initialState: [Double]())
    func upload(_ key: String) async throws {
      events.withLock { $0.removeAll() }
      try await client.upload(
        data: Data("ObjectContent".utf8), contentType: "image/png", objectKey: key,
        bucket: bucket, region: region, secretID: "testID", secretKey: "testSecret",
        progress: { value in events.withLock { $0.append(value) } }
      )
    }

    try await upload("success.png")
    XCTAssertEqual(events.withLock { $0.last }, 1)
    for (key, status) in [("redirect.png", 307), ("denied.png", 403), ("duplicate.png", 409)] {
      do {
        try await upload(key)
        XCTFail("Unexpected success for \(key)")
      } catch CloudError.uploadFailed(let code, let message) {
        XCTAssertEqual(code, status)
        XCTAssertFalse(message.contains("reflected-secret"))
        XCTAssertFalse(events.withLock { $0.contains(1) })
      }
    }
    do {
      try await upload("xml.png")
      XCTFail("XML error was interpreted as a successful upload")
    } catch CloudError.invalidResponse {}
  }

  func testFilePUTUsesChunkedDigestAndReportsSuccess() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try Data(repeating: 0x61, count: 2 * 1024 * 1024 + 3).write(to: url)
    let md5 = try TencentCOSClient.fileMD5(at: url)
    XCTAssertEqual(md5.count, 16)
    XCTAssertEqual(md5.base64EncodedString(), "Ly+YHTr8+LVBBEN8/dzAiA==")

    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [COSStubProtocol.self]
    let client = TencentCOSClient(sessionConfiguration: config)
    let events = OSAllocatedUnfairLock(initialState: [Double]())
    try await client.upload(
      fileURL: url, md5: md5, contentType: "application/octet-stream", objectKey: "file.bin",
      bucket: bucket, region: region, secretID: "testID", secretKey: "testSecret",
      progress: { value in events.withLock { $0.append(value) } }
    )
    let values = events.withLock { $0 }
    XCTAssertEqual(values.first, 0)
    XCTAssertEqual(values.last, 1)
    XCTAssertTrue(values.dropLast().allSatisfy { (0..<1).contains($0) })
  }

  func testFileHashHandlesEmptyAndCancelledReadsAndRejectsNonRegularFiles() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let link = url.appendingPathExtension("link")
    defer {
      try? FileManager.default.removeItem(at: link)
      try? FileManager.default.removeItem(at: url)
    }
    try Data().write(to: url)
    let digest = try TencentCOSClient.fileMD5(at: url)
    XCTAssertEqual(digest.base64EncodedString(), "1B2M2Y8AsgTpgAmY7PhCfg==")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
    XCTAssertThrowsError(try TencentCOSClient.fileMD5(at: link))
    XCTAssertThrowsError(try TencentCOSClient.fileMD5(at: url.deletingLastPathComponent()))
    let cancelled = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try TencentCOSClient.fileMD5(at: url)
    }
    do {
      _ = try await cancelled.value
      XCTFail("A cancelled task should not read a file")
    } catch is CancellationError {}
  }

  func testOversizedSparseFileIsRejectedBeforeHashing() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try Data().write(to: url)
    let file = try FileHandle(forWritingTo: url)
    defer { try? file.close() }
    let limit: Int64 = 5 * 1024 * 1024 * 1024
    try file.truncate(atOffset: UInt64(limit + 1))
    do {
      _ = try TencentCOSClient.fileMD5(at: url)
      XCTFail("Expected the single PUT size limit")
    } catch CloudError.fileTooLarge(let provider, let bytes) {
      XCTAssertEqual(provider, "COS")
      XCTAssertEqual(bytes, limit)
    }
  }

  private func makeRequest(
    secretID: String = "testID", sessionToken: String = "", contentType: String = "image/png"
  ) throws -> URLRequest {
    try TencentCOSClient.makeRequest(
      md5: Data(Insecure.MD5.hash(data: Data("ObjectContent".utf8))), contentType: contentType, objectKey: key,
      bucket: bucket, region: region, secretID: secretID, secretKey: "testSecret",
      sessionToken: sessionToken, date: Date(timeIntervalSince1970: 1_700_000_000)
    )
  }
}

/// Intercept every URL, including any accidental redirects. No network traffic.
private nonisolated final class COSStubProtocol: URLProtocol {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}

  override func startLoading() {
    let url = request.url!
    if url.lastPathComponent == "redirect.png" {
      let target = URL(string: "https://other.invalid/success.png")!
      let response = HTTPURLResponse(
        url: url, statusCode: 307, httpVersion: "HTTP/1.1", headerFields: ["Location": target.absoluteString]
      )!
      client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocolDidFinishLoading(self)
      return
    }
    if url.lastPathComponent == "file.bin" {
      guard request.httpMethod == "PUT",
        request.value(forHTTPHeaderField: "Content-Type") == "application/octet-stream",
        request.value(forHTTPHeaderField: "Content-MD5") == "Ly+YHTr8+LVBBEN8/dzAiA==",
        request.value(forHTTPHeaderField: "Authorization")?.contains("q-signature=") == true
      else {
        client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
        return
      }
    }
    let status = ["denied.png": 403, "duplicate.png": 409][url.lastPathComponent] ?? 200
    let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    if url.lastPathComponent != "success.png" && url.lastPathComponent != "file.bin" {
      client?.urlProtocol(self, didLoad: Data("<Error><Message>reflected-secret</Message></Error>".utf8))
    }
    client?.urlProtocolDidFinishLoading(self)
  }
}
