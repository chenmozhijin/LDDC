import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    // 隐藏服务模式会把主窗口 orderOut，但仍需继续提供 loopback IPC。若把最后窗口
    // 状态交给 AppKit 自动结束，后台服务可能绕过 Dart 退出守卫直接退出，并留下
    // control.json。真正退出统一由退出守卫撤销 endpoint 后调用 windowManager.destroy。
    return false
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  override func applicationWillTerminate(_ notification: Notification) {
    MacOSDefaultSaveRootAccess.shared.stopAccessing()
    super.applicationWillTerminate(notification)
  }
}

/// 管理一个用户选择的外部默认保存目录及其 security-scoped bookmark。
final class MacOSDefaultSaveRootAccess {
  typealias CreateBookmark = (URL) throws -> Data
  typealias ResolveBookmark = (Data) throws -> (url: URL, isStale: Bool)
  typealias StartAccessing = (URL) -> Bool
  typealias StopAccessing = (URL) -> Void

  static let shared = MacOSDefaultSaveRootAccess()

  private let defaults: UserDefaults
  private let containerRoot: URL
  private let createBookmark: CreateBookmark
  private let resolveBookmark: ResolveBookmark
  private let startAccessing: StartAccessing
  private let stopAccessingURL: StopAccessing
  private var activeURL: URL?
  private var activeScopeStarted = false
  private var pendingURL: URL?
  private var pendingScopeStarted = false

  init(
    defaults: UserDefaults = .standard,
    containerRoot: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
    createBookmark: @escaping CreateBookmark = { url in
      try url.bookmarkData(
        options: .withSecurityScope,
        includingResourceValuesForKeys: nil,
        relativeTo: nil
      )
    },
    resolveBookmark: @escaping ResolveBookmark = { data in
      var isStale = false
      let url = try URL(
        resolvingBookmarkData: data,
        options: [.withSecurityScope, .withoutUI],
        relativeTo: nil,
        bookmarkDataIsStale: &isStale
      )
      return (url, isStale)
    },
    startAccessing: @escaping StartAccessing = { $0.startAccessingSecurityScopedResource() },
    stopAccessing: @escaping StopAccessing = { $0.stopAccessingSecurityScopedResource() }
  ) {
    self.defaults = defaults
    self.containerRoot = containerRoot.standardizedFileURL
    self.createBookmark = createBookmark
    self.resolveBookmark = resolveBookmark
    self.startAccessing = startAccessing
    self.stopAccessingURL = stopAccessing
  }

  func prepare(url: URL) throws -> String {
    guard url.isFileURL else {
      throw CocoaError(.fileReadUnsupportedScheme)
    }
    cancelPreparedAccess()
    let normalized = url.standardizedFileURL
    let path = normalized.path
    if isInContainer(normalized) {
      defaults.set(path, forKey: Key.pendingPath)
      pendingURL = normalized
      return path
    }

    let bookmark = try createBookmark(normalized)
    guard startAccessing(normalized) else {
      throw CocoaError(.fileReadNoPermission)
    }
    defaults.set(bookmark, forKey: Key.pendingBookmark)
    defaults.set(path, forKey: Key.pendingPath)
    pendingURL = normalized
    pendingScopeStarted = true
    return path
  }

  func activate(path: String) -> Bool {
    let normalizedPath = normalized(path)
    if normalizedPath.isEmpty || isInContainer(URL(fileURLWithPath: normalizedPath)) {
      clearAllBookmarksAndScopes()
      return true
    }

    if defaults.string(forKey: Key.pendingPath) == normalizedPath,
      let bookmark = defaults.data(forKey: Key.pendingBookmark) {
      let pending: (URL, Bool)?
      if let pendingURL {
        pending = (pendingURL, pendingScopeStarted)
      } else {
        pending = resolveAndStart(bookmark)
      }
      guard let (url, scopeStarted) = pending,
        url.standardizedFileURL.path == normalizedPath
      else {
        if pendingURL == nil, let pending {
          stop(pending.0, started: pending.1)
        }
        return false
      }
      defaults.set(bookmark, forKey: Key.committedBookmark)
      defaults.set(normalizedPath, forKey: Key.committedPath)
      defaults.removeObject(forKey: Key.pendingBookmark)
      defaults.removeObject(forKey: Key.pendingPath)
      let oldURL = activeURL
      let oldScopeStarted = activeScopeStarted
      activeURL = url
      activeScopeStarted = scopeStarted
      pendingURL = nil
      pendingScopeStarted = false
      stop(oldURL, started: oldScopeStarted)
      return true
    }

    if activeURL?.standardizedFileURL.path == normalizedPath {
      return true
    }
    return restore(path: normalizedPath)
  }

