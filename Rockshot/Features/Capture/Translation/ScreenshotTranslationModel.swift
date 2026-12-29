//
//  ScreenshotTranslationModel.swift
//  Rockshot
//
//  One local OCR pass per image. Only text from the selected regions goes
//  to the active translator. A different target can reuse the same layout.
//

import AppKit
import Combine
import Translation

/// Default presentation mode for Snip Translate (`⇧⌘1`).
nonisolated enum TranslateCapturePresentation: String, CaseIterable, Identifiable, Sendable {
  case textCard
  case inPlaceImage

  var id: String { rawValue }
  static let defaultValue: TranslateCapturePresentation = .textCard

  static func current(defaults: UserDefaults = .standard) -> TranslateCapturePresentation {
    guard let raw = defaults.string(forKey: PreferencesKeys.translateCapturePresentation),
          let value = TranslateCapturePresentation(rawValue: raw) else {
      return defaultValue
    }
    return value
  }
}

/// Pure routing decision for one Snip Translate capture.
/// Holding Option at mouse-up temporarily flips between Text Card and In-Place Image.
nonisolated enum TranslateCapturePolicy {
  static func resolve(
    presentation: TranslateCapturePresentation,
    optionModifierHeld: Bool
  ) -> TranslateCapturePresentation {
    guard optionModifierHeld else { return presentation }
    switch presentation {
    case .textCard: return .inPlaceImage
    case .inPlaceImage: return .textCard
    }
  }
}

/// Duplicate labels share a request. A missing result must leave a hole,
/// never shift the next translation into the wrong part of the image.
struct ScreenshotTranslationBatch {
  let requests: [String]
  private let sources: [String]
  private let cached: [String: String]

  init(_ texts: [String], cached: [String: String] = [:]) {
    var seen = Set<String>()
    sources = texts
    self.cached = cached
    requests = texts.filter { cached[$0] == nil && seen.insert($0).inserted }
  }

  func resolved(_ results: [String?]) -> [String?] {
    var lookup = cached
    for (key, value) in zip(requests, results) {
      guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { continue }
      lookup[key] = text
    }
    return sources.map { lookup[$0] }
  }
}

@MainActor
final class ScreenshotTranslationModel: ObservableObject {
  enum Phase: Equatable {
    case recognizing
    case translating
    case ready(missing: Int)
    case nothingToTranslate
    case failed(String)
  }

  struct AppleRequest: Identifiable {
    let id: UUID
    let batch: ScreenshotTranslationBatch
    let source: Locale.Language?
    let target: Locale.Language
  }

  typealias Detector = @MainActor (NSImage) async throws -> TranslationOverlay
  typealias RemoteRunner = @MainActor (
    RemoteTranslationEngine, [String], TranslationLanguage, @escaping @MainActor ([String?]) -> Void
  ) async throws -> BlockTranslationOutput

  let original: NSImage
  let sourceAppName: String?
  let resolver: TranslationEngineResolver
  @Published var isPinned: Bool
  @Published var showsOriginal = false
  @Published private(set) var phase: Phase = .recognizing
  // Intermediate frames are display-only. Never copy or cache an incomplete translation.
  @Published private(set) var preview: NSImage?
  @Published private(set) var translated: NSImage?
  @Published private(set) var translatedText = ""
  @Published private(set) var engine: TranslationEngineSelection
  @Published private(set) var target: TranslationLanguage
  @Published private(set) var appleRequest: AppleRequest?
  private let defaults: UserDefaults
  private let detect: Detector
  private let remoteRunner: RemoteRunner
  private var overlay: TranslationOverlay?
  private var selection: TranslationLanguage?
  private var task: Task<Void, Never>?
  private var previewTask: Task<Void, Never>?
  private var pendingPreview: [String?]?
  private var generation = UUID()
  // A session-local cache also lets a retry request only missing blocks.
  private var cache: [TranslationEngineSelection: [TranslationLanguage: [String: String]]] = [:]

  init(
    image: NSImage,
    sourceAppName: String? = nil,
    isPinned: Bool = false,
    defaults: UserDefaults = .standard,
    detect: Detector? = nil,
    remoteRunner: RemoteRunner? = nil
  ) {
    original = image
    self.sourceAppName = sourceAppName
    self.isPinned = isPinned
    self.defaults = defaults
    self.detect = detect ?? { image in
      try await TranslationOverlay.detect(
        in: image, languageIdentifier: AppLanguageManager.shared.activeOCRLanguageIdentifier
      )
    }
    self.remoteRunner = remoteRunner ?? { engine, texts, language, progress in
      try await RemoteBlockTranslator(engine: engine).translate(texts, to: language, onProgress: progress)
    }
    let resolver = TranslationEngineResolver(defaults: defaults)
    self.resolver = resolver
    // A single rendering only needs one engine, even with parallel text cards enabled.
    engine = resolver.enabledSelections().first ?? resolver.storedSelection()
    target = TranslationLanguage.storedTarget(defaults: defaults) ?? TranslationLanguage.resolvedPrimary(defaults: defaults)
  }

