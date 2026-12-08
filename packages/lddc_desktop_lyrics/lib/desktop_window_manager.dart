// 桌面端使用上游窗口事件接口，Web 入口避开该接口的无条件 FFI 导入。
// ignore_for_file: deprecated_member_use

export 'package:window_manager/legacy.dart'
    if (dart.library.js_interop) 'src/window/desktop_window_manager_web.dart'
    show DragToResizeArea, TitleBarStyle, WindowListener, windowManager;
