import AppKit

extension AppStatusBarController {
  func makeCOSAutoUploadMenuItem() -> NSMenuItem {
    let service = TencentCOSAutoUpload.shared
    let enabled = service.configuration.isEnabled
    let item = NSMenuItem(title: L10n.COS.menu, action: nil, keyEquivalent: "")
    item.image = MenuBarItemImage.symbol(enabled ? "icloud.and.arrow.up.fill" : "icloud.and.arrow.up")
    if #available(macOS 14.4, *) {
      item.subtitle = service.settingsSummary
    }
    let submenu = NSMenu(title: L10n.COS.menu)
    submenu.autoenablesItems = false

    let toggle = submenu.addItem(withTitle: L10n.COS.enable, action: #selector(toggleCOSUpload), keyEquivalent: "")
    toggle.target = self
    toggle.state = enabled ? .on : .off
    toggle.isEnabled = !TencentCOSSettingsWindow.shared.isVisible
    let settings = submenu.addItem(withTitle: L10n.COS.configure, action: #selector(configureCOS), keyEquivalent: "")
    settings.target = self
    settings.image = MenuBarItemImage.symbol("slider.horizontal.3")

    if enabled && service.hasWorkflowConflict {
      submenu.addItem(withTitle: L10n.COS.conflict, action: nil, keyEquivalent: "").isEnabled = false
    }
    submenu.addItem(.separator())
    let upload = submenu.addItem(
      withTitle: L10n.COS.uploadClipboard, action: #selector(uploadClipboardToCOS), keyEquivalent: ""
    )
    upload.target = self
    upload.image = MenuBarItemImage.symbol("doc.on.clipboard")
    let shortcuts = KeyboardShortcutManager.shared
    if shortcuts.isRegistrationFailed(for: .uploadClipboardToCOS) {
      shortcuts.refreshShortcutRegistration()
    }
    if shortcuts.isRegistrationFailed(for: .uploadClipboardToCOS) {
      submenu.addItem(withTitle: L10n.COS.shortcutUnavailable, action: nil, keyEquivalent: "").isEnabled = false
    } else if shortcuts.isEnabled {
      applyConfiguredShortcut(upload, for: .uploadClipboardToCOS, using: shortcuts)
    }

    if service.isUploading || service.lastLinks != nil {
      submenu.addItem(.separator())
      if service.isUploading {
        submenu.addItem(withTitle: L10n.COS.progress, action: nil, keyEquivalent: "").isEnabled = false
      }
      if service.lastLinks != nil {
        let copy = submenu.addItem(withTitle: L10n.COS.last, action: #selector(copyLastCOSLink), keyEquivalent: "")
        copy.target = self
        copy.image = MenuBarItemImage.symbol("link")
      }
    }
    item.submenu = submenu
    return item
  }

  @objc private func uploadClipboardToCOS() {
    TencentCOSAutoUpload.shared.uploadClipboard()
  }

  @objc private func toggleCOSUpload() {
    TencentCOSSettingsWindow.shared.setAutoUploadEnabled(!TencentCOSAutoUpload.shared.configuration.isEnabled)
  }

  @objc private func configureCOS() {
    TencentCOSSettingsWindow.shared.show()
  }

  @objc private func copyLastCOSLink() {
    if let links = TencentCOSAutoUpload.shared.lastLinks {
      ClipboardHelper.copyText(links)
      AppToastManager.shared.show(message: L10n.Common.copiedToClipboard, style: .success, variant: .compact)
    }
  }
}