  func restore(path: String) -> Bool {
    let normalizedPath = normalized(path)
    if normalizedPath.isEmpty || isInContainer(URL(fileURLWithPath: normalizedPath)) {
      clearAllBookmarksAndScopes()
      return true
    }
    if activeURL?.standardizedFileURL.path == normalizedPath {
      return true
    }

    if defaults.string(forKey: Key.pendingPath) != normalizedPath {
      cancelPreparedAccess()
    }
    let hasPendingSelection = defaults.string(forKey: Key.pendingPath) == normalizedPath
    let bookmark: Data?
    if hasPendingSelection {
      // commit 期间进程若在写入正式 bookmark 后、清除 pendingBookmark 前退出，
      // 启动时以已提交副本收敛半完成状态，避免把有效授权误报为丢失。
      bookmark = defaults.data(forKey: Key.pendingBookmark)
        ?? (defaults.string(forKey: Key.committedPath) == normalizedPath
          ? defaults.data(forKey: Key.committedBookmark)
          : nil)
    } else if defaults.string(forKey: Key.committedPath) == normalizedPath {
      bookmark = defaults.data(forKey: Key.committedBookmark)
    } else {
      bookmark = nil
    }
    guard let bookmark else {
      return false
    }
    let resolved: (URL, Bool)?
    if hasPendingSelection, let pendingURL {
      resolved = (pendingURL, pendingScopeStarted)
    } else {
      resolved = resolveAndStart(bookmark)
    }
    guard let (url, scopeStarted) = resolved else {
      return false
    }
    guard url.standardizedFileURL.path == normalizedPath else {
      // Bookmark 若解析到配置路径之外，释放刚开启的 scope，避免错误映射造成泄漏。
      if hasPendingSelection {
        cancelPreparedAccess()
      } else {
        stop(url, started: scopeStarted)
      }
      return false
    }

    let oldURL = activeURL
    let oldScopeStarted = activeScopeStarted
    activeURL = url
    activeScopeStarted = scopeStarted
    if hasPendingSelection {
      defaults.set(bookmark, forKey: Key.committedBookmark)
      defaults.set(normalizedPath, forKey: Key.committedPath)
      defaults.removeObject(forKey: Key.pendingBookmark)
      defaults.removeObject(forKey: Key.pendingPath)
      pendingURL = nil
      pendingScopeStarted = false
    }
    stop(oldURL, started: oldScopeStarted)
    return true
  }

  func cancelPreparedAccess() {
    defaults.removeObject(forKey: Key.pendingBookmark)
    defaults.removeObject(forKey: Key.pendingPath)
    stop(pendingURL, started: pendingScopeStarted)
    pendingURL = nil
    pendingScopeStarted = false
  }

  func stopAccessing() {
    stop(activeURL, started: activeScopeStarted)
    stop(pendingURL, started: pendingScopeStarted)
    activeURL = nil
    activeScopeStarted = false
    pendingURL = nil
    pendingScopeStarted = false
  }

  private func resolveAndStart(_ bookmark: Data) -> (URL, Bool)? {
    guard let resolved = try? resolveBookmark(bookmark), !resolved.isStale else {
      return nil
    }
    if isInContainer(resolved.url) {
      return (resolved.url.standardizedFileURL, false)
    }
    guard startAccessing(resolved.url) else {
      return nil
    }
    return (resolved.url.standardizedFileURL, true)
  }

  private func clearAllBookmarksAndScopes() {
    stopAccessing()
    defaults.removeObject(forKey: Key.committedBookmark)
    defaults.removeObject(forKey: Key.committedPath)
    defaults.removeObject(forKey: Key.pendingBookmark)
    defaults.removeObject(forKey: Key.pendingPath)
  }

  private func stop(_ url: URL?, started: Bool) {
    if started, let url {
      stopAccessingURL(url)
    }
  }

  private func normalized(_ path: String) -> String {
    guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return ""
    }
    return URL(fileURLWithPath: path).standardizedFileURL.path
  }

  private func isInContainer(_ url: URL) -> Bool {
    let path = url.standardizedFileURL.path
    let root = containerRoot.path
    return path == root || path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
  }

  private enum Key {
    static let committedBookmark = "defaultSaveRoot.bookmark"
    static let committedPath = "defaultSaveRoot.path"
    static let pendingBookmark = "defaultSaveRoot.pendingBookmark"
    static let pendingPath = "defaultSaveRoot.pendingPath"
  }
}
