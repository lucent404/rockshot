//
//  AppToastManager.swift
//  Rockshot
//
//  [INPUT]: AppKit NSPanel、SwiftUI、CaptureChromeWindowRegistry
//  [OUTPUT]: AppToastManager、AppToastStyle、AppToastPosition、AppToastVariant、AppToastHandle
//  [POS]: 全局非抢焦点轻提示。右上角的独立上传面板按句柄更新进度，不会被复制提示替换。
//  [PROTOCOL]: 变更时更新此头部，然后检查 CLAUDE.md
//

import AppKit
import Combine
import SwiftUI

enum AppToastStyle: Equatable {
  case info
  case success
  case warning
  case error

  var iconName: String {
    switch self {
    case .info: return "info.circle.fill"
    case .success: return "checkmark.circle.fill"
    case .warning: return "exclamationmark.triangle.fill"
    case .error: return "xmark.octagon.fill"
    }
  }

  /// Vibrant gradient tints per severity — provides visual distinction on the neutral background.
  var iconGradientColors: [Color] {
    switch self {
    case .info: return [Color.blue, Color.cyan]
    case .success: return [Color.green, Color.mint]
    case .warning: return [Color.orange, Color.yellow]
    case .error: return [Color.red, Color.pink]
    }
  }

  // MARK: - Appearance-adaptive colors (inverted from system theme)

  /// Neutral background — dark on Light mode, light on Dark mode.
  var backgroundColor: NSColor {
    NSColor(name: nil) { appearance in
      if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
        return NSColor(srgbRed: 0.96, green: 0.96, blue: 0.97, alpha: 0.97)
      } else {
        return NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 0.97)
      }
    }
  }

  var borderColor: NSColor {
    NSColor(name: nil) { appearance in
      if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
        return NSColor(srgbRed: 0.82, green: 0.82, blue: 0.84, alpha: 0.25)
      } else {
        return NSColor(srgbRed: 0.30, green: 0.30, blue: 0.32, alpha: 0.35)
      }
    }
  }

  var textColor: NSColor {
    NSColor(name: nil) { appearance in
      if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
        return NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1.0)
      } else {
        return NSColor(srgbRed: 0.96, green: 0.96, blue: 0.97, alpha: 1.0)
      }
    }
  }
}

enum AppToastPosition: Equatable {
  case topCenter
  case bottomCenter
  case topRight
}

enum AppToastIconMode: Equatable {
  case symbol
  case spinner
}

enum AppToastVariant: Equatable {
  case regular
  case compact

  var iconFontSize: CGFloat {
    switch self {
    case .regular: return 15
    case .compact: return 12
    }
  }

  var textFontSize: CGFloat {
    switch self {
    case .regular: return 13
    case .compact: return 11
    }
  }

  var horizontalPadding: CGFloat {
    switch self {
    case .regular: return 16
    case .compact: return 12
    }
  }

  var verticalPadding: CGFloat {
    switch self {
    case .regular: return 10
    case .compact: return 7
    }
  }

  var contentSpacing: CGFloat {
    switch self {
    case .regular: return 10
    case .compact: return 7
    }
  }

  var minWidth: CGFloat {
    switch self {
    case .regular: return 90
    case .compact: return 64
    }
  }

  var minHeight: CGFloat {
    switch self {
    case .regular: return 40
    case .compact: return 30
    }
  }

  var cornerRadius: CGFloat {
    switch self {
    case .regular: return 14
    case .compact: return 10
    }
  }

  var lineLimit: Int {
    switch self {
    case .regular: return 3
    case .compact: return 2
    }
  }

  var textWeight: Font.Weight {
    switch self {
    case .regular: return .medium
    case .compact: return .medium
    }
  }

  var measurementWeight: NSFont.Weight {
    switch self {
    case .regular: return .medium
    case .compact: return .medium
    }
  }
}

struct AppToastHandle {
  fileprivate let id: UUID
}

