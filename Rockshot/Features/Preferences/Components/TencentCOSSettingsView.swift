import AppKit
import Combine
import SwiftUI

extension TencentCOSAutoUpload {
  var settingsSummary: String {
    let status: String
    if configuration.bucket.isEmpty {
      status = L10n.COS.notConfigured
    } else if !configuration.isEnabled {
      status = L10n.Common.disabled
    } else {
      status = hasWorkflowConflict ? L10n.COS.paused : L10n.Common.enabled
    }
    return L10n.COS.title + " · " + status
  }
}

/// The menu and Preferences edit the same configuration. Keep an open draft
/// intact and don't enable uploads until the user saves valid credentials.
@MainActor
final class TencentCOSSettingsWindow: NSObject, NSWindowDelegate, ObservableObject {
  static let shared = TencentCOSSettingsWindow()
  @Published private var window: NSWindow?
  var isVisible: Bool { window?.isVisible == true }

  func setAutoUploadEnabled(_ enabled: Bool) {
    let service = TencentCOSAutoUpload.shared
    guard !isVisible else { return show() }
    do {
      try service.setEnabled(enabled)
      if enabled && service.hasWorkflowConflict {
        AppToastManager.shared.show(message: L10n.COS.conflict, style: .warning)
      }
    } catch {
      show(enableOnSave: enabled)
    }
  }

  func show(enableOnSave: Bool = false) {
    NSApp.activate(ignoringOtherApps: true)
    if let window {
      window.makeKeyAndOrderFront(nil)
      return
    }
    let height = min(890, (NSScreen.main?.visibleFrame.height ?? 840) - 60)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 610, height: height),
      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false
    )
    window.title = L10n.COS.menu + " · " + L10n.COS.title
    window.appearance = ThemeManager.shared.nsAppearance
    window.isReleasedWhenClosed = false
    window.delegate = self
    window.contentMinSize = NSSize(width: 530, height: 420)
    let view = TencentCOSSettingsView(service: .shared, enableOnSave: enableOnSave) { [weak window] in
      window?.close()
    }
    let host = NSHostingView(rootView: view)
    host.sizingOptions = []
    window.contentView = host
    CaptureChromeWindowRegistry.configureAppWindow(window)
    window.center()
    self.window = window
    window.makeKeyAndOrderFront(nil)
  }

  func windowWillClose(_ notification: Notification) {
    window?.contentView = nil
    window = nil
  }
}

struct TencentCOSSettingsRow: View {
  @ObservedObject private var service = TencentCOSAutoUpload.shared
  @ObservedObject private var editor = TencentCOSSettingsWindow.shared

  var body: some View {
    SettingRow(title: L10n.COS.enable, description: service.settingsSummary, descriptionStyle: .subtitle) {
      Button(L10n.COS.configure) { editor.show() }
      Toggle(L10n.COS.enable, isOn: Binding(
        get: { service.configuration.isEnabled },
        set: { editor.setAutoUploadEnabled($0) }
      ))
      .labelsHidden()
      .disabled(editor.isVisible)
    }
  }
}

struct TencentCOSSettingsView: View {
  private let service: TencentCOSAutoUpload
  private let close: () -> Void
  @State private var config: TencentCOSConfiguration
  @State private var credentials: TencentCOSCredentials
  @State private var confirmClear = false
  @State private var testTask: Task<Void, Never>?
  @State private var error: String?
  @State private var testLink: URL?

  init(service: TencentCOSAutoUpload, enableOnSave: Bool, close: @escaping () -> Void) {
    self.service = service
    self.close = close
    var draft = service.configuration
    if enableOnSave { draft.isEnabled = true }
    _config = State(initialValue: draft)
    let saved = draft.bucket.isEmpty ? nil : try? service.credentials()
    _credentials = State(initialValue: saved ?? TencentCOSCredentials())
    if saved == nil && !draft.bucket.isEmpty {
      _error = State(initialValue: L10n.COS.missingCredentials)
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      ScrollView {
        PrefForm {
          PrefSection {
            SettingRow(title: L10n.COS.enable, description: L10n.COS.scope, descriptionStyle: .subtitle) {
              Toggle(L10n.COS.enable, isOn: $config.isEnabled).labelsHidden()
            }
            if config.isEnabled && service.hasWorkflowConflict {
              Label(L10n.COS.conflict, systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.orange)
            }
          }
          PreferencesInlineShortcutSection(kinds: [.uploadClipboardToCOS], showInPreferences: {
            PreferencesWindowController.shared.show(tab: .shortcuts)
          })
          connection
          files
        }
        .padding(20)
        .disabled(testTask != nil)
      }
      Divider()
      footer
    }
    .onChange(of: config) { _ in clearResult() }
    .onChange(of: credentials) { _ in clearResult() }
    .onDisappear { testTask?.cancel() }
    .alert(L10n.COS.clearConfirm, isPresented: $confirmClear) {
      Button(L10n.COS.clearAction, role: .destructive) {
        service.reset()
        close()
      }
      Button(L10n.Common.cancel, role: .cancel) {}
    }
  }

