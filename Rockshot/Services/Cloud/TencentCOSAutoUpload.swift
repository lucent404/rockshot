//
//  TencentCOSAutoUpload.swift
//  Rockshot
//
//  Opt-in automatic screenshots and explicit clipboard/shelf uploads to COS.
//  Independent of the manual Cloud provider. No clipboard polling.
//

import AppKit
import Combine
import UniformTypeIdentifiers

nonisolated struct TencentCOSCredentials: Codable, Equatable, Sendable {
  var secretID = ""
  var secretKey = ""
  var sessionToken = ""

  func validate() throws {
    guard secretID.wholeMatch(of: #/[A-Za-z0-9]+/#) != nil, !secretKey.isEmpty,
      secretKey.utf8.allSatisfy({ (33...126).contains($0) }),
      sessionToken.utf8.allSatisfy({ (33...126).contains($0) })
    else { throw CloudError.invalidCredentials }
  }
}

@MainActor
final class TencentCOSAutoUpload: ObservableObject {
  static let shared = TencentCOSAutoUpload()

  nonisolated enum Source: Sendable {
    case file(URL)
    case rendered(Data, filename: String)

    var filename: String {
      switch self {
      case .file(let url): url.lastPathComponent
      case .rendered(_, let filename): filename
      }
    }
  }

  typealias Progress = @Sendable (Double) -> Void
  typealias Upload = @Sendable (
    Source, TencentCOSConfiguration, TencentCOSCredentials, Date, @escaping Progress
  ) async throws -> URL

  private struct Entry: Sendable {
    let source: Source
    var shelfID: UUID?
    var index = 0
    var count = 1
  }

  @Published private(set) var shelfProgress: [UUID: Double] = [:]
  private let showProgress: Bool
  private var activeClipboardCounts: Set<Int> = []

  private let defaults: UserDefaults
  private let keychain: any KeychainPasswordStoring
  nonisolated private static let account = "screenshot-upload"
  private let upload: Upload
  private let pasteboardCount: @MainActor () -> Int
  private let copyText: @MainActor (String) -> Void
  private let notify: @MainActor (String, Bool) -> Void
  private var pending: [UUID: Task<Void, Never>] = [:]
  private var latest: UUID?

  @Published private(set) var configuration: TencentCOSConfiguration
  private(set) var lastLinks: String?
  var isUploading: Bool { !pending.isEmpty }

  /// Pinning and inline copies bypass the usual default automation. Apply the
  /// same exclusions as a normal screenshot even when those shortcuts are used.
  var hasWorkflowConflict: Bool {
    AutomationStore.shared.defaultAutomation(for: .screenshot).isCustomizedSystemDefault
      || AutomationEventMonitor.shared.hasScreenshotUploadOrRedaction
  }

  var acceptsScreenshots: Bool { configuration.isEnabled && !hasWorkflowConflict }

  init(
    defaults: UserDefaults = .standard,
    keychain: any KeychainPasswordStoring = KeychainPasswordStore(service: "ai.qiaomu.rockshot.tencent-cos"),
    upload: @escaping Upload = TencentCOSAutoUpload.send,
    pasteboardCount: @escaping @MainActor () -> Int = { NSPasteboard.general.changeCount },
    copyText: @escaping @MainActor (String) -> Void = { ClipboardHelper.copyText($0) },
    notify: @escaping @MainActor (String, Bool) -> Void = { message, success in
      AppToastManager.uploads.show(
        message: message, style: success ? .success : .error, position: .topRight,
        duration: success ? 3 : 5, progress: success ? 1 : nil
      )
    },
    showProgress: Bool = true
  ) {
    self.showProgress = showProgress
    self.defaults = defaults
    self.keychain = keychain
    self.upload = upload
    self.pasteboardCount = pasteboardCount
    self.copyText = copyText
    self.notify = notify
    configuration = defaults.data(forKey: PreferencesKeys.tencentCOSAutoUpload)
      .flatMap { try? JSONDecoder().decode(TencentCOSConfiguration.self, from: $0) } ?? .init()
  }

  func credentials() throws -> TencentCOSCredentials {
    try Self.readCredentials(from: keychain)
  }

  nonisolated private static func readCredentials(from keychain: any KeychainPasswordStoring) throws -> TencentCOSCredentials {
    guard let value = keychain.read(account: account),
      let credentials = try? JSONDecoder().decode(TencentCOSCredentials.self, from: Data(value.utf8))
    else { throw CloudError.keychainError(L10n.COS.missingCredentials) }
    return credentials
  }

  // Keychain may ask for permission after a locally signed update. Let the
  // upload panel paint and stay responsive while waiting for that prompt.
  @concurrent
  nonisolated private static func uploadCredentials(from keychain: any KeychainPasswordStoring) async throws -> TencentCOSCredentials {
    try Task.checkCancellation()
    let credentials = try readCredentials(from: keychain)
    try credentials.validate()
    return credentials
  }

  func save(_ config: TencentCOSConfiguration, credentials: TencentCOSCredentials) throws {
    try config.validate()
    try credentials.validate()
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let settings = try encoder.encode(config)
    let secret = String(decoding: try encoder.encode(credentials), as: UTF8.self)
    try keychain.save(secret, account: Self.account)
    cancelUploads()
    lastLinks = nil
    defaults.set(settings, forKey: PreferencesKeys.tencentCOSAutoUpload)
    configuration = config
  }

  func setEnabled(_ enabled: Bool) throws {
    var updated = configuration
    if enabled {
      try updated.validate()
      try credentials().validate()
    }
    updated.isEnabled = enabled
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    defaults.set(try encoder.encode(updated), forKey: PreferencesKeys.tencentCOSAutoUpload)
    configuration = updated
    if !enabled { cancelUploads() }
  }

  func reset() {
    cancelUploads()
    configuration = .init()
    lastLinks = nil
    defaults.removeObject(forKey: PreferencesKeys.tencentCOSAutoUpload)
    keychain.delete(account: Self.account)
  }

  private func cancelUploads() {
    latest = nil
    pending.values.forEach { $0.cancel() }
    pending.removeAll()
  }

  // A manual test never uses the clipboard or a screenshot, or changes saved settings.
  func test(_ config: TencentCOSConfiguration, credentials: TencentCOSCredentials) async throws -> URL {
    try config.validate()
    try credentials.validate()
    let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
    guard let data = Data(base64Encoded: png) else { throw CloudError.invalidResponse }
    let image = Source.rendered(data, filename: "Rockshot-Test-\(UUID().uuidString.prefix(8)).png")
    return try await upload(image, config, credentials, Date()) { _ in }
  }

  @discardableResult
  func enqueue(_ sources: [Source], pasteboardChangeCount: Int? = nil) -> Task<Void, Never>? {
    guard configuration.isEnabled else { return nil }
    return start(sources.map { Entry(source: $0) }, changeCount: pasteboardChangeCount ?? pasteboardCount())
  }

  // MARK: - Explicit uploads. Only inspect the pasteboard in response to a user action.

  @discardableResult
  func uploadClipboard(from pasteboard: NSPasteboard = .general) -> Task<Void, Never>? {
    guard readyForManualUpload() else { return nil }
    guard ClipboardAccess.current(pasteboard) != .denied else {
      notify(L10n.COS.pasteDenied, false)
      return nil
    }
    let count = pasteboard.changeCount
    guard !activeClipboardCounts.contains(count) else { return nil }
    let types = Set(pasteboard.types ?? [])
    guard types.isDisjoint(with: ClipboardMonitor.ignoredPasteboardTypes),
          types.isDisjoint(with: AutomationClipboardWatcher.remoteClipboardTypes)
    else {
      notify(L10n.COS.privateClipboard, false)
      return nil
    }

    var entries: [Entry] = []
    let filenames = NSPasteboard.PasteboardType("NSFilenamesPboardType")
    if types.contains(.fileURL) || types.contains(filenames) {
      // Finder also supplies icons. Only use the actual files in that case.
      var urls = pasteboard.fileURLs()
      if urls.isEmpty, types.contains(filenames), let paths = pasteboard.propertyList(forType: filenames) as? [String] {
        urls = paths.filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0) }
      }
      var seen = Set<URL>()
      for url in urls where url.isFileURL && seen.insert(url.standardizedFileURL).inserted {
        entries.append(Entry(source: .file(url)))
      }
    } else {
      let formats: [UTType] = [.png, .jpeg, .webP, .gif, .heic, .tiff]
      if let type = formats.first(where: { types.contains(.init($0.identifier)) }),
        let data = pasteboard.data(forType: .init(type.identifier)), !data.isEmpty,
        let ext = type.preferredFilenameExtension {
        let base = CaptureOutputNaming.resolveBaseName(customName: nil, kind: .screenshot)
        entries = [Entry(source: .rendered(data, filename: "\(base).\(ext)"))]
      }
    }
    guard pasteboard.changeCount == count else {
      notify(L10n.COS.clipboardChanged, false)
      return nil
    }
    guard !entries.isEmpty else {
      notify(L10n.COS.emptyClipboard, false)
      return nil
    }
    return start(entries, changeCount: count, manual: true)
  }

  @discardableResult
  func uploadShelf(_ items: [QuickAccessPinShelfItem]) -> Task<Void, Never>? {
    guard !items.isEmpty, readyForManualUpload(),
      items.allSatisfy({ shelfProgress[$0.id] == nil }) else { return nil }
    var entries: [Entry] = []
    var seen = Set<URL>()
    for item in items {
      switch item.payload {
      case .stashedFiles(let urls, _):
        let files = urls.filter { seen.insert($0.standardizedFileURL).inserted }
        for (index, url) in files.enumerated() {
          entries.append(Entry(source: .file(url), shelfID: item.id, index: index, count: files.count))
        }
      case .tuckedPin(let url, let displayImage, _, _):
        // The original may predate annotations or redactions. Upload the displayed pin.
        guard let data = AnnotateExporter.imageData(from: displayImage, for: "png") else {
          notify(L10n.COS.failed, false)
          return nil
        }
        let filename = url.deletingPathExtension().lastPathComponent + ".png"
        entries.append(Entry(source: .rendered(data, filename: filename), shelfID: item.id))
      }
    }
    return start(entries, changeCount: pasteboardCount(), manual: true)
  }

  private func readyForManualUpload() -> Bool {
    guard !configuration.bucket.isEmpty else {
      notify(L10n.COS.title + " · " + L10n.COS.notConfigured, false)
      TencentCOSSettingsWindow.shared.show()
      return false
    }
    return true
  }

  private func start(_ entries: [Entry], changeCount: Int, manual: Bool = false) -> Task<Void, Never>? {
    guard let first = entries.first else { return nil }
    let config = configuration
    let id = UUID()
    latest = id
    let date = Date()
    let shelfIDs = Set(entries.compactMap(\.shelfID))
    let fromClipboard = manual && shelfIDs.isEmpty
    let origin = manual ? (fromClipboard ? "clipboard" : "shelf") : "screenshot"
    DiagnosticLogger.shared.log(.info, .cloud, "COS upload started", context: [
      "source": origin, "count": String(entries.count)
    ])
    if fromClipboard { activeClipboardCounts.insert(changeCount) }
    for item in shelfIDs { shelfProgress[item] = 0 }
    let task = Task {
      let toast = !Task.isCancelled && showProgress ? AppToastManager.uploads.show(
        message: L10n.COS.progress + " " + first.source.filename + (entries.count == 1 ? "" : " +\(entries.count - 1)"),
        style: .info, position: .topRight, duration: nil, iconMode: .spinner, progress: 0
      ) : nil
      defer {
        pending[id] = nil
        if fromClipboard { activeClipboardCounts.remove(changeCount) }
        for item in shelfIDs { shelfProgress[item] = nil }
        if let toast { AppToastManager.uploads.dismiss(toast) }
      }
      guard !Task.isCancelled else { return }
      let secret: TencentCOSCredentials
      do {
        try config.validate()
        secret = try await Self.uploadCredentials(from: keychain)
      } catch {
        guard !Task.isCancelled else { return }
        DiagnosticLogger.shared.log(.warning, .cloud, "COS configuration or credentials unavailable")
        notify(error.localizedDescription, false)
        return
      }

      var links = [String]()
      var failure: Error?
      for (index, entry) in entries.enumerated() {
        guard !Task.isCancelled else { return }
        let source = entry.source
        do {
          let access: SandboxFileAccessManager.ScopedAccess? = if case .file(let url) = source {
            SandboxFileAccessManager.shared.beginAccessingURL(url)
          } else { nil }
          defer { access?.stop() }
          if case .file(let url) = source {
            guard url.isFileURL else { throw FileError.notRegular }
            let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isAliasFileKey, .isSymbolicLinkKey])
            guard info.isRegularFile == true, info.isAliasFile != true, info.isSymbolicLink != true
            else { throw FileError.notRegular }
          }
          let url = try await upload(source, config, secret, date) { [self] fraction in
            guard toast != nil || entry.shelfID != nil, fraction.isFinite else { return }
            Task { @MainActor in
              guard self.pending[id] != nil else { return }
              let done = min(1, max(0, fraction))
              if let toast {
                AppToastManager.uploads.updateProgress(toast, fraction: (Double(index) + done) / Double(entries.count))
              }
              if let item = entry.shelfID, let current = self.shelfProgress[item] {
                let value = (Double(entry.index) + done) / Double(entry.count)
                if Int(value * 100) > Int(current * 100) { self.shelfProgress[item] = value }
              }
            }
          }
          let file = URL(fileURLWithPath: source.filename)
          links.append(CloudShareService.linkText(
            for: url, fileURL: file, format: config.clipboard == .markdown ? .markdown : .url,
            isImage: UTType(filenameExtension: file.pathExtension)?.conforms(to: .image) == true
          ))
        } catch {
          failure = error
        }
      }
      guard !Task.isCancelled else { return }
      DiagnosticLogger.shared.log(failure == nil ? .info : .warning, .cloud, "COS upload finished", context: [
        "source": origin, "succeeded": String(links.count), "failed": String(entries.count - links.count)
      ])
      if latest == id, !links.isEmpty { lastLinks = links.joined(separator: "\n") }
      if let failure {
        notify(L10n.COS.failed + " · " + failure.localizedDescription, false)
      } else if latest == id, let lastLinks {
        // A late network response must never overwrite a more recent copy.
        let shouldCopy = config.clipboard != .keepImage && pasteboardCount() == changeCount
        if shouldCopy { copyText(lastLinks) }
        notify(shouldCopy ? L10n.COS.copied : L10n.COS.uploaded, true)
      }
    }
    pending[id] = task
    return task
  }

  private enum FileError: LocalizedError {
    case notRegular
    var errorDescription: String? { L10n.COS.regularFiles }
  }

  @concurrent
  nonisolated static func send(
    _ source: Source, config: TencentCOSConfiguration, credentials: TencentCOSCredentials, date: Date,
    progress: @escaping Progress
  ) async throws -> URL {
    let ext = (source.filename as NSString).pathExtension
    let contentType = UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
    let client = TencentCOSClient()
    switch source {
    case .file(let url):
      let md5 = try TencentCOSClient.fileMD5(at: url)
      let key = try config.objectKey(filename: source.filename, md5: md5, date: date)
      let link = try config.publicURL(for: key)
      try await client.upload(
        fileURL: url, md5: md5, contentType: contentType, objectKey: key,
        bucket: config.bucket, region: config.region, secretID: credentials.secretID,
        secretKey: credentials.secretKey, sessionToken: credentials.sessionToken, progress: progress
      )
      return link
    case .rendered(let data, _):
      let key = try config.objectKey(filename: source.filename, data: data, date: date)
      let link = try config.publicURL(for: key)
      try await client.upload(
        data: data, contentType: contentType, objectKey: key,
        bucket: config.bucket, region: config.region, secretID: credentials.secretID,
        secretKey: credentials.secretKey, sessionToken: credentials.sessionToken, progress: progress
      )
      return link
    }
  }
}