private struct AppToastPresentation: Equatable {
  let message: String
  let style: AppToastStyle
  let variant: AppToastVariant
  let iconMode: AppToastIconMode
  let actionTitle: String?
  var progress: Double?
}

@MainActor
private final class AppToastViewModel: ObservableObject {
  @Published private(set) var presentation: AppToastPresentation
  var onAction: (@MainActor () -> Void)?

  init(presentation: AppToastPresentation) {
    self.presentation = presentation
  }

  func update(_ presentation: AppToastPresentation, animated: Bool) {
    if animated {
      withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
        self.presentation = presentation
      }
    } else {
      self.presentation = presentation
    }
  }
}

@MainActor
final class AppToastManager {
  static let shared = AppToastManager()
  // Uploads outlive ordinary copy and capture notifications.
  static let uploads = AppToastManager()

  private var panel: NSPanel?
  private var viewModel: AppToastViewModel?
  private var dismissTask: Task<Void, Never>?
  private var idleReclaimTask: Task<Void, Never>?
  private var activePresentationID = UUID()
  private var activePosition: AppToastPosition = .bottomCenter

  private init() {}

  #if DEBUG
    var panelForTesting: NSPanel? { panel }
    var progressForTesting: Double? { viewModel?.presentation.progress }
  #endif

