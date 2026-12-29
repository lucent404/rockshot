//
//  ScreenshotTranslationView.swift
//  Rockshot
//
//  The toolbar and actions sit outside the captured pixels. A screen snip
//  stays at its original size and position whenever there is enough space.
//

import SwiftUI
import Translation

struct ScreenshotTranslationGeometry {
  static let barHeight: CGFloat = 44
  let frame: CGRect
  let displaySize: CGSize
  let imageFrame: CGRect
  let toolbarFrame: CGRect
  let footerFrame: CGRect
  var horizontalOffset: CGFloat { imageFrame.midX - frame.midX }
  var coversImage: Bool { toolbarFrame.intersects(imageFrame) || footerFrame.intersects(imageFrame) }

  init(image: CGSize, anchor: CGRect, visible: CGRect, atSelection: Bool) {
    let available = visible.insetBy(dx: 10, dy: 10)
    let height = Self.barHeight
    if atSelection {
      // Screen coordinates are in points, independently of the bitmap's Retina scale.
      // Move the controls at display edges, never the selected pixels.
      displaySize = anchor.size
      imageFrame = anchor
    } else {
      let maxHeight = max(1, available.height - 2 * height)
      let fit = min(1, available.width / max(1, image.width))
      let scale = image.height * fit > maxHeight * 1.5 ? fit : min(fit, maxHeight / max(1, image.height))
      displaySize = CGSize(width: image.width * scale, height: image.height * scale)
      let viewport = min(maxHeight, max(48, displaySize.height))
      imageFrame = CGRect(
        x: visible.midX - displaySize.width / 2, y: visible.midY - viewport / 2,
        width: displaySize.width, height: viewport
      )
    }

    let width = min(484, available.width)
    let x = min(max(imageFrame.midX - width / 2, available.minX), available.maxX - width)
    let above = available.maxY - imageFrame.maxY
    let below = imageFrame.minY - available.minY
    var topY = min(imageFrame.maxY, available.maxY - height)
    var bottomY = max(imageFrame.minY - height, available.minY)
    if above < height, below >= 2 * height {
      topY = imageFrame.minY - height
      bottomY = topY - height
    } else if below < height, above >= 2 * height {
      bottomY = imageFrame.maxY
      topY = bottomY + height
    }
    toolbarFrame = CGRect(x: x, y: topY, width: width, height: height)
    footerFrame = CGRect(x: x, y: bottomY, width: width, height: height)
    frame = imageFrame.union(toolbarFrame).union(footerFrame)
  }

  /// Convert bottom-left screen coordinates to top-left SwiftUI coordinates.
  func position(of rect: CGRect) -> CGPoint {
    CGPoint(x: rect.midX - frame.minX, y: frame.maxY - rect.midY)
  }
}

struct ScreenshotTranslationView: View {
  @ObservedObject var model: ScreenshotTranslationModel
  let layout: ScreenshotTranslationGeometry
  let onClose: () -> Void
  let onTogglePin: () -> Void
  let onResnip: () -> Void
  let onOpenSettings: () -> Void
  let onTextMode: () -> Void
  let onCopyImage: () -> Void

  @State private var zoom: CGFloat = 1
  @State private var pinching: CGFloat = 1
  @State private var copiedText = false
  @State private var controlsHidden = false