  private var connection: some View {
    PrefSection {
      field(L10n.CloudSettings.bucketName, "my-bucket-1250000000", $config.bucket)
      row(L10n.CloudSettings.region) {
        HStack(spacing: 6) {
          TextField("ap-guangzhou", text: $config.region)
          Menu {
            ForEach(["ap-guangzhou", "ap-shanghai", "ap-nanjing", "ap-beijing", "ap-chengdu",
                     "ap-chongqing", "ap-hongkong", "ap-singapore", "ap-tokyo"], id: \.self) { region in
              Button(region) { config.region = region }
            }
          } label: {
            Image(systemName: "chevron.down")
          }
          .menuStyle(.borderlessButton)
          .menuIndicator(.hidden)
          .fixedSize()
          .accessibilityLabel(L10n.CloudSettings.region)
        }
      }
      field(L10n.COS.domain, L10n.COS.domainHint, $config.publicBaseURL)
      row("SecretId") { SecureField("SecretId", text: $credentials.secretID) }
      row("SecretKey") { SecureField("SecretKey", text: $credentials.secretKey) }
      row(L10n.COS.token) { SecureField(L10n.COS.tokenHint, text: $credentials.sessionToken) }
    } header: {
      Label(L10n.COS.connection, systemImage: "lock.icloud")
    } footer: {
      Text(L10n.COS.credentialNote)
    }
  }

  private var files: some View {
    PrefSection(L10n.COS.paths) {
      row(L10n.COS.directory) {
        HStack {
          TextField(L10n.COS.prefix, text: $config.prefix)
          Picker(L10n.COS.directory, selection: $config.organizeByDate) {
            Text(L10n.COS.byDate).tag(true)
            Text(L10n.COS.root).tag(false)
          }.fixedSize()
        }
      }
      row(L10n.COS.template) {
        VStack(alignment: .leading, spacing: 6) {
          TextField("{filename}-{shortid}", text: $config.filenameTemplate)
          HStack(spacing: 6) {
            ForEach(["{shortid}", "{timestamp}", "{md5}", "{filename}"], id: \.self) { token in
              Button {
                config.filenameTemplate += token
              } label: {
                Text(verbatim: token)
                  .font(.system(size: 11, weight: .medium, design: .monospaced))
                  .padding(.horizontal, 7)
                  .padding(.vertical, 3)
                  .foregroundStyle(Color.accentColor)
                  .background(Color.accentColor.opacity(0.1), in: Capsule())
              }
              .buttonStyle(.plain)
            }
          }
        }
      }
      row(L10n.COS.preview) {
        Group {
          if let preview = try? config.objectKey(filename: "Rockshot.png", data: Data(), shortID: "7a3c8e91") {
            Text(verbatim: preview).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
          } else {
            Text(L10n.COS.invalidPreview).font(.caption).foregroundStyle(.red)
          }
        }
        .lineLimit(2)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      field(L10n.COS.suffix, "?imageMogr2/format/webp", $config.linkSuffix)
      row(L10n.COS.after) {
        Picker(L10n.COS.after, selection: $config.clipboard) {
          Text(L10n.COS.copyURL).tag(TencentCOSConfiguration.Clipboard.url)
          Text(L10n.COS.copyMarkdown).tag(TencentCOSConfiguration.Clipboard.markdown)
          Text(L10n.COS.keep).tag(TencentCOSConfiguration.Clipboard.keepImage)
        }
      }
    }
  }

  private func field(_ label: String, _ placeholder: String, _ value: Binding<String>) -> some View {
    row(label) { TextField(placeholder, text: value) }
  }

  private func row<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
    HStack(spacing: 12) {
      Text(label).frame(width: 124, alignment: .trailing)
      content().labelsHidden().accessibilityLabel(label).textFieldStyle(.roundedBorder)
    }
  }

  private var footer: some View {
    VStack(alignment: .leading, spacing: 10) {
      Group {
        if let error {
          Text(error).foregroundStyle(.red).textSelection(.enabled)
        } else if let testLink {
          HStack {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            Text(verbatim: testLink.absoluteString).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            Button(L10n.COS.copyURL) { ClipboardHelper.copyText(testLink.absoluteString) }
          }
        } else {
          Text(L10n.COS.testNote).foregroundStyle(.secondary)
        }
      }
      .font(.caption)

      HStack {
        Button(action: test) {
          Label(L10n.COS.test, systemImage: "paperplane")
        }
        .disabled(testTask != nil)
        if testTask != nil { ProgressView().controlSize(.small) }
        if !service.configuration.bucket.isEmpty {
          Button(L10n.COS.clear) { confirmClear = true }
            .disabled(testTask != nil)
        }
        Spacer()
        Button(L10n.Common.cancel, action: close).keyboardShortcut(.cancelAction)
        Button(config.isEnabled && !service.configuration.isEnabled ? L10n.COS.saveAndEnable : L10n.Common.save, action: save)
          .keyboardShortcut(.defaultAction)
          .disabled(testTask != nil)
      }
    }
    .padding(.horizontal, 20)
    .padding(.vertical, 12)
  }

  private func clearResult() {
    error = nil
    testLink = nil
  }

  private func save() {
    do {
      try service.save(config, credentials: credentials)
      close()
    } catch {
      self.error = error.localizedDescription
    }
  }

  private func test() {
    clearResult()
    testTask = Task { @MainActor in
      defer { testTask = nil }
      do {
        testLink = try await service.test(config, credentials: credentials)
      } catch {
        self.error = error.localizedDescription
      }
    }
  }
}