  /// A toast is a Rockshot app window: captures leave it out by window ID (the
  /// scrolling-capture hint was once stitched into the top of a captured page),
  /// and recorders see it only when an "Include Rockshot" pref is on.
  static func makeToastPanel(contentRect: NSRect) -> NSPanel {
    let panel = NSPanel(
      contentRect: contentRect,
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    panel.level = .statusBar
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.hidesOnDeactivate = false
    panel.ignoresMouseEvents = true
    CaptureChromeWindowRegistry.configureAppWindow(panel)
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    return panel
  }

  @discardableResult
  func show(
    message: String,
    style: AppToastStyle = .error,
    position: AppToastPosition = .bottomCenter,
    duration: TimeInterval? = 2.5,
    variant: AppToastVariant = .regular,
    iconMode: AppToastIconMode = .symbol,
    progress: Double? = nil,
    actionTitle: String? = nil,
    action: (@MainActor () -> Void)? = nil
  ) -> AppToastHandle? {
    let handle = AppToastHandle(id: UUID())
    guard present(
      message: message,
      style: style,
      position: position,
      duration: duration,
      variant: variant,
      iconMode: iconMode,
      progress: progress,
      actionTitle: action != nil ? actionTitle : nil,
      action: action,
      presentationID: handle.id
    ) else {
      return nil
    }
    return handle
  }

  /// Updating the bar must not resize the panel, restart its animation or
  /// resurrect a toast that has already been replaced.
  func updateProgress(_ handle: AppToastHandle, fraction: Double) {
    guard handle.id == activePresentationID, let viewModel,
      let previous = viewModel.presentation.progress, fraction.isFinite else { return }
    var presentation = viewModel.presentation
    let value = min(1, max(0, fraction))
    guard Int(value * 100) > Int(previous * 100) else { return }
    presentation.progress = value
    viewModel.update(presentation, animated: false)
  }

  func update(
    _ handle: AppToastHandle,
    message: String,
    style: AppToastStyle,
    position: AppToastPosition? = nil,
    duration: TimeInterval? = 2.5,
    variant: AppToastVariant? = nil,
    iconMode: AppToastIconMode = .symbol
  ) {
    guard handle.id == activePresentationID else { return }
    let resolvedVariant = variant ?? viewModel?.presentation.variant ?? .regular
    let resolvedPosition = position ?? activePosition
    _ = present(
      message: message,
      style: style,
      position: resolvedPosition,
      duration: duration,
      variant: resolvedVariant,
      iconMode: iconMode,
      actionTitle: nil,
      action: nil,
      presentationID: handle.id
    )
  }

  func dismiss(_ handle: AppToastHandle) {
    guard handle.id == activePresentationID else { return }
    dismissTask?.cancel()
    dismissTask = nil
    dismissIfNeeded(presentationID: handle.id)
  }

  private func present(
    message: String,
    style: AppToastStyle,
    position: AppToastPosition,
    duration: TimeInterval?,
    variant: AppToastVariant,
    iconMode: AppToastIconMode,
    progress: Double? = nil,
    actionTitle: String?,
    action: (@MainActor () -> Void)?,
    presentationID: UUID
  ) -> Bool {
    let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    let cleanActionTitle = actionTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
    let effectiveActionTitle = (cleanActionTitle?.isEmpty == false && action != nil) ? cleanActionTitle : nil
    guard let frame = frameForToast(
      message: trimmed,
      actionTitle: effectiveActionTitle,
      position: position,
      variant: variant,
      hasProgress: progress != nil
    ) else { return false }

    dismissTask?.cancel()
    dismissTask = nil
    idleReclaimTask?.cancel()
    idleReclaimTask = nil
    activePresentationID = presentationID
    activePosition = position

    let presentation = AppToastPresentation(
      message: trimmed,
      style: style,
      variant: variant,
      iconMode: iconMode,
      actionTitle: effectiveActionTitle,
      progress: progress.map { $0.isFinite ? min(1, max(0, $0)) : 0 }
    )
    let viewModel = resolveViewModel(for: presentation)
    if let action, effectiveActionTitle != nil {
      viewModel.onAction = { [weak self] in
        self?.dismissTask?.cancel()
        self?.dismissTask = nil
        self?.dismissIfNeeded(presentationID: presentationID)
        action()
      }
    } else {
      viewModel.onAction = nil
    }
    let isExistingPanelVisible = panel?.isVisible == true

    if let panel {
      panel.ignoresMouseEvents = (effectiveActionTitle == nil)
      if !panel.isVisible {
        // The panel is reused across toasts; pick up "Include Rockshot" pref changes.
        CaptureChromeWindowRegistry.configureAppWindow(panel)
        panel.setFrame(frame, display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
      } else if panel.frame != frame {
        panel.setFrame(frame, display: true, animate: position != .topRight)
      }
    } else {
      let newPanel = Self.makeToastPanel(contentRect: frame)
      newPanel.ignoresMouseEvents = (effectiveActionTitle == nil)
      let host = NSHostingView(rootView: AppToastView(viewModel: viewModel))
      // AppKit owns the frame. Letting SwiftUI also derive the window's min/max
      // size during progress → result can cause a fatal constraint loop on macOS 27.
      host.sizingOptions = []
      host.frame = NSRect(origin: .zero, size: frame.size)
      newPanel.contentView = host
      newPanel.alphaValue = 0
      newPanel.orderFrontRegardless()
      panel = newPanel
    }

    viewModel.update(presentation, animated: isExistingPanelVisible && position != .topRight)

    if let panel {
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.16
        panel.animator().alphaValue = 1
      }
    }

    guard let duration else { return true }

    dismissTask = Task { [weak self] in
      let delay = max(0.8, duration)
      try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
      self?.dismissIfNeeded(presentationID: presentationID)
    }
    return true
  }

  private func resolveViewModel(for presentation: AppToastPresentation) -> AppToastViewModel {
    if let viewModel {
      return viewModel
    }

    let newViewModel = AppToastViewModel(presentation: presentation)
    viewModel = newViewModel
    return newViewModel
  }

  private func dismissIfNeeded(presentationID: UUID) {
    guard presentationID == activePresentationID else { return }
    guard let panel else { return }

    NSAnimationContext.runAnimationGroup({ context in
      context.duration = 0.16
      panel.animator().alphaValue = 0
    }, completionHandler: { [weak self] in
      // A toast presented during the fade reuses this panel and must stay up.
      MainActor.assumeIsolated {
        guard presentationID == self?.activePresentationID else { return }
        panel.orderOut(nil)
        self?.scheduleIdlePanelReclaim()
      }
    })
  }

  func reclaimIdlePanelIfNeeded() {
    guard panel?.isVisible != true else { return }
    idleReclaimTask?.cancel()
    idleReclaimTask = nil
    panel?.contentView = nil
    panel?.close()
    panel = nil
    viewModel = nil
  }

  private func scheduleIdlePanelReclaim() {
    idleReclaimTask?.cancel()
    idleReclaimTask = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: 8_000_000_000)
      guard let self, !Task.isCancelled else { return }
      self.reclaimIdlePanelIfNeeded()
    }
  }

  private func frameForToast(
    message: String,
    actionTitle: String?,
    position: AppToastPosition,
    variant: AppToastVariant,
    hasProgress: Bool
  ) -> CGRect? {
    guard let screen = targetScreen() else { return nil }
    let visibleFrame = screen.visibleFrame
    let maxWidth = min(620, visibleFrame.width - 32)
    let size: CGSize
    if position == .topRight {
      // Keep the same footprint for progress, completion and error messages.
      size = CGSize(width: min(344, maxWidth), height: 72)
    } else if hasProgress {
      size = CGSize(width: min(320, maxWidth), height: 62)
    } else {
      size = measuredToastSize(for: message, actionTitle: actionTitle, maxWidth: maxWidth, variant: variant)
    }

    let x = visibleFrame.midX - size.width / 2
    let y: CGFloat
    switch position {
    case .topCenter:
      y = visibleFrame.maxY - size.height - 36
    case .bottomCenter:
      y = visibleFrame.minY + 36
    case .topRight:
      return CGRect(
        x: visibleFrame.maxX - size.width - 16, y: visibleFrame.maxY - size.height - 16,
        width: size.width, height: size.height
      )
    }

    return CGRect(x: x, y: y, width: size.width, height: size.height)
  }

  private func measuredToastSize(
    for message: String,
    actionTitle: String?,
    maxWidth: CGFloat,
    variant: AppToastVariant
  ) -> CGSize {
    let font = NSFont.systemFont(ofSize: variant.textFontSize, weight: variant.measurementWeight)
    let iconFrameWidth = variant.iconFontSize + 8
    var actionWidth: CGFloat = 0
    if let actionTitle, !actionTitle.isEmpty {
      let btnFont = NSFont.systemFont(ofSize: max(11, variant.textFontSize - 1), weight: .semibold)
      let btnBounds = NSAttributedString(string: actionTitle, attributes: [.font: btnFont])
        .boundingRect(with: NSSize(width: 220, height: 40), options: [.usesLineFragmentOrigin])
      actionWidth = ceil(btnBounds.width) + 24 + variant.contentSpacing
    }
    let horizontalChrome = (variant.horizontalPadding * 2) + iconFrameWidth + variant.contentSpacing + actionWidth
    let maxTextWidth = max(120, maxWidth - horizontalChrome)
    let attributed = NSAttributedString(string: message, attributes: [.font: font])
    let textBounds = attributed.boundingRect(
      with: NSSize(width: maxTextWidth, height: CGFloat.greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading]
    )
    let width = min(maxWidth, max(variant.minWidth, ceil(textBounds.width + 2) + horizontalChrome))
    let height = max(variant.minHeight, ceil(textBounds.height) + (variant.verticalPadding * 2))
    return CGSize(width: width, height: height)
  }

  private func targetScreen() -> NSScreen? {
    let mouseLocation = NSEvent.mouseLocation
    if let hovered = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) }) {
      return hovered
    }
    return NSScreen.main ?? NSScreen.screens.first
  }
}

