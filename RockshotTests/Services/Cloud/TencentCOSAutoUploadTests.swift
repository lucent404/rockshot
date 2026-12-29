import AppKit
import Combine
import SwiftUI
import XCTest
@testable import Rockshot

@MainActor
final class TencentCOSAutoUploadTests: XCTestCase {
  private let defaults = UserDefaultsFactory.make()
  private let vault = COSMemoryVault()
  private var copied = [String]()
  private var results = [Bool]()
  private var count = 12
  private let credentials = TencentCOSCredentials(secretID: "ExampleID", secretKey: "ExampleKey", sessionToken: "ExampleToken")

  private var config: TencentCOSConfiguration {
    var config = TencentCOSConfiguration()
    config.bucket = "example-1234567890"
    config.isEnabled = true
    return config
  }

  private func service(
    upload: @escaping TencentCOSAutoUpload.Upload = { source, config, _, _, _ in
      try config.publicURL(for: source.filename)
    }
  ) -> TencentCOSAutoUpload {
    TencentCOSAutoUpload(
      defaults: defaults, keychain: vault, upload: upload, pasteboardCount: { self.count },
      copyText: { self.copied.append($0) }, notify: { self.results.append($1) }, showProgress: false
    )
  }

  private var manualConfig: TencentCOSConfiguration {
    var settings = config
    settings.isEnabled = false
    settings.publicBaseURL = "files.example.com"
    settings.clipboard = .markdown
    return settings
  }

