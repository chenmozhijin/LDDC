import Cocoa
import FlutterMacOS
import XCTest

// Xcode target 仍名为 Runner，但 AppInfo.xcconfig 将产品和 Swift 模块固定为 LDDC。
// 原生单测必须导入编译日志中的真实模块名，否则会在执行测试前以 no such module 失败。
@testable import LDDC

final class RunnerTests: XCTestCase {
  func testHiddenDesktopServiceSurvivesLastWindowBeingHidden() {
    let delegate = AppDelegate()

    // 后台桌面歌词服务会把主窗口移出屏幕但继续监听 loopback。最后窗口不可见时
    // 不能由 AppKit 自动结束进程，真正退出统一经过 Dart 退出守卫完成资源回收。
    XCTAssertFalse(delegate.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
  }

  func testReleaseMetadataMatchesBundle() {
    let info = Bundle.main.infoDictionary

    // 这些断言把 macOS 发布身份固定住，避免模板包名、产品名或版权文本回流。
    XCTAssertEqual(info?["CFBundleIdentifier"] as? String, "com.cmzj.lddc")
    XCTAssertEqual(info?["CFBundleName"] as? String, "LDDC")
    XCTAssertEqual(
      info?["NSHumanReadableCopyright"] as? String,
      "Copyright © 2026 沉默の金. All rights reserved."
    )
    XCTAssertEqual(Bundle(for: Self.self).bundleIdentifier, "com.cmzj.lddc.RunnerTests")
  }

  func testReleaseEntitlementsKeepRequiredCapabilities() throws {
    let testFile = URL(fileURLWithPath: #filePath)
    let entitlementsURL = testFile
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("Runner/Release.entitlements")
    let data = try Data(contentsOf: entitlementsURL)
    let plist = try PropertyListSerialization.propertyList(
      from: data,
      options: [],
      format: nil
    ) as? [String: Bool]

    // 桌面歌词插件通过 loopback 连接 LDDC，因此 Release 必须同时允许客户端连接和服务端监听。
    // JIT 仍只属于 DebugProfile，不能因为原生测试而进入正式构建。
    XCTAssertEqual(plist?["com.apple.security.app-sandbox"], true)
    XCTAssertEqual(plist?["com.apple.security.network.client"], true)
    XCTAssertEqual(plist?["com.apple.security.network.server"], true)
    XCTAssertEqual(plist?["com.apple.security.files.user-selected.read-write"], true)
    XCTAssertNil(plist?["com.apple.security.cs.allow-jit"])
  }

  func testDragDropPayloadUsesFlutterCoordinatesAndOnlyFileUrls() {
    XCTAssertEqual(
      DesktopDragDropPayloadBuilder.flutterY(localY: 30, contentHeight: 120),
      90
    )
    let paths = DesktopDragDropPayloadBuilder.filePaths(from: [
      URL(fileURLWithPath: "/tmp/song.flac"),
      URL(string: "https://example.invalid/song.flac")!,
    ])
    XCTAssertEqual(paths, ["/tmp/song.flac"])
  }

  func testDesktopWindowGeometryKeepsPreferredContentSizeWhenItFits() {
    let preferred = DesktopWindowGeometry.preferredContentSize
    let fitted = DesktopWindowGeometry.fittedContentSize(
      preferred: preferred,
      available: NSSize(width: 1920, height: 1000)
    )

    XCTAssertEqual(preferred.width, 1280)
    XCTAssertEqual(preferred.height, 720)
    XCTAssertEqual(DesktopWindowGeometry.minimumContentSize.width, 960)
    XCTAssertEqual(DesktopWindowGeometry.minimumContentSize.height, 540)
    XCTAssertEqual(fitted, preferred)
  }

  func testDesktopWindowGeometryScalesDownWithoutChangingAspectRatio() {
    let fitted = DesktopWindowGeometry.fittedContentSize(
      preferred: DesktopWindowGeometry.preferredContentSize,
      available: NSSize(width: 1000, height: 600)
    )

    XCTAssertEqual(fitted.width, 1000)
    XCTAssertEqual(fitted.height, 562)
    XCTAssertEqual(fitted.width / fitted.height, 16.0 / 9.0, accuracy: 0.02)
  }

  func testDesktopWindowGeometryDoesNotShrinkBelowSupportedContentSize() {
    let fitted = DesktopWindowGeometry.fittedContentSize(
      preferred: DesktopWindowGeometry.preferredContentSize,
      available: NSSize(width: 800, height: 450)
    )

    XCTAssertEqual(fitted, DesktopWindowGeometry.minimumContentSize)
  }

  func testDefaultSaveRootCommitsBookmarkAndReleasesPreviousScope() throws {
    let defaults = makeSaveRootDefaults()
    let first = URL(fileURLWithPath: "/fixtures/Music/first", isDirectory: true)
    let second = URL(fileURLWithPath: "/fixtures/Music/second", isDirectory: true)
    var stoppedPaths: [String] = []
    let access = makeSaveRootAccess(
      defaults: defaults,
      start: { _ in true },
      stop: { stoppedPaths.append($0.path) }
    )

    XCTAssertEqual(try access.prepare(url: first), first.path)
    XCTAssertTrue(access.activate(path: first.path))
    XCTAssertEqual(try access.prepare(url: second), second.path)
    XCTAssertTrue(access.activate(path: second.path))

    XCTAssertEqual(defaults.string(forKey: "defaultSaveRoot.path"), second.path)
    XCTAssertEqual(defaults.data(forKey: "defaultSaveRoot.bookmark"), Data(second.path.utf8))
    XCTAssertNil(defaults.data(forKey: "defaultSaveRoot.pendingBookmark"))
    XCTAssertEqual(stoppedPaths, [first.path])
    access.stopAccessing()
    XCTAssertEqual(stoppedPaths, [first.path, second.path])
  }

  func testDefaultSaveRootRestoresCommittedBookmarkAfterRestart() throws {
    let defaults = makeSaveRootDefaults()
    let selected = URL(fileURLWithPath: "/fixtures/Music", isDirectory: true)
    let first = makeSaveRootAccess(defaults: defaults, start: { _ in true })
    XCTAssertEqual(try first.prepare(url: selected), selected.path)
    XCTAssertTrue(first.activate(path: selected.path))
    first.stopAccessing()

    var startedPaths: [String] = []
    var stoppedPaths: [String] = []
    let restarted = makeSaveRootAccess(
      defaults: defaults,
      start: { startedPaths.append($0.path); return true },
      stop: { stoppedPaths.append($0.path) }
    )
    XCTAssertTrue(restarted.restore(path: selected.path))
    XCTAssertEqual(startedPaths, [selected.path])
    restarted.stopAccessing()
    XCTAssertEqual(stoppedPaths, [selected.path])
  }

  func testDefaultSaveRootRecoversSelectionCommittedBeforeCrash() throws {
    let defaults = makeSaveRootDefaults()
    let selected = URL(fileURLWithPath: "/fixtures/Music", isDirectory: true)
    let interrupted = makeSaveRootAccess(defaults: defaults, start: { _ in true })
    XCTAssertEqual(try interrupted.prepare(url: selected), selected.path)
    interrupted.stopAccessing()

    let restarted = makeSaveRootAccess(defaults: defaults, start: { _ in true })
    XCTAssertTrue(restarted.restore(path: selected.path))
    XCTAssertEqual(defaults.string(forKey: "defaultSaveRoot.path"), selected.path)
    XCTAssertNil(defaults.data(forKey: "defaultSaveRoot.pendingBookmark"))
    restarted.stopAccessing()
  }

  func testDefaultSaveRootReusesPreparedScopeDuringInProcessRestore() throws {
    let defaults = makeSaveRootDefaults()
    let selected = URL(fileURLWithPath: "/fixtures/Music", isDirectory: true)
    var startCount = 0
    var stoppedPaths: [String] = []
    let access = makeSaveRootAccess(
      defaults: defaults,
      start: { _ in
        startCount += 1
        return true
      },
      stop: { stoppedPaths.append($0.path) }
    )

    XCTAssertEqual(try access.prepare(url: selected), selected.path)
    XCTAssertTrue(access.restore(path: selected.path))
    XCTAssertEqual(startCount, 1)
    XCTAssertTrue(stoppedPaths.isEmpty)
    XCTAssertNil(defaults.string(forKey: "defaultSaveRoot.pendingPath"))
    access.stopAccessing()
    XCTAssertEqual(stoppedPaths, [selected.path])
  }

  func testDefaultSaveRootRecoversCommittedBookmarkFromInterruptedCleanup() {
    let defaults = makeSaveRootDefaults()
    let selected = URL(fileURLWithPath: "/fixtures/Music", isDirectory: true)
    defaults.set(selected.path, forKey: "defaultSaveRoot.pendingPath")
    defaults.set(selected.path, forKey: "defaultSaveRoot.path")
    defaults.set(Data(selected.path.utf8), forKey: "defaultSaveRoot.bookmark")
    var startedPaths: [String] = []
    let access = makeSaveRootAccess(
      defaults: defaults,
      start: { startedPaths.append($0.path); return true }
    )

    XCTAssertTrue(access.restore(path: selected.path))
    XCTAssertEqual(startedPaths, [selected.path])
    XCTAssertNil(defaults.string(forKey: "defaultSaveRoot.pendingPath"))
    XCTAssertNil(defaults.data(forKey: "defaultSaveRoot.pendingBookmark"))
    access.stopAccessing()
  }

  func testDefaultSaveRootRejectsMismatchedBookmarkAndStopsItsScope() {
    let defaults = makeSaveRootDefaults()
    let requested = "/fixtures/Music"
    let resolved = URL(fileURLWithPath: "/fixtures/Other", isDirectory: true)
    defaults.set(requested, forKey: "defaultSaveRoot.path")
    defaults.set(Data(requested.utf8), forKey: "defaultSaveRoot.bookmark")
    var stoppedPaths: [String] = []
    let access = MacOSDefaultSaveRootAccess(
      defaults: defaults,
      containerRoot: URL(fileURLWithPath: "/Applications/LDDC", isDirectory: true),
      createBookmark: { Data($0.path.utf8) },
      resolveBookmark: { _ in (resolved, false) },
      startAccessing: { _ in true },
      stopAccessing: { stoppedPaths.append($0.path) }
    )

    XCTAssertFalse(access.restore(path: requested))
    XCTAssertEqual(stoppedPaths, [resolved.path])
  }

  func testDefaultSaveRootRejectsStaleBookmarkForReselection() {
    let defaults = makeSaveRootDefaults()
    let selected = "/fixtures/Music"
    defaults.set(selected, forKey: "defaultSaveRoot.path")
    defaults.set(Data(selected.utf8), forKey: "defaultSaveRoot.bookmark")
    var startCount = 0
    let access = MacOSDefaultSaveRootAccess(
      defaults: defaults,
      containerRoot: URL(fileURLWithPath: "/Applications/LDDC", isDirectory: true),
      createBookmark: { Data($0.path.utf8) },
      resolveBookmark: { _ in
        (URL(fileURLWithPath: selected, isDirectory: true), true)
      },
      startAccessing: { _ in
        startCount += 1
        return true
      },
      stopAccessing: { _ in }
    )

    XCTAssertFalse(access.restore(path: selected))
    XCTAssertEqual(startCount, 0)
  }

  func testDefaultSaveRootCancellationPreservesCommittedBookmark() throws {
    let defaults = makeSaveRootDefaults()
    let committedPath = "/fixtures/Music/current"
    let selected = URL(
      fileURLWithPath: "/fixtures/Music/next",
      isDirectory: true
    )
    let committedBookmark = Data(committedPath.utf8)
    defaults.set(committedPath, forKey: "defaultSaveRoot.path")
    defaults.set(committedBookmark, forKey: "defaultSaveRoot.bookmark")
    var stoppedPaths: [String] = []
    let access = makeSaveRootAccess(
      defaults: defaults,
      start: { _ in true },
      stop: { stoppedPaths.append($0.path) }
    )

    XCTAssertEqual(try access.prepare(url: selected), selected.path)
    access.cancelPreparedAccess()

    XCTAssertEqual(defaults.string(forKey: "defaultSaveRoot.path"), committedPath)
    XCTAssertEqual(
      defaults.data(forKey: "defaultSaveRoot.bookmark"),
      committedBookmark
    )
    XCTAssertNil(defaults.string(forKey: "defaultSaveRoot.pendingPath"))
    XCTAssertNil(defaults.data(forKey: "defaultSaveRoot.pendingBookmark"))
    XCTAssertEqual(stoppedPaths, [selected.path])
  }

  func testDefaultSaveRootDoesNotPersistSelectionWhenBookmarkCreationFails() {
    let defaults = makeSaveRootDefaults()
    let selected = URL(fileURLWithPath: "/fixtures/Music", isDirectory: true)
    let access = MacOSDefaultSaveRootAccess(
      defaults: defaults,
      containerRoot: URL(fileURLWithPath: "/Applications/LDDC", isDirectory: true),
      createBookmark: { _ in throw CocoaError(.fileReadNoPermission) },
      resolveBookmark: { _ in (selected, false) },
      startAccessing: { _ in true },
      stopAccessing: { _ in }
    )

    XCTAssertThrowsError(try access.prepare(url: selected))
    XCTAssertNil(defaults.string(forKey: "defaultSaveRoot.pendingPath"))
    XCTAssertNil(defaults.data(forKey: "defaultSaveRoot.pendingBookmark"))
  }

  private func makeSaveRootDefaults() -> UserDefaults {
    let suite = "LDDC.RunnerTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    addTeardownBlock {
      defaults.removePersistentDomain(forName: suite)
    }
    return defaults
  }

  private func makeSaveRootAccess(
    defaults: UserDefaults,
    start: @escaping (URL) -> Bool,
    stop: @escaping (URL) -> Void = { _ in }
  ) -> MacOSDefaultSaveRootAccess {
    MacOSDefaultSaveRootAccess(
      defaults: defaults,
      containerRoot: URL(fileURLWithPath: "/Applications/LDDC", isDirectory: true),
      createBookmark: { Data($0.path.utf8) },
      resolveBookmark: { data in
        (
          URL(
            fileURLWithPath: String(decoding: data, as: UTF8.self),
            isDirectory: true
          ),
          false
        )
      },
      startAccessing: start,
      stopAccessing: stop
    )
  }
}
