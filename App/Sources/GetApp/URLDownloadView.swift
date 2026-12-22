import ComponentKit
import SwiftUI
import Torrent
import URLDownload
import VaultKit
import VaultUI

/// Detail pane for a URL download: the transfer (progress, speed, connections, size) and the source (link, checksum,
/// resume), each a card whose header sums it up.
struct URLDownloadDetailView: View {
  let store: DownloadStore
  let itemID: String

  private var item: DownloadStore.DownloadItem {
    store.items.first { $0.id == itemID } ?? .init(id: itemID, title: "")
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        if let error = item.error {
          Banner(
            item.state.isFailed ? "Download failed" : "Connection trouble", message: "\(error)",
            systemImage: "exclamationmark.triangle", hue: item.state.isFailed ? .red : .orange
          ) {
            if item.state.isFailed { Button("Retry") { store.retry(itemID: itemID) } }
          }.textSelection(.enabled)
        }
        KitSection("Transfer", meta: transferMeta, systemImage: "arrow.down", status: item.workStatus) {
          InspectorRow("Status", copyText: nil) { Text(status).monospacedDigit() }
          // Another device reports only its share done, never the bytes.
          if item.device == nil {
            InspectorRow("Size", copyText: nil) { Text(size).monospacedDigit() }
          }
        }
        if let device = item.device {
          KitSection("On \(device)", meta: String(localized: "over SSH through your Hub"), systemImage: "point.3.connected.trianglepath.dotted", hue: .purple) {
            InspectorRow("Device", value: device, copyable: false)
            if let path = item.remotePath {
              InspectorRow("Saved as", value: path)
            } else {
              InspectorRow("Saving to", value: String(localized: "Downloads on \(device)"), copyable: false)
            }
          }
        }
        KitSection(
          "Source", meta: item.sourceURL?.host() ?? "", systemImage: "link", hue: .teal
        ) {
          if let source = item.sourceURL {
            InspectorRow("Source", value: source.absoluteString)
          }
          if let checksum = item.verifiedChecksum {
            InspectorRow("Checksum", copyText: nil) {
              Label("\(checksum.algorithm.rawValue) verified", systemImage: "checkmark.seal.fill")
                .foregroundStyle(Hue.green.text)
            }
          } else if let checksum = item.checksum {
            InspectorRow("Checksum", value: String(localized: "\(checksum.algorithm.rawValue), checked when finished"), copyable: false)
          }
          if item.device == nil, item.state == .downloading || item.state == .paused, item.totalBytes != nil {
            InspectorRow(
              "Resume", value: item.resumable ? String(localized: "Continues after interruptions") : String(localized: "The server can't resume; restarts"),
              copyable: false)
          }
        }
      }.frame(maxWidth: 680).frame(maxWidth: .infinity).padding(.horizontal, 24).padding(.vertical, 20)
    }.kitPane(.secondary)
  }

  /// "Downloading · 4 connections · 3.2 MB/s", "Downloading on Mac Studio · 45%".
  private var status: String {
    if let device = item.device {
      return [String(localized: "\(item.state.label) on \(device)"), item.state == .downloading ? "\(Int(item.progress * 100))%" : ""]
        .filter { !$0.isEmpty }.joined(separator: " · ")
    }
    var parts = [item.state.label]
    if item.state == .downloading, item.connections > 1 { parts.append(String(localized: "\(item.connections) connections")) }
    if !item.speed.isEmpty { parts.append(item.speed) }
    return parts.joined(separator: " · ")
  }

  /// "38.9 MB of 48 MB", or what has arrived while the size is unknown.
  private var size: String {
    let received = item.receivedBytes.formatted(.byteCount(style: .file))
    guard let total = item.totalBytes else { return received }
    return String(localized: "\(received) of \(total.formatted(.byteCount(style: .file)))")
  }

  /// "38.9 of 48 MB · 3.2 MB/s"; on another device its share done ("45%", "Done").
  private var transferMeta: [String] {
    guard item.device != nil else { return [size, item.speed] }
    switch item.state {
    case .completed: return [String(localized: "Done")]
    case .downloading: return ["\(Int(item.progress * 100))%"]
    default: return [item.state.label]
    }
  }
}

/// Sheet for starting a URL download: the link, and an optional checksum to
/// verify the finished file against. Prefilled from the clipboard when it
/// holds a link.
struct URLDownloadSheet: View {
  /// The screenshots' devices, in place of the account's (`ScreenshotDemo`): id and name.
  var demoDevices: [(id: String, name: String)]?
  /// The link, its checksum, and the device to download on with the vault of its account (nil for this Mac).
  let onDownload: (URL, Checksum?, (hostID: String, vault: Vault)?) -> Void