private struct AppToastView: View {
  @ObservedObject var viewModel: AppToastViewModel
  @State private var appeared = false

  var body: some View {
    let presentation = viewModel.presentation

    HStack(alignment: .center, spacing: variant.contentSpacing) {
      AppToastIconView(presentation: presentation)

      if let progress = presentation.progress {
        AppToastProgressView(message: presentation.message, progress: progress)
      } else {
        Text(presentation.message)
          .font(.system(size: presentation.variant.textFontSize, weight: presentation.variant.textWeight))
          .foregroundColor(.primary)
          .lineLimit(presentation.variant.lineLimit)
          .multilineTextAlignment(.leading)
      }

      if let actionTitle = presentation.actionTitle {
        Button {
          viewModel.onAction?()
        } label: {
          Text(actionTitle)
            .font(.system(size: max(11, presentation.variant.textFontSize - 1), weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule(style: .continuous).fill(Color.accentColor))
        }
        .buttonStyle(.plain)
      }
    }
    .padding(.horizontal, presentation.variant.horizontalPadding)
    .padding(.vertical, presentation.variant.verticalPadding)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: presentation.variant.cornerRadius, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: presentation.variant.cornerRadius, style: .continuous)
        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
    )
    .scaleEffect(appeared ? 1.0 : 0.95)
    .opacity(appeared ? 1.0 : 0.0)
    .onAppear {
      withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
        appeared = true
      }
    }
  }

  private var variant: AppToastVariant {
    viewModel.presentation.variant
  }
}