  private func fixtureFiles() throws -> [URL] {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try FileManager.default.removeItem(at: folder) }
    return try ["report.pdf", "README"].map { name in
      let url = folder.appendingPathComponent(name)
      try Data(name.utf8).write(to: url)
      return url
    }
  }

  private var png: Data {
    get throws {
      try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
    }
  }

  private let first = TencentCOSAutoUpload.Source.rendered(Data([1]), filename: "first.png")
  private let second = TencentCOSAutoUpload.Source.rendered(Data([2]), filename: "second.png")

  func testSettingsStatusReflectsSaveToggleAndResetWithoutEnablingOnFailure() throws {
    let service = service()
    var changes: [TencentCOSConfiguration] = []
    let observation = service.$configuration.sink { changes.append($0) }
    defer { observation.cancel() }
    XCTAssertTrue(service.settingsSummary.contains(L10n.COS.notConfigured))
    XCTAssertThrowsError(try service.setEnabled(true))
    XCTAssertFalse(service.configuration.isEnabled)
    try service.save(manualConfig, credentials: credentials)
    XCTAssertTrue(service.settingsSummary.contains(L10n.Common.disabled))
    try service.setEnabled(true)
    XCTAssertTrue(service.settingsSummary.contains(service.hasWorkflowConflict ? L10n.COS.paused : L10n.Common.enabled))
    service.reset()
    XCTAssertTrue(service.settingsSummary.contains(L10n.COS.notConfigured))
    XCTAssertEqual(changes.map(\.isEnabled), [false, false, true, false])
  }

  func testOptInPersistenceAndReset() throws {
    let service = service()
    XCTAssertNil(service.enqueue([first]))
    XCTAssertThrowsError(try service.setEnabled(true))
    XCTAssertThrowsError(try service.save(config, credentials: .init()))
    XCTAssertNil(defaults.data(forKey: PreferencesKeys.tencentCOSAutoUpload))
    try service.save(config, credentials: credentials)
    let json = String(decoding: try XCTUnwrap(defaults.data(forKey: PreferencesKeys.tencentCOSAutoUpload)), as: UTF8.self)
    for secret in [credentials.secretID, credentials.secretKey, credentials.sessionToken] {
      XCTAssertFalse(json.contains(secret))
    }
    let restored = self.service()
    XCTAssertEqual(restored.configuration, config)
    XCTAssertEqual(try restored.credentials(), credentials)
    try restored.setEnabled(false)
    XCTAssertNil(restored.enqueue([first]))
    try restored.setEnabled(true)
    restored.reset()
    XCTAssertFalse(restored.configuration.isEnabled)
    XCTAssertThrowsError(try restored.credentials())
    XCTAssertNil(defaults.data(forKey: PreferencesKeys.tencentCOSAutoUpload))
  }

  func testCompletedScreenshotAutomaticallyUploadsOnceWhenEnabled() async throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
    try png.write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    let prefs = PreferencesManager(defaults: defaults)
    prefs.setAction(.copyFile, for: .screenshot, enabled: false)
    prefs.setAction(.openAnnotate, for: .screenshot, enabled: false)
    prefs.setAction(.showQuickAccess, for: .screenshot, enabled: true)
    let service = service()
    var uploads = [Task<Void, Never>]()
    let handler = PostCaptureActionHandler(
      preferences: prefs, quickAccess: FakeQuickAccessManager(), fileAccess: SandboxFileAccessManager.shared,
      screenshotPresetAutoApplier: ScreenshotPresetAutoApplier(presetStore: AnnotateCanvasPresetStore(defaults: defaults)),
      defaultAutomation: { AutomationSystemDefault.make(for: $0, matrix: prefs.storedMatrix(for: $0)) },
      onScreenshotReady: { urls, _ in
        guard service.acceptsScreenshots else { return }
        if let task = service.enqueue(urls.map { .file($0) }) { uploads.append(task) }
      }
    )
    var settings = config
    settings.publicBaseURL = "files.example.com"
    try service.save(settings, credentials: credentials)
    await handler.handleScreenshotCapture(url: file)
    for upload in uploads { await upload.value }
    XCTAssertEqual(uploads.count, 1)
    XCTAssertEqual(copied, ["https://files.example.com/" + file.lastPathComponent])
    XCTAssertEqual(results, [true])
    try service.setEnabled(false)
    await handler.handleScreenshotCapture(url: file)
    XCTAssertEqual(uploads.count, 1)
  }

  func testBatchClipboardAndNewCopyProtection() async throws {
    let service = service()
    var config = config
    config.publicBaseURL = "img.example.com"
    config.clipboard = .markdown
    try service.save(config, credentials: credentials)
    await service.enqueue([first, second])?.value
    XCTAssertEqual(copied, ["![first](https://img.example.com/first.png)\n![second](https://img.example.com/second.png)"])
    let pending = service.enqueue([second])
    count += 1
    await pending?.value
    XCTAssertEqual(copied.count, 1)
    XCTAssertEqual(service.lastLinks, "![second](https://img.example.com/second.png)")
    config.clipboard = .keepImage
    try service.save(config, credentials: credentials)
    await service.enqueue([first])?.value
    XCTAssertEqual(copied.count, 1)
    XCTAssertEqual(service.lastLinks, "https://img.example.com/first.png")
    XCTAssertEqual(results, [true, true, true])
  }

  func testOnlyLatestBatchCopiesAndDisableCancelsPendingWork() async throws {
    let service = service()
    try service.save(config, credentials: credentials)
    let earlier = service.enqueue([first])
    let later = service.enqueue([second])
    await earlier?.value
    await later?.value
    XCTAssertEqual(copied.count, 1)
    XCTAssertTrue(copied.first?.hasSuffix("/second.png") == true)
    let disabled = service.enqueue([first])
    try service.setEnabled(false)
    await disabled?.value
    XCTAssertEqual(copied.count, 1)
    XCTAssertFalse(service.isUploading)
  }

  func testPartialFailureKeepsClipboardAndReportsError() async throws {
    let service = service { source, config, _, _, _ in
      if source.filename == "first.png" { throw CloudError.invalidResponse }
      return try config.publicURL(for: source.filename)
    }
    try service.save(config, credentials: credentials)
    await service.enqueue([first, second])?.value
    XCTAssertTrue(copied.isEmpty)
    XCTAssertTrue(service.lastLinks?.hasSuffix("/second.png") == true)
    XCTAssertEqual(results, [false])
  }

  func testManualTestUsesSyntheticPNGAndDoesNotSaveOrEnable() async throws {
    let service = service { source, config, _, _, _ in
      guard case .rendered(let bytes, _) = source else { throw CloudError.invalidResponse }
      let image = try XCTUnwrap(CGImageSourceCreateWithData(bytes as CFData, nil))
      let pixel = try XCTUnwrap(CGImageSourceCreateImageAtIndex(image, 0, nil))
      XCTAssertEqual(pixel.width, 1)
      XCTAssertEqual(pixel.height, 1)
      return try config.publicURL(for: source.filename)
    }
    let url = try await service.test(config, credentials: credentials)
    XCTAssertTrue(url.lastPathComponent.hasPrefix("Rockshot-Test-"))
    XCTAssertFalse(service.configuration.isEnabled)
    XCTAssertThrowsError(try service.credentials())
    XCTAssertTrue(copied.isEmpty)
  }

  func testManualFinderUploadWorksWithAutoUploadOffAndUsesFileMarkdown() async throws {
    let board = NSPasteboard(name: .init("RockshotTests.COS.\(UUID().uuidString)"))
    defer { board.releaseGlobally() }
    let files = try fixtureFiles()
    let service = service { source, config, _, _, _ in
      guard case .file(let url) = source else { throw CloudError.invalidResponse }
      XCTAssertEqual(try Data(contentsOf: url), Data(source.filename.utf8))
      return try config.publicURL(for: source.filename)
    }
    try service.save(manualConfig, credentials: credentials)
    XCTAssertNil(service.enqueue([first]))
    for urls in [[files[0]], files] {
      board.clearContents()
      XCTAssertTrue(board.writeObjects(urls as [NSURL]))
      count = board.changeCount
      let task = try XCTUnwrap(service.uploadClipboard(from: board))
      XCTAssertNil(service.uploadClipboard(from: board))
      await task.value
    }
    let report = "[report](https://files.example.com/report.pdf)"
    XCTAssertEqual(copied, [report, report + "\n[README](https://files.example.com/README)"])
    XCTAssertEqual(results, [true, true])
    XCTAssertFalse(service.configuration.isEnabled)
  }

  func testFilenameListUploadsActualFilesInsteadOfFinderThumbnail() async throws {
    let board = NSPasteboard(name: .init("RockshotTests.COS.\(UUID().uuidString)"))
    defer { board.releaseGlobally() }
    let files = try fixtureFiles()
    let service = service { source, config, _, _, _ in
      guard case .file(let url) = source else { throw CloudError.invalidResponse }
      return try config.publicURL(for: url.lastPathComponent)
    }
    try service.save(manualConfig, credentials: credentials)
    board.clearContents()
    // Legacy filename lists are written to the pasteboard, not a single item.
    let filenames = NSPasteboard.PasteboardType("NSFilenamesPboardType")
    board.declareTypes([filenames, .png], owner: nil)
    XCTAssertTrue(board.setPropertyList(files.map(\.path), forType: filenames))
    XCTAssertTrue(board.setData(try png, forType: .png))
    count = board.changeCount
    let task = try XCTUnwrap(service.uploadClipboard(from: board))
    await task.value
    XCTAssertEqual(results, [true])
    XCTAssertEqual(copied, ["[report](https://files.example.com/report.pdf)\n[README](https://files.example.com/README)"])
  }

  #if DEBUG
    func testRealUploadPanelSurvivesFileProgressCompletionAndError() async throws {
      guard let screen = NSScreen.main else { throw XCTSkip("Requires a display") }
      let originalLocale = L10n.overrideLocaleIdentifier
      L10n.overrideLocaleIdentifier = "zh-Hans"
      let board = NSPasteboard(name: .init("RockshotTests.COS.\(UUID().uuidString)"))
      let manager = AppToastManager.uploads
      let (gate, resume) = AsyncStream<Void>.makeStream()
      defer {
        resume.finish()
        board.releaseGlobally()
        manager.panelForTesting?.orderOut(nil)
        manager.reclaimIdlePanelIfNeeded()
        L10n.overrideLocaleIdentifier = originalLocale
      }
      let files = try fixtureFiles()
      board.clearContents()
      XCTAssertTrue(board.writeObjects([files[0] as NSURL]))
      count = board.changeCount
      let service = TencentCOSAutoUpload(
        defaults: defaults, keychain: vault, upload: { source, config, _, _, progress in
          guard case .file(let file) = source else { throw CloudError.invalidResponse }
          progress(0.64)
          for await _ in gate { break }
          progress(1)
          return try config.publicURL(for: file.lastPathComponent)
        }, pasteboardCount: { self.count }, copyText: { self.copied.append($0) }
      )
      try service.save(manualConfig, credentials: credentials)
      let task = try XCTUnwrap(service.uploadClipboard(from: board))
      for _ in 0..<100 {
        if manager.progressForTesting == 0.64 { break }
        try await Task.sleep(for: .milliseconds(10))
      }
      let panel = try XCTUnwrap(manager.panelForTesting)
      XCTAssertTrue(panel.isVisible)
      XCTAssertFalse(panel.canBecomeKey)
      XCTAssertFalse(panel === AppToastManager.shared.panelForTesting)
      let frame = panel.frame
      let visible = (panel.screen ?? screen).visibleFrame
      XCTAssertEqual(frame.maxX, visible.maxX - 16, accuracy: 1)
      XCTAssertEqual(frame.maxY, visible.maxY - 16, accuracy: 1)
      XCTAssertEqual(manager.progressForTesting, 0.64)
      try await Task.sleep(for: .milliseconds(350))
      try attachPanel(panel, name: "COS progress")
      resume.finish()
      await task.value
      // Exercise actual AppKit display cycles after the progress → result
      // transition, where a sizing feedback loop previously terminated the app.
      try await Task.sleep(for: .milliseconds(350))
      XCTAssertTrue(panel.isVisible)
      XCTAssertEqual(panel.frame, frame)
      XCTAssertEqual(manager.progressForTesting, 1)
      XCTAssertEqual(copied, ["[report](https://files.example.com/report.pdf)"])
      try attachPanel(panel, name: "COS completion")
      board.clearContents()
      XCTAssertNil(service.uploadClipboard(from: board))
      try await Task.sleep(for: .milliseconds(200))
      XCTAssertNil(manager.progressForTesting)
      XCTAssertTrue(panel.isVisible)
      XCTAssertEqual(panel.frame, frame)
    }

    private func attachPanel(_ panel: NSPanel, name: String) throws {
      let view = try XCTUnwrap(panel.contentView)
      view.layoutSubtreeIfNeeded()
      let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: rep)
      let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
      let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
      attachment.name = name
      attachment.lifetime = .keepAlways
      add(attachment)
    }
  #endif

  func testManualClipboardPNGKeepsOriginalBytesAndUsesImageMarkdown() async throws {
    let board = NSPasteboard(name: .init("RockshotTests.COS.\(UUID().uuidString)"))
    defer { board.releaseGlobally() }
    let bytes = try png
    board.clearContents()
    XCTAssertTrue(board.setData(bytes, forType: .png))
    count = board.changeCount
    let service = service { source, config, _, _, _ in
      guard case .rendered(let data, _) = source else { throw CloudError.invalidResponse }
      XCTAssertEqual(data, bytes)
      XCTAssertTrue(source.filename.hasSuffix(".png"))
      return try config.publicURL(for: source.filename)
    }
    try service.save(manualConfig, credentials: credentials)
    let task = try XCTUnwrap(service.uploadClipboard(from: board))
    await task.value
    let link = try XCTUnwrap(copied.first)
    XCTAssertTrue(link.hasPrefix("!["))
    XCTAssertTrue(link.hasSuffix(".png)"))
    XCTAssertEqual(results, [true])
  }

  func testManualClipboardRejectsPlainTextAndPrivateImages() throws {
    let board = NSPasteboard(name: .init("RockshotTests.COS.\(UUID().uuidString)"))
    defer { board.releaseGlobally() }
    let service = service { _, _, _, _, _ in
      XCTFail("Plain text and concealed images must never be sent.")
      throw CloudError.invalidResponse
    }
    try service.save(manualConfig, credentials: credentials)
    board.clearContents()
    XCTAssertTrue(board.setString("https://files.example.com/photo.png", forType: .string))
    count = board.changeCount
    XCTAssertNil(service.uploadClipboard(from: board))

    for marker in ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "com.apple.is-remote-clipboard"] {
      let item = NSPasteboardItem()
      XCTAssertTrue(item.setData(try png, forType: .png))
      XCTAssertTrue(item.setData(Data(), forType: .init(marker)))
      board.clearContents()
      XCTAssertTrue(board.writeObjects([item]))
      count = board.changeCount
      XCTAssertNil(service.uploadClipboard(from: board), marker)
    }
    XCTAssertEqual(results, [false, false, false, false])
    XCTAssertTrue(copied.isEmpty)
    XCTAssertNil(service.lastLinks)
  }

  func testShelfStackUploadsOnceAndClearsProgress() async throws {
    let files = try fixtureFiles()
    let stack = QuickAccessPinShelfItem(
      payload: .stashedFiles(urls: files + [files[0]], ownsMaterializedDirectory: nil),
      title: "Documents", subtitle: "", thumbnail: NSImage(size: .init(width: 1, height: 1)),
      isVisualPreview: false, isLocked: false
    )
    let service = service { source, config, _, _, progress in
      guard case .file = source else { throw CloudError.invalidResponse }
      progress(0.5)
      try await Task.sleep(for: .milliseconds(35))
      return try config.publicURL(for: source.filename)
    }
    try service.save(manualConfig, credentials: credentials)
    var displayed: [Double] = []
    let observation = service.$shelfProgress.compactMap { $0[stack.id] }.sink { displayed.append($0) }
    defer { observation.cancel() }
    let upload = try XCTUnwrap(service.uploadShelf([stack]))
    XCTAssertEqual(service.shelfProgress, [stack.id: 0])
    XCTAssertNil(service.uploadShelf([stack]))
    await upload.value
    XCTAssertEqual(displayed, [0, 0.25, 0.75])
    XCTAssertTrue(service.shelfProgress.isEmpty)
    XCTAssertEqual(copied, ["[report](https://files.example.com/report.pdf)\n[README](https://files.example.com/README)"])
    XCTAssertFalse(service.isUploading)
    let retry = try XCTUnwrap(service.uploadShelf([stack]))
    service.reset()
    await retry.value
    XCTAssertTrue(service.shelfProgress.isEmpty)
    XCTAssertEqual(copied.count, 1)
  }

  func testProgressFitsToastBesideSpinner() {
    let view = AppToastProgressView(message: "正在上传… Rockshot.pdf", progress: 0.65)
    let host = NSHostingView(rootView: view.frame(width: 246).background(Color(nsColor: .windowBackgroundColor)))
    host.layoutSubtreeIfNeeded()
    XCTAssertLessThanOrEqual(host.fittingSize.height, 42)
  }

  func testSettingsCanRenderWithoutCredentials() {
    let prior = L10n.overrideLocaleIdentifier
    L10n.overrideLocaleIdentifier = "zh-Hans"
    defer { L10n.overrideLocaleIdentifier = prior }
    let view = TencentCOSSettingsView(service: service(), enableOnSave: false) {}
    let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
    host.frame = NSRect(x: 0, y: 0, width: 610, height: 890)
    let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    XCTAssertLessThanOrEqual(host.fittingSize.width, host.frame.width)
  }
}

private final class COSMemoryVault: KeychainPasswordStoring, @unchecked Sendable {
  private var items: [String: String] = [:]
  func read(account: String) -> String? { items[account] }
  func save(_ value: String, account: String) throws { items[account] = value }
  func delete(account: String) { items[account] = nil }
}
