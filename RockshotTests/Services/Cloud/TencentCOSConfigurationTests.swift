//
//  TencentCOSConfigurationTests.swift
//  RockshotTests
//

import Foundation
import XCTest
@testable import Rockshot

final class TencentCOSConfigurationTests: XCTestCase {
  private var configuration: TencentCOSConfiguration {
    var config = TencentCOSConfiguration()
    config.bucket = "my-images-1250000000"
    return config
  }

  func testDefaultIsOptInAndUsesLocalDateAndShortID() throws {
    let config = configuration
    XCTAssertFalse(config.isEnabled)
    XCTAssertEqual(config.clipboard, .url)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    let date = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 28)))
    let key = try config.objectKey(filename: "旅行照片.jpg", data: Data(), date: date, shortID: "7a3c8e91")
    XCTAssertEqual(key, "2026/12/28/旅行照片-7a3c8e91.jpg")
    XCTAssertEqual(try JSONDecoder().decode(TencentCOSConfiguration.self, from: JSONEncoder().encode(config)), config)
  }

  func testTemplateTokensDoNotReparseTheSourceName() throws {
    var config = configuration
    config.prefix = "/screenshots/subfolder/"
    config.organizeByDate = false
    config.filenameTemplate = "{timestamp}_{filename}_{md5}_{shortid}"
    let key = try config.objectKey(
      filename: "a.{md5}.png", data: Data("abc".utf8), date: Date(timeIntervalSince1970: 1234.5), shortID: "1234abcd"
    )
    XCTAssertEqual(key, "screenshots/subfolder/1234_a.{md5}_900150983cd24fb0d6963f7d28e17f72_1234abcd.png")
  }

  func testClipboardFileNamesPreserveOptionalAndCompoundExtensions() throws {
    var config = configuration
    config.organizeByDate = false
    for (input, expected) in [
      ("README", "README-1234abcd"),
      (".env", ".env-1234abcd"),
      ("项目.V2.tar.GZ", "项目.V2-1234abcd.tar.GZ"),
      ("export.sql.xz", "export-1234abcd.sql.xz"),
      ("module.d.ts", "module-1234abcd.d.ts"),
      ("file.v2.pdf", "file.v2-1234abcd.pdf"),
      ("source.c++", "source-1234abcd.c++"),
      ("数据.自定义-1", "数据-1234abcd.自定义-1"),
    ] {
      let key = try config.objectKey(filename: input, md5: Data(repeating: 0, count: 16), shortID: "1234abcd")
      XCTAssertEqual(key, expected)
      XCTAssertEqual(try config.objectKey(filename: input, data: Data(), shortID: "1234abcd"), key)
    }
  }

  func testFileDigestUsesRawBytesWithoutRehashing() throws {
    var config = configuration
    config.organizeByDate = false
    config.filenameTemplate = "{md5}-{filename}-{md5}"
    let digest = Data([0x90, 0x01, 0x50, 0x98, 0x3c, 0xd2, 0x4f, 0xb0, 0xd6, 0x96, 0x3f, 0x7d, 0x28, 0xe1, 0x7f, 0x72])
    let key = try config.objectKey(filename: "README", md5: digest)
    XCTAssertEqual(key, try config.objectKey(filename: "README", data: Data("abc".utf8)))
    XCTAssertThrowsError(try config.objectKey(filename: "README", md5: Data()))
    XCTAssertThrowsError(try config.objectKey(filename: "README", md5: Data(repeating: 0, count: 32)))
  }

  func testShareURLUsesEscapedObjectPathAndOnlyAddsSuffixToLink() throws {
    var config = configuration
    config.organizeByDate = false
    config.filenameTemplate = "{filename}"
    config.linkSuffix = "?imageMogr2/thumbnail/800x"
    let key = try config.objectKey(filename: "图 100%+#?.png", data: Data())
    XCTAssertEqual(key, "图 100%+#?.png")
    let encoded = "/%E5%9B%BE%20100%25%2B%23%3F.png?imageMogr2/thumbnail/800x"
    XCTAssertEqual(try config.publicURL(for: key).absoluteString, "https://my-images-1250000000.cos.ap-guangzhou.myqcloud.com" + encoded)
    config.publicBaseURL = "cdn.example.com/pics/"
    XCTAssertEqual(try config.publicURL(for: key).absoluteString, "https://cdn.example.com/pics" + encoded)
    config.publicBaseURL = "http://cdn.example.com:8080/pics"
    XCTAssertEqual(try config.publicURL(for: key).absoluteString, "http://cdn.example.com:8080/pics" + encoded)
  }

  func testRejectsMissingAPPIDAndInvalidRegionEvenWithCustomDomain() {
    var config = configuration
    config.publicBaseURL = "https://cdn.example.com"
    config.bucket = "my-images"
    XCTAssertThrowsError(try config.validate())
    config = configuration
    config.region = "ap-guangzhou.example.com"
    XCTAssertThrowsError(try config.validate())
  }

  func testRejectsMalformedTemplatesAndUnsafePaths() {
    var config = configuration
    for template in ["", "{nope}", "{filename", "bad/dir", "{md5:foo}", "x\\y", ".."] {
      config.filenameTemplate = template
      XCTAssertThrowsError(try config.validate(), template)
    }
    config = configuration
    for prefix in ["../incoming", "a/./b", "a//b", "a\nb", String(repeating: "图", count: 284)] {
      config.prefix = prefix
      XCTAssertThrowsError(try config.validate(), prefix)
    }
    for filename in ["", ".", "..", "../foo.png", "a/b", "a\\b", "bad\n.txt"] {
      XCTAssertThrowsError(try configuration.objectKey(filename: filename, data: Data()))
      XCTAssertThrowsError(try configuration.objectKey(filename: filename, md5: Data(repeating: 0, count: 16)))
    }
  }

  func testRejectsInvalidBaseAndUnsafeSuffix() {
    var config = configuration
    for address in [
      "ftp://cdn.example.com", "https://user:pass@cdn.example.com", "cdn.example.com?token=abc",
      "cdn.example.com/%2E%2E/files", "cdn.example.com/a%2fb", "cdn.example.com:65536", "cdn.example.com/#section",
    ] {
      config.publicBaseURL = address
      XCTAssertThrowsError(try config.validate(), address)
    }
    config = configuration
    for suffix in ["/../secret", "/%2E%2E/secret", "?bad value", "?style\n"] {
      config.linkSuffix = suffix
      XCTAssertThrowsError(try config.validate(), suffix)
    }
  }
}
