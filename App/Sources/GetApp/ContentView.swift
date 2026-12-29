import ComponentKit
import SwiftUI
import UpdateKit
import VaultKit
import VaultUI
import os

public struct GetApp: App {
  #if os(macOS)
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
  #endif

  /// Updates from GitHub Releases (Get.zip, built by Scripts/release.sh): checked daily
  /// once the user turns on automatic checks (never before), installed in place with a relaunch.
  private let updater = AppUpdater(github: "v57/Get", assetName: "Get.zip", accent: .kitHubRed)

  #if os(macOS)
    /// The settings' pane.
    @State private var pane = "Privacy"
  #endif

  public init() {
    updater.start()
    // The hosts Download on… lists sync on their own, whichever v57 apps this Mac runs.
    Vault.shared.startSync()
    VaultInterface.follow()
  }

  public var body: some Scene {
    WindowGroup { TorrentView().vaultHostKeyRequests().componentKit(accent: .kitHubRed) }
      .commands { UpdaterCommands(updater: updater) }
    #if os(macOS)
      Settings {
        KitSettings(selection: $pane, window: .hiddenTitleBar) {
          SettingsPane("Privacy", systemImage: "hand.raised", hue: .blue) { VaultICloudCard() }
          KitInterfacePane()
        }
        .frame(width: 640, height: 500)
        .componentKit(accent: .kitHubRed)
      }
      .windowStyle(.hiddenTitleBar)
    #endif
  }
}

/// Receives "Open With…" events (LaunchServices) for .torrent files and
/// forwards them to the download store. On Windows and Linux the files come as
/// the paths the app was launched with.
@MainActor final class AppDelegate: NSObject {
  private static let log = Logger(subsystem: "dev.v57.get", category: "open")

  /// Set by the root view once its store exists (see `attach`).
  private static weak var store: DownloadStore?
  /// URLs from `application(_:open:)` that arrived before the view had a
  /// store to hand them to (cold start — Open With can fire before the
  /// first `onAppear`).
  private static var pendingURLs: [URL] = {
    #if os(macOS)
      []
    #else
      CommandLine.arguments.dropFirst().filter { $0.lowercased().hasSuffix(".torrent") }.map {
        URL(fileURLWithPath: $0)
      }
    #endif
  }()

  func open(_ urls: [URL]) { Self.open(urls) }

  static func open(_ urls: [URL]) {
    Self.log.info("Open With: \(urls.map(\.path), privacy: .public)")
    if let store = Self.store {
      for url in urls { Task { await store.open(url: url) } }
    } else {
      Self.pendingURLs.append(contentsOf: urls)
    }
  }

  /// Attach the live store and drain any URLs queued before it existed.
  static func attach(store: DownloadStore) {
    self.store = store
    let pending = pendingURLs
    pendingURLs = []
    for url in pending { Task { await store.open(url: url) } }
  }
}

#if os(macOS)
  extension AppDelegate: NSApplicationDelegate {
    func application(_ application: NSApplication, open urls: [URL]) { open(urls) }
  }
#endif

#Preview { TorrentView().componentKit(accent: .kitHubRed) }