  @Environment(\.kitDismiss) private var dismiss
  @State private var link = ""
  @State private var checksumText = ""
  @State private var device = ""
  /// The account whose devices Download on offers, kept per window; Personal until another is picked.
  @SceneStorage("downloadOn.account") private var accountID = VaultAccount.personal.id
  @State private var vaults = Vaults.shared

  private var url: URL? { Self.parse(link) }
  private var checksum: Checksum? { Checksum(checksumText) }
  private var checksumInvalid: Bool {
    !checksumText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && checksum == nil
  }
  private var linkInvalid: Bool {
    !link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && url == nil
  }
  /// What's wrong with the typed link: a magnet link gets its own words, as Get has no magnet downloads yet (GT-001).
  private var linkError: String? {
    guard linkInvalid else { return nil }
    return Self.isMagnet(link)
      ? String(localized: "Magnet links aren’t supported yet. Open the .torrent file instead.")
      : String(localized: "Not an http(s) link")
  }
  /// Download on shows while there is a device to pick, or another account that may have some.
  private var offersDevices: Bool {
    demoDevices.map { !$0.isEmpty } ?? (!vaults.accounts.isEmpty || !vaults.personal.otherDeviceHosts.isEmpty)
  }

  var body: some View {
    KitSheet(
      title: "Download a Link",
      meta: "An http(s) link. With a checksum, the finished file is checked against it.",
      systemImage: "arrow.down", width: 480
    ) {
      FormCard {
        FormRow(
          "URL", systemImage: "link", hue: .blue, error: linkError,
          field: TextField("URL", text: $link, prompt: Text("https://example.com/file.zip")).kitTextContent(.url))
        FormRow(
          "Checksum", systemImage: "key", hue: .gray,
          error: checksumInvalid ? "Not a SHA-256, SHA-512, SHA-1 or MD5 checksum" : nil,
          field: TextField("Checksum", text: $checksumText, prompt: Text("Optional: SHA-256, SHA-1 or MD5"))
            .kitFont(.mono).kitTextContent(.verbatim))
        if offersDevices {
          // The devices of one account at a time; switching it starts the pick over.
          VaultAccountScope(selection: $accountID) { vault in
            let devices = demoDevices ?? HubDevices.choices(in: vault)
            FormRow(
              "Download on", help: device.isEmpty ? nil : "Into its Downloads folder, over SSH through your Hub",
              systemImage: "point.3.connected.trianglepath.dotted", hue: .purple
            ) {
              HStack(spacing: 6) {
                VaultAccountPicker(style: .compact)
                KitPicker(
                  "Download on", selection: $device,
                  options: [("This \(KitDevice.name)", "")] + devices.map { ("\($0.name)", $0.id) }
                ).fixedSize()
              }
            }
          }
          .onChange(of: accountID) { device = "" }
        }
      }
    } footer: {
      SheetStatus(
        url.map { "\(Self.name(of: $0))" } ?? "Paste or type a link", systemImage: "doc",
        status: url == nil ? .idle : .done)
      Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
      Button("Download") {
        guard let url else { return }
        onDownload(url, checksum, device.isEmpty ? nil : (device, vault))
        dismiss()
      }.buttonStyle(.kitPrimary).keyboardShortcut(.defaultAction).disabled(url == nil || checksumInvalid)
    }.onAppear {
      // The screenshot demo shows a link of its own, never the clipboard.
      if ScreenshotDemo.isOn {
        link = ScreenshotDemo.fedoraURL
        checksumText = ScreenshotDemo.fedoraChecksum
        device = demoDevices?.first { $0.name == "home-nas" }?.id ?? ""
        return
      }
      if link.isEmpty, let text = KitPasteboard.string(),
        Self.parse(text) != nil
      {
        link = text.trimmingCharacters(in: .whitespacesAndNewlines)
      }
    }
  }

  /// The vault of the account Download on shows (Personal once that account is gone).
  private var vault: Vault {
    vaults.account(id: accountID).flatMap { vaults.vault(for: $0) } ?? vaults.personal
  }

  /// What the link will be saved as: its last path component, or its host.
  private static func name(of url: URL) -> String {
    let last = url.lastPathComponent
    return last.isEmpty || last == "/" ? (url.host() ?? url.absoluteString) : last
  }

  /// An http(s) link from typed or pasted text. Magnet links aren't taken: the torrent engine can't fetch a torrent's
  /// metadata from peers yet, only open a .torrent file.
  static func parse(_ text: String) -> URL? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let scheme = URL(string: trimmed)?.scheme else { return nil }
    // The case of a scheme doesn't matter ("Http://…"), but Foundation off Apple's platforms only takes lowercase.
    guard let url = URL(string: scheme.lowercased() + trimmed.dropFirst(scheme.count)) else { return nil }
    switch scheme.lowercased() {
    case "http", "https": return url.host() == nil ? nil : url
    default: return nil
    }
  }

  static func isMagnet(_ text: String) -> Bool {
    text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("magnet:")
  }
}
