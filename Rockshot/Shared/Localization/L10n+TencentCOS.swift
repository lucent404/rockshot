import Foundation

nonisolated extension L10n {
  enum COS {
    static var menu: String {
      L10n.string("cloud-settings.cos-menu", defaultValue: "Auto Upload", comment: "COS screenshot uploads")
    }
    static var enable: String {
      L10n.string("cloud-settings.cos-enable", defaultValue: "Automatically upload screenshots", comment: "COS screenshot uploads")
    }
    static var configure: String {
      L10n.string("cloud-settings.cos-configure", defaultValue: "Configure Tencent Cloud COS…", comment: "COS screenshot uploads")
    }
    static var title: String {
      L10n.string("cloud-settings.cos-title", defaultValue: "Tencent Cloud COS", comment: "COS screenshot uploads")
    }
    static var progress: String {
      L10n.string("cloud-settings.cos-progress", defaultValue: "Uploading…", comment: "COS screenshot uploads")
    }
    static var last: String {
      L10n.string("cloud-settings.cos-last", defaultValue: "Copy Last Upload Link", comment: "COS screenshot uploads")
    }
    static var scope: String {
      L10n.string("cloud-settings.cos-scope", defaultValue: "Uploads finished screenshots, including full screen and inline copies that close the editor. Private copies and custom workflows are excluded.", comment: "COS screenshot uploads")
    }
    static var connection: String {
      L10n.string("cloud-settings.cos-connection", defaultValue: "Bucket and credentials", comment: "COS screenshot uploads")
    }
    static var domain: String {
      L10n.string("cloud-settings.cos-domain", defaultValue: "Public URL", comment: "COS screenshot uploads")
    }
    static var domainHint: String {
      L10n.string("cloud-settings.cos-domain-hint", defaultValue: "Optional · defaults to the COS endpoint", comment: "COS screenshot uploads")
    }
    static var token: String {
      L10n.string("cloud-settings.cos-token", defaultValue: "Session token", comment: "COS screenshot uploads")
    }
    static var tokenHint: String {
      L10n.string("cloud-settings.cos-token-hint", defaultValue: "Only for temporary credentials · no auto-refresh", comment: "COS screenshot uploads")
    }
    static var credentialNote: String {
      L10n.string("cloud-settings.cos-credential-note", defaultValue: "Credentials are stored in Keychain. A custom domain only changes the link. Bucket permissions stay unchanged.", comment: "COS screenshot uploads")
    }
    static var paths: String {
      L10n.string("cloud-settings.cos-paths", defaultValue: "Files and links", comment: "COS screenshot uploads")
    }
    static var prefix: String {
      L10n.string("cloud-settings.cos-prefix", defaultValue: "Folder prefix", comment: "COS screenshot uploads")
    }
    static var directory: String {
      L10n.string("cloud-settings.cos-directory", defaultValue: "Save folder", comment: "COS screenshot uploads")
    }
    static var byDate: String {
      L10n.string("cloud-settings.cos-by-date", defaultValue: "By date", comment: "COS screenshot uploads")
    }
    static var root: String {
      L10n.string("cloud-settings.cos-root", defaultValue: "No date folder", comment: "COS screenshot uploads")
    }
    static var template: String {
      L10n.string("cloud-settings.cos-template", defaultValue: "Filename template", comment: "COS screenshot uploads")
    }
    static var preview: String {
      L10n.string("cloud-settings.cos-preview", defaultValue: "Save preview", comment: "COS screenshot uploads")
    }
    static var suffix: String {
      L10n.string("cloud-settings.cos-suffix", defaultValue: "Link suffix", comment: "COS screenshot uploads")
    }
    static var after: String {
      L10n.string("cloud-settings.cos-after", defaultValue: "After upload", comment: "COS screenshot uploads")
    }
    static var copyURL: String {
      L10n.string("cloud-settings.cos-copy-u-r-l", defaultValue: "Copy link", comment: "COS screenshot uploads")
    }
    static var copyMarkdown: String {
      L10n.string("cloud-settings.cos-copy-markdown", defaultValue: "Copy Markdown link", comment: "COS screenshot uploads")
    }
    static var keep: String {
      L10n.string("cloud-settings.cos-keep", defaultValue: "Keep clipboard unchanged", comment: "COS screenshot uploads")
    }
    static var test: String {
      L10n.string("cloud-settings.cos-test", defaultValue: "Test Upload", comment: "COS screenshot uploads")
    }
    static var testNote: String {
      L10n.string("cloud-settings.cos-test-note", defaultValue: "A test saves a 1 × 1 PNG to your bucket.", comment: "COS screenshot uploads")
    }
    static var missingCredentials: String {
      L10n.string("cloud-settings.cos-missing-credentials", defaultValue: "Re-enter the Tencent Cloud credentials.", comment: "COS screenshot uploads")
    }
    static var failed: String {
      L10n.string("cloud-settings.cos-failed", defaultValue: "COS upload failed", comment: "COS screenshot uploads")
    }
    static var uploaded: String {
      L10n.string("cloud-settings.cos-uploaded", defaultValue: "Uploaded to COS", comment: "COS screenshot uploads")
    }
    static var copied: String {
      L10n.string("cloud-settings.cos-copied", defaultValue: "Uploaded to COS and copied link", comment: "COS screenshot uploads")
    }
    static var clear: String {
      L10n.string("cloud-settings.cos-clear", defaultValue: "Clear configuration…", comment: "COS screenshot uploads")
    }
    static var clearConfirm: String {
      L10n.string("cloud-settings.cos-clear-confirm", defaultValue: "Remove COS settings and credentials from this Mac? Uploaded files will be kept.", comment: "COS screenshot uploads")
    }
    static var clearAction: String {
      L10n.string("cloud-settings.cos-clear-action", defaultValue: "Clear", comment: "COS screenshot uploads")
    }
    static var invalidPreview: String {
      L10n.string("cloud-settings.cos-invalid-preview", defaultValue: "Check your folder and filename template.", comment: "COS screenshot uploads")
    }
    static var conflict: String {
      L10n.string("cloud-settings.cos-conflict", defaultValue: "Auto upload is paused while a custom screenshot workflow or an upload or redaction trigger is active.", comment: "COS screenshot uploads")
    }
    static var uploadClipboard: String {
      L10n.string("cloud-settings.cos-upload-clipboard", defaultValue: "Upload Clipboard to COS", comment: "COS screenshot uploads")
    }
    static var uploadClipboardDescription: String {
      L10n.string("cloud-settings.cos-upload-clipboard-description", defaultValue: "Upload copied files or an image on demand, even when automatic screenshots are off.", comment: "COS screenshot uploads")
    }
    static var privateClipboard: String {
      L10n.string("cloud-settings.cos-private-clipboard", defaultValue: "Private or remote clipboard items can't be uploaded.", comment: "COS screenshot uploads")
    }
    static var emptyClipboard: String {
      L10n.string("cloud-settings.cos-empty-clipboard", defaultValue: "Copy a file or image first.", comment: "COS screenshot uploads")
    }
    static var regularFiles: String {
      L10n.string("cloud-settings.cos-regular-files", defaultValue: "Select a regular file. Compress folders before uploading.", comment: "COS screenshot uploads")
    }
    static var shelf: String {
      L10n.string("cloud-settings.cos-shelf", defaultValue: "Upload to Tencent Cloud COS", comment: "COS screenshot uploads")
    }
    static var shelfSelected: String {
      L10n.string("cloud-settings.cos-shelf-selected", defaultValue: "Upload selection to COS", comment: "COS screenshot uploads")
    }
    static var shelfAll: String {
      L10n.string("cloud-settings.cos-shelf-all", defaultValue: "Upload all to COS", comment: "COS screenshot uploads")
    }
    static var shelfBusy: String {
      L10n.string("cloud-settings.cos-shelf-busy", defaultValue: "Uploading to COS", comment: "COS screenshot uploads")
    }
    static var shortcut: String {
      L10n.string("cloud-settings.cos-shortcut", defaultValue: "Upload shortcut", comment: "COS screenshot uploads")
    }
    static var notConfigured: String {
      L10n.string("cloud-settings.cos-not-configured", defaultValue: "Not configured", comment: "COS screenshot uploads")
    }
    static var paused: String {
      L10n.string("cloud-settings.cos-paused", defaultValue: "Paused by a workflow", comment: "COS screenshot uploads")
    }
    static var settings: String {
      L10n.string("cloud-settings.cos-settings", defaultValue: "Auto Upload · Tencent Cloud COS…", comment: "COS screenshot uploads")
    }
    static var saveAndEnable: String {
      L10n.string("cloud-settings.cos-save-and-enable", defaultValue: "Save & Enable Auto Upload", comment: "COS screenshot uploads")
    }
    static var pasteDenied: String {
      L10n.string("cloud-settings.cos-paste-denied", defaultValue: "Allow Rockshot to paste in System Settings → Privacy & Security → Paste.", comment: "COS screenshot uploads")
    }
    static var finishSelection: String {
      L10n.string("cloud-settings.cos-finish-selection", defaultValue: "Finish the current capture before uploading the clipboard.", comment: "COS screenshot uploads")
    }
    static var shortcutUnavailable: String {
      L10n.string("cloud-settings.cos-shortcut-unavailable", defaultValue: "Upload shortcut unavailable. Choose another shortcut in settings.", comment: "COS screenshot uploads")
    }
    static var clipboardChanged: String {
      L10n.string("cloud-settings.cos-clipboard-changed", defaultValue: "The clipboard changed. Copy the file and try again.", comment: "COS screenshot uploads")
    }
  }
}
