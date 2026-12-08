import Cocoa
import FlutterMacOS
import desktop_multi_window

enum DesktopDragDropPayloadBuilder {
  static func flutterY(localY: CGFloat, contentHeight: CGFloat) -> Double {
    return Double(contentHeight - localY)
  }

  static func filePaths(from urls: [URL]) -> [String] {
    return urls.filter { $0.isFileURL }.map { $0.path }
  }
}

enum DesktopWindowGeometry {
  static let preferredContentSize = NSSize(width: 1280, height: 720)
  static let minimumContentSize = NSSize(width: 960, height: 540)

  static func fittedContentSize(
    preferred: NSSize,
    available: NSSize
  ) -> NSSize {
    guard preferred.width > 0, preferred.height > 0 else {
      return NSSize(width: 1, height: 1)
    }
    let scale = min(
      1,
      min(
        max(available.width, 1) / preferred.width,
        max(available.height, 1) / preferred.height
      )
    )
    return NSSize(
      width: max(minimumContentSize.width, floor(preferred.width * scale)),
      height: max(minimumContentSize.height, floor(preferred.height * scale))
    )
  }

  static func applyInitialBounds(to window: NSWindow) {
    let preferred = preferredContentSize
    // contentMinSize 使用内容区语义，不包含标题栏。必须在 Flutter controller
    // 创建前设置，避免用户缩小时先生成无效 surface 再被系统拉回。
    window.contentMinSize = minimumContentSize
    guard let screen = window.screen ?? NSScreen.main else {
      window.setContentSize(preferred)
      return
    }
    let preferredFrame = window.frameRect(
      forContentRect: NSRect(origin: .zero, size: preferred)
    )
    let frameExtraWidth = max(0, preferredFrame.width - preferred.width)
    let frameExtraHeight = max(0, preferredFrame.height - preferred.height)
    let availableContent = NSSize(
      width: max(1, screen.visibleFrame.width - frameExtraWidth),
      height: max(1, screen.visibleFrame.height - frameExtraHeight)
    )

    // visibleFrame 已排除菜单栏与 Dock。先在 Flutter controller 创建前完成
    // 尺寸适配，可避免首帧之后重建 Metal surface 或出现可见的二次缩放。
    window.setContentSize(
      fittedContentSize(preferred: preferred, available: availableContent)
    )
    window.center()
  }
}

class MainFlutterWindow: NSWindow {
  private var desktopDragDropChannel: FlutterMethodChannel?
  private var defaultSaveRootChannel: FlutterMethodChannel?

  override func awakeFromNib() {
    DesktopWindowGeometry.applyInitialBounds(to: self)
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)
    desktopDragDropChannel = FlutterMethodChannel(
      name: "lddc/desktop_drag_drop",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    defaultSaveRootChannel = FlutterMethodChannel(
      name: "lddc/macos_default_save_root",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    defaultSaveRootChannel?.setMethodCallHandler { call, result in
      switch call.method {
      case "prepareDefaultSaveDirectory":
        let arguments = call.arguments as? [String: Any]
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if let initialPath = arguments?["initialDirectory"] as? String,
          !initialPath.isEmpty {
          panel.directoryURL = URL(fileURLWithPath: initialPath, isDirectory: true)
        }
        guard panel.runModal() == .OK, let selectedURL = panel.url else {
          result(nil)
          return
        }
        do {
          let path = try MacOSDefaultSaveRootAccess.shared.prepare(url: selectedURL)
          result(["path": path])
        } catch {
          result(
            FlutterError(
              code: "security_scope_failed",
              message: "无法为所选保存目录建立持久授权",
              details: nil
            )
          )
        }
      case "activateDefaultSaveDirectory":
        let path = (call.arguments as? [String: Any])?["path"] as? String ?? ""
        result(MacOSDefaultSaveRootAccess.shared.activate(path: path))
      case "restoreDefaultSaveDirectory":
        let path = (call.arguments as? [String: Any])?["path"] as? String ?? ""
        result(MacOSDefaultSaveRootAccess.shared.restore(path: path))
      case "cancelPreparedDefaultSaveDirectory":
        MacOSDefaultSaveRootAccess.shared.cancelPreparedAccess()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    registerForDraggedTypes([.fileURL])

    RegisterGeneratedPlugins(registry: flutterViewController)
    Self.registerDesktopWindowStyleChannel(for: flutterViewController)
    FlutterMultiWindowPlugin.setOnWindowCreatedCallback { controller in
      RegisterGeneratedPlugins(registry: controller)
      MainFlutterWindow.registerDesktopWindowStyleChannel(for: controller)
    }

    super.awakeFromNib()

  }

  private static func registerDesktopWindowStyleChannel(for controller: FlutterViewController) {
    let channel = FlutterMethodChannel(
      name: "lddc/desktop_window_style", binaryMessenger: controller.engine.binaryMessenger)
    channel.setMethodCallHandler { [weak controller] call, result in
      guard call.method == "getNativeWindow" else {
        result(FlutterMethodNotImplemented)
        return
      }
      // 取承载这一 engine 的窗口，隐藏时也不会误取另一个活动窗口。
      guard let window = controller?.view.window else {
        result(nil)
        return
      }
      result(Int(bitPattern: Unmanaged.passUnretained(window).toOpaque()))
    }
  }

  @objc func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    sendDesktopDragEvent(method: "dragEnter", sender: sender, includeFiles: false)
    return .copy
  }

  @objc func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    sendDesktopDragEvent(method: "dragUpdate", sender: sender, includeFiles: false)
    return .copy
  }

  @objc func draggingExited(_ sender: NSDraggingInfo?) {
    if let sender {
      sendDesktopDragEvent(method: "dragLeave", sender: sender, includeFiles: false)
    } else {
      desktopDragDropChannel?.invokeMethod("dragLeave", arguments: [
        "platform": "macos",
        "x": 0.0,
        "y": 0.0,
        "coordinateSpace": "logical",
        "formats": [],
        "files": [],
        "privateData": [:],
      ])
    }
  }

  @objc func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    sendDesktopDragEvent(method: "performDrop", sender: sender, includeFiles: true)
    return true
  }

  private func sendDesktopDragEvent(
    method: String,
    sender: NSDraggingInfo,
    includeFiles: Bool
  ) {
    guard let contentView else {
      return
    }
    let localPoint = contentView.convert(sender.draggingLocation, from: nil)
    let pasteboard = sender.draggingPasteboard
    let formats = pasteboard.types?.map { $0.rawValue } ?? []
    var files: [String] = []
    if includeFiles,
      let urls = pasteboard.readObjects(
        forClasses: [NSURL.self],
        options: [.urlReadingFileURLsOnly: true]
      ) as? [URL]
    {
      files = DesktopDragDropPayloadBuilder.filePaths(from: urls)
    }

    // macOS 拖放坐标原点在左下角；Dart 侧命中测试使用 Flutter 的左上角坐标。
    desktopDragDropChannel?.invokeMethod(method, arguments: [
      "platform": "macos",
      "x": Double(localPoint.x),
      "y": DesktopDragDropPayloadBuilder.flutterY(
        localY: localPoint.y,
        contentHeight: contentView.bounds.height
      ),
      "coordinateSpace": "logical",
      "formats": formats,
      "files": files,
      "privateData": [:],
    ])
  }
}