struct AppToastProgressView: View {
  let message: String
  let progress: Double

  var body: some View {
    VStack(spacing: 5) {
      HStack(spacing: 8) {
        Text(message)
          .lineLimit(1)
          .truncationMode(.middle)
        Spacer(minLength: 0)
        Text("\(Int(progress * 100))%")
          .foregroundStyle(.secondary)
          .monospacedDigit()
          .fixedSize()
      }
      .font(.system(size: 12, weight: .medium))
      // An inactive, non-key NSPanel otherwise renders NSProgressIndicator gray.
      Capsule()
        .fill(Color.secondary.opacity(0.16))
        .overlay {
          GeometryReader { geometry in
            Capsule()
              .fill(progress >= 1 ? Color.green : Color.blue)
              .frame(width: geometry.size.width * progress)
          }
        }
        .frame(height: 5)
        .accessibilityHidden(true)
    }
  }
}

private struct AppToastIconView: View {
  let presentation: AppToastPresentation

  var body: some View {
    ZStack {
      switch presentation.iconMode {
      case .symbol:
        Image(systemName: presentation.style.iconName)
          .font(.system(size: presentation.variant.iconFontSize, weight: .semibold))
          .foregroundStyle(
            LinearGradient(
              colors: presentation.style.iconGradientColors,
              startPoint: .topLeading,
              endPoint: .bottomTrailing
            )
          )
          .transition(.scale(scale: 0.82).combined(with: .opacity))
      case .spinner:
        AppToastSpinnerView(
          colors: presentation.style.iconGradientColors,
          size: presentation.variant.iconFontSize + 4
        )
        .transition(.scale(scale: 0.82).combined(with: .opacity))
      }
    }
    .frame(width: presentation.variant.iconFontSize + 8, height: presentation.variant.iconFontSize + 8)
  }
}

private struct AppToastSpinnerView: View {
  let colors: [Color]
  let size: CGFloat

  @State private var isSpinning = false

  var body: some View {
    Circle()
      .trim(from: 0.18, to: 1)
      .stroke(
        AngularGradient(
          gradient: Gradient(colors: colors.map { $0.opacity(0.15) } + [colors.last ?? .cyan]),
          center: .center
        ),
        style: StrokeStyle(lineWidth: max(2, size * 0.15), lineCap: .round)
      )
      .frame(width: size, height: size)
      .rotationEffect(.degrees(isSpinning ? 360 : 0))
      .onAppear {
        guard !isSpinning else { return }
        withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) {
          isSpinning = true
        }
      }
  }
}