  var body: some View {
    ZStack(alignment: .topLeading) {
      canvas
        .frame(width: layout.imageFrame.width, height: layout.imageFrame.height)
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture {
          // A full-height snip can leave no room outside the pixels.
          if layout.coversImage { controlsHidden.toggle() }
        }
        .position(layout.position(of: layout.imageFrame))
      if !controlsHidden {
        floatingBar(toolbar, at: layout.toolbarFrame)
        floatingBar(footer, at: layout.footerFrame)
      }
    }
    .frame(width: layout.frame.width, height: layout.frame.height)
    .background {
      if #available(macOS 15.0, *), let request = model.appleRequest {
        Color.clear
          .frame(width: 1, height: 1)
          .translationTask(TranslationSession.Configuration(source: request.source, target: request.target)) { @MainActor session in
            await model.runApple(request, session: session)
          }
          .id(request.id)
      }
    }
    .ignoresSafeArea()
    .onExitCommand(perform: onClose)
    .onChange(of: model.phase) { phase in
      if case .failed = phase { controlsHidden = false }
    }
  }

  private func floatingBar(_ content: some View, at rect: CGRect) -> some View {
    content
      .frame(width: rect.width - 6, height: rect.height - 6)
      .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
      .overlay {
        RoundedRectangle(cornerRadius: 13, style: .continuous)
          .strokeBorder(.primary.opacity(0.13))
          .allowsHitTesting(false)
      }
      .shadow(color: .black.opacity(0.16), radius: 2, y: 1)
      .position(layout.position(of: rect))
  }

  private var toolbar: some View {
    HStack(spacing: 8) {
      TranslationIconPillButton(
        systemName: "pin", activeSystemName: "pin.fill", isActive: model.isPinned,
        tipText: model.isPinned ? L10n.Translate.unpinWindowTip : L10n.Translate.pinWindowTip, action: onTogglePin
      )
      targetMenu
      engineMenu
      Spacer(minLength: 0)
      TranslationIconPillButton(systemName: "doc.text", tipText: L10n.Translate.imageTextMode, action: onTextMode)
        .disabled(model.sourceText.isEmpty)
        .opacity(model.sourceText.isEmpty ? 0.4 : 1)
      TranslationIconPillButton(systemName: "viewfinder", tipText: L10n.Translate.resnipTip, action: onResnip)
      TranslationIconPillButton(systemName: "gearshape", tipText: L10n.Translate.settingsTip, action: onOpenSettings)
      TranslationIconPillButton(systemName: "xmark", tipText: L10n.Translate.closeTip, action: onClose)
    }
    .padding(.horizontal, 10)
  }

  private var targetMenu: some View {
    Menu {
      Button(L10n.Translate.autoDetectSource) { model.select(target: nil) }
      Divider()
      ForEach(TranslationLanguage.all) { lang in
        Button { model.select(target: lang) } label: {
          if model.target == lang { Label(lang.displayName, systemImage: "checkmark") }
          else { Text(lang.displayName) }
        }
      }
    } label: {
      Label(model.target.displayName, systemImage: "character.bubble")
        .lineLimit(1)
    }
    .fixedSize()
    .tip(L10n.Translate.targetLanguageLabel)
  }

  private var engines: [TranslationEngineSelection] {
    var items = model.resolver.enabledSelections()
    var choices: [TranslationEngineSelection] = [.freeGoogle, .freeBilibili]
    if TranslationEngineResolver.systemSupportsAppleTranslation { choices.append(.builtIn) }
    choices += model.resolver.availableCustomModels().map { .custom($0.id) }
    choices.append(.followGlobalDefault)
    for value in choices where !items.contains(value) { items.append(value) }
    return items
  }

  private var engineLabel: String {
    switch model.engine {
    case .freeGoogle: "Google"
    case .builtIn: "Apple"
    default: model.resolver.shortDisplayName(for: model.engine)
    }
  }

  private var engineMenu: some View {
    Menu {
      ForEach(engines, id: \.persistedValue) { engine in
        Button { model.select(engine: engine) } label: {
          let name = model.resolver.displayName(for: engine)
          if model.engine == engine { Label(name, systemImage: "checkmark") }
          else { Text(name) }
        }
      }
      Divider()
      Button(L10n.Translate.imageTextMode, action: onTextMode).disabled(model.sourceText.isEmpty)
    } label: {
      Text(engineLabel).lineLimit(1)
    }
    .frame(maxWidth: 146)
    .tip(model.resolver.displayName(for: model.engine))
  }

  private var canvas: some View {
    let scale = min(6, max(0.25, zoom * pinching))
    let image = Image(nsImage: model.displayedImage)
      .resizable()
      .interpolation(.high)
      .frame(width: layout.displaySize.width * scale, height: layout.displaySize.height * scale)
    return Group {
      if scale == 1, layout.displaySize == layout.imageFrame.size {
        image
      } else {
        ScrollView([.horizontal, .vertical]) {
          image.frame(minWidth: layout.imageFrame.width, minHeight: layout.imageFrame.height)
        }
        .background(.regularMaterial)
      }
    }
    .onTapGesture(count: 2) { zoom = zoom == 1 ? 2 : 1 }
    .simultaneousGesture(
      MagnificationGesture()
        .onChanged { pinching = $0 }
        .onEnded { zoom = min(6, max(0.25, zoom * $0)); pinching = 1 }
    )
  }

  private var footer: some View {
    HStack(spacing: 8) {
      switch model.phase {
      case .recognizing, .translating:
        ProgressView().controlSize(.small)
        Text(model.phase == .recognizing ? L10n.OCR.extractingContent : L10n.Translate.translating)
        Spacer()
        if model.preview != nil {
          TranslationIconPillButton(
            systemName: model.showsOriginal ? "eye.slash" : "eye",
            tipText: model.showsOriginal ? L10n.Translate.imageShowResult : L10n.AnnotateTranslate.showOriginal,
            action: { model.showsOriginal.toggle() }
          )
        }
      case .failed(let message):
        Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
        Text(message).lineLimit(2).tip(message)
        Spacer(minLength: 0)
        Button(L10n.Translate.retry) { model.start() }
      case .nothingToTranslate:
        Text(L10n.Translate.alreadyInTarget(model.target.displayName)).lineLimit(2)
        Spacer()
      case .ready(let missing):
        if missing > 0 {
          Button { model.start() } label: {
            Label("\(missing)", systemImage: "arrow.clockwise")
          }
          .tip(L10n.Translate.imageRetryMissing)
        } else {
          TranslationIconPillButton(systemName: "minus.magnifyingglass", tipText: L10n.VideoEditorTimeline.zoomOut) {
            zoom = max(0.25, zoom / 1.25)
          }
          Button("\(Int((zoom * 100).rounded()))%") { zoom = 1 }
            .buttonStyle(.plain).monospacedDigit().tip(L10n.VideoEditorTimeline.fit)
          TranslationIconPillButton(systemName: "plus.magnifyingglass", tipText: L10n.VideoEditorTimeline.zoomIn) {
            zoom = min(6, zoom * 1.25)
          }
        }
        Spacer(minLength: 0)
        let compare = model.showsOriginal ? L10n.Translate.imageShowResult : L10n.AnnotateTranslate.showOriginal
        Button { model.showsOriginal.toggle() } label: {
          ViewThatFits(in: .horizontal) {
            Label(compare, systemImage: model.showsOriginal ? "eye.slash" : "eye").fixedSize()
            Text(compare).fixedSize()
            Image(systemName: model.showsOriginal ? "eye.slash" : "eye")
          }
        }
        .accessibilityLabel(compare)
        .tip(compare)
        Button(copiedText ? L10n.Translate.copied : L10n.Translate.copyTranslation) {
          TranslationCardPasteboard.copy(model.translatedText)
          copiedText = true
        }
        .task(id: copiedText) {
          guard copiedText else { return }
          try? await Task.sleep(nanoseconds: 1_200_000_000)
          if !Task.isCancelled { copiedText = false }
        }
        Button(L10n.Translate.imageCopy, action: onCopyImage)
          .buttonStyle(.borderedProminent)
          .tip(L10n.Translate.imageCopy + " (⌘↩)")
      }
    }
    .font(.system(size: 12, weight: .medium))
    .padding(.horizontal, 12)
  }
}