  var sourceText: String { overlay?.sourceText ?? "" }
  var displayedImage: NSImage { showsOriginal ? original : (translated ?? preview ?? original) }

  func select(target: TranslationLanguage?) {
    guard selection != target else { return }
    selection = target
    start()
  }

  func select(engine: TranslationEngineSelection) {
    guard self.engine != engine else { return }
    self.engine = engine
    start()
  }

  func cancel() {
    generation = UUID()
    task?.cancel()
    task = nil
    stopPreview()
    preview = nil
    appleRequest = nil
  }

  func start() {
    cancel()
    translated = nil
    translatedText = ""
    showsOriginal = false
    phase = overlay == nil ? .recognizing : .translating
    let id = generation
    task = Task { [weak self] in
      guard let self else { return }
      do {
        if overlay == nil {
          let recognized = try await detect(original)
          guard generation == id, !Task.isCancelled else { return }
          overlay = recognized
        }
        guard let overlay else { return }
        target = selection ?? TranslationLanguage.resolveEffectiveTarget(for: overlay.sourceText, defaults: defaults)
        let texts = overlay.texts(for: target)
        guard !texts.isEmpty else {
          phase = .nothingToTranslate
          return
        }
        phase = .translating
        let batch = ScreenshotTranslationBatch(texts, cached: cache[engine]?[target] ?? [:])
        if batch.requests.isEmpty {
          try await render([], batch: batch, id: id)
          return
        }
        switch resolver.resolve(engine) {
        case .remote(let remote):
          let output = try await remoteRunner(remote, batch.requests, target) { [weak self] partial in
            self?.queuePreview(partial, batch: batch, id: id)
          }
          guard id == generation, !Task.isCancelled else { return }
          stopPreview()
          try await render(output.texts, batch: batch, id: id)
        case .apple:
          let detected = TranslationSourceLanguageDetector.detect(texts.joined(separator: "\n"))
          let source = TranslationLanguage.language(for: detected)?.localeLanguage
          // Leave ambiguous fragments to Apple's own detector.
          appleRequest = AppleRequest(
            id: id, batch: batch,
            source: source?.languageCode == target.localeLanguage.languageCode ? nil : source,
            target: target.localeLanguage
          )
        case .unavailable:
          phase = .failed(L10n.Translate.requiresMacOS15Title)
        }
      } catch {
        guard id == generation, !Task.isCancelled else { return }
        stopPreview()
        preview = nil
        phase = .failed(error.localizedDescription)
      }
    }
  }

  /// Keep one background render in flight and coalesce faster token updates.
  /// The original OCR layout is reused even when results arrive out of order.
  private func queuePreview(_ partial: [String?], batch: ScreenshotTranslationBatch, id: UUID) {
    guard generation == id, phase == .translating, let overlay else { return }
    pendingPreview = partial
    guard previewTask == nil else { return }
    previewTask = Task { [weak self] in
      guard let self else { return }
      defer { if generation == id, !Task.isCancelled { previewTask = nil } }
      while generation == id, !Task.isCancelled, let latest = pendingPreview {
        pendingPreview = nil
        let mapped = batch.resolved(latest)
        guard let image = try? await overlay.render(mapped, target: target),
              generation == id, !Task.isCancelled else { return }
        preview = image
        try? await Task.sleep(for: .milliseconds(90))
      }
    }
  }

  private func stopPreview() {
    previewTask?.cancel()
    previewTask = nil
    pendingPreview = nil
  }

  @available(macOS 15.0, *)
  func runApple(_ request: AppleRequest, session: TranslationSession) async {
    guard generation == request.id else { return }
    defer { if generation == request.id { appleRequest = nil } }
    do {
      let output = try await AppleBlockTranslator.run(request.batch.requests, session: session)
      try await render(output.texts, batch: request.batch, id: request.id)
    } catch {
      guard generation == request.id else { return }
      phase = .failed(TranslationCardView.message(for: AppleTranslationRunner.failure(from: error)))
    }
  }

  private func render(_ results: [String?], batch: ScreenshotTranslationBatch, id: UUID) async throws {
    guard id == generation, !Task.isCancelled, let overlay else { return }
    let mapped = batch.resolved(results)
    let available = mapped.compactMap { $0 }
    guard !available.isEmpty else { throw RemoteOCRError.invalidResponse }
    for (source, text) in zip(batch.requests, results) {
      if let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
        cache[engine, default: [:]][target, default: [:]][source] = text
      }
    }
    let output = try await overlay.render(mapped, target: target)
    guard id == generation, !Task.isCancelled else { return }
    translatedText = available.joined(separator: "\n")
    translated = output
    preview = nil
    phase = .ready(missing: mapped.count - available.count)
  }
}
