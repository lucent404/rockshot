//
//  PreferencesAboutSettingsView.swift
//  Rockshot
//
/**
 * [INPUT]: 依赖 AppIconManager、Bundle、Assets 里的 AboutWechatQR / AboutRewardQR、PrefForm
 * [OUTPUT]: 对外提供 AboutSettingsView
 * [POS]: 「关于」分区展示版本和构建号、公众号与赞赏二维码、链接、开源致谢及隐私说明。
 * [PROTOCOL]: 变更时更新此头部，然后检查 CLAUDE.md
 */

import AppKit
import SwiftUI

struct AboutSettingsView: View {
  @ObservedObject private var appIconManager = AppIconManager.shared
  @State private var logoTapCount = 0
  @State private var easterEggHint: String?
  @State private var showEasterEggSwitchButton = false

  var body: some View {
    PrefForm {
      identity
      qrCards
      links
      footer
    }
  }

  // ============================================================
  // MARK: - 应用与版本
  // ============================================================

  private var identity: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .center, spacing: 16) {
        Button {
          handleAboutLogoTap()
        } label: {
          Image(nsImage: appIconManager.currentIconImage)
            .resizable()
            .interpolation(.high)
            .antialiased(true)
            .scaledToFit()
            .frame(width: 64, height: 64)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
          if hovering { NSCursor.pointingHand.push() } else { NSCursor.pop() }
        }

        VStack(alignment: .leading, spacing: 3) {
          HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: "Rockshot")
              .font(.system(size: 20, weight: .bold))
            Text(verbatim: Self.versionText)
              .font(.system(size: 12).monospacedDigit())
              .foregroundStyle(.secondary)
              .textSelection(.enabled)
          }
          Text(L10n.PreferencesShell.aboutTagline)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
        }

        Spacer(minLength: 12)
      }

      if let easterEggHint {
        HStack(spacing: 10) {
          Text(easterEggHint)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(showEasterEggSwitchButton ? .primary : .secondary)
          Spacer(minLength: 8)
          if showEasterEggSwitchButton, appIconManager.selectedIcon != .classicPixelR {
            Button("立即换上「经典像素 R」") {
              if appIconManager.selectIcon(.classicPixelR) {
                self.easterEggHint = "🤘 Rock Never Dies · 已切换为「经典像素 R」怀旧图标"
                self.showEasterEggSwitchButton = false
              }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
          }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Radius.rect(Radius.controlS).fill(Color.primary.opacity(0.04)))
        .overlay(Radius.rect(Radius.controlS).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
      }
    }
    .padding(.top, 4)
  }

  private func handleAboutLogoTap() {
    logoTapCount += 1
    let target = AppIconUnlockRules.easterEggTapCount
    if appIconManager.isUnlocked(.classicPixelR) {
      if logoTapCount >= 3 {
        easterEggHint = "🤘 Rock Never Dies · 怀旧款「经典像素 R」已在「通用 ▸ 应用图标」等你"
        showEasterEggSwitchButton = appIconManager.selectedIcon != .classicPixelR
      }
      return
    }
    if logoTapCount >= target {
      _ = appIconManager.unlockEasterEgg()
      SoundManager.preview(.rangefinderChime)
      easterEggHint = "🤘 Rock Never Dies · 已解锁隐藏怀旧图标「经典像素 R」"
      showEasterEggSwitchButton = true
      logoTapCount = 0
    } else if logoTapCount >= 4 {
      easterEggHint = "继续轻点 \(target - logoTapCount) 次，唤醒隐藏彩蛋…"
      showEasterEggSwitchButton = false
    }
  }

  private static var versionText: String {
    let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
    return "\(version) (\(build))"
  }

  // ============================================================
  // MARK: - 公众号与赞赏
  // ============================================================

  private var qrCards: some View {
    HStack(spacing: 12) {
      QRCard(
        imageName: "AboutWechatQR",
        title: L10n.PreferencesShell.followTitle,
        detail: L10n.PreferencesShell.followDetail
      )
      QRCard(
        imageName: "AboutRewardQR",
        title: L10n.PreferencesShell.tipTitle,
        detail: L10n.PreferencesShell.tipDetail
      )
    }
  }

  // ============================================================
  // MARK: - 链接与页脚
  // ============================================================

  private var links: some View {
    HStack(spacing: 16) {
      AboutLink(title: L10n.PreferencesShell.linkWebsite, url: "https://rockshot.qiaomu.ai")
      AboutLink(title: L10n.PreferencesShell.linkBlog, url: "https://blog.qiaomu.ai")
      AboutLink(title: "GitHub", url: "https://github.com/joeseesun/rockshot")
      AboutLink(title: L10n.PreferencesShell.linkFeedback, url: "https://github.com/joeseesun/rockshot/issues/new")
      AboutLink(title: "X @vista8", url: "https://x.com/vista8")
      AboutLink(title: "开源致谢与演进", url: "https://github.com/joeseesun/rockshot#与开源项目-snapzy-的关系及新增能力")
      Spacer(minLength: 0)
    }
    .font(.system(size: 12))
  }

  private var footer: some View {
    VStack(alignment: .leading, spacing: 4) {
      Divider().padding(.bottom, 6)
      Text(L10n.PreferencesShell.privacyNote)
      HStack(spacing: 6) {
        Text(verbatim: "© \(String(Calendar.current.component(.year, from: Date()))) 向阳乔木 · BSD-3-Clause · 基于开源项目")
        AboutLink(title: "Snapzy (Trong Duong Duc)", url: "https://github.com/duongductrong/Snapzy")
        Text("深度演进")
      }
    }
    .font(.system(size: 11))
    .foregroundStyle(.secondary)
  }
}

// ============================================================
// MARK: - 二维码卡片
// ============================================================

private struct QRCard: View {
  let imageName: String
  let title: String
  let detail: String

  var body: some View {
    HStack(spacing: 14) {
      Image(imageName)
        .resizable()
        .interpolation(.high)
        .scaledToFit()
        .frame(width: 96, height: 96)
        .background(Color.white)
        .clipShape(Radius.rect(Radius.controlS))
      VStack(alignment: .leading, spacing: 3) {
        Text(title)
          .font(.system(size: 13, weight: .semibold))
        Text(detail)
          .font(.system(size: 11))
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 0)
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Radius.rect(Radius.controlM).fill(Color.primary.opacity(0.035)))
    .overlay(Radius.rect(Radius.controlM).strokeBorder(Color.primary.opacity(0.07), lineWidth: 1))
  }
}

private struct AboutLink: View {
  let title: String
  let url: String

  @State private var isHovering = false

  var body: some View {
    if let destination = URL(string: url) {
      Link(destination: destination) {
        Text(title)
          .foregroundStyle(isHovering ? Color.accentColor : Color.secondary)
          .underline(isHovering)
      }
      .buttonStyle(.plain)
      .onHover { isHovering = $0 }
      .tip(url)
    }
  }
}
