export 'package:window_manager/window_manager.dart'
    show DragToResizeArea, TitleBarStyle;

// Web 会引用公共窗口组件的类型，但不会创建原生桌面窗口。
// 旧版接口直接导入 dart:ffi，浏览器构建只能加载以下入口。
dynamic get windowManager => throw UnsupportedError('Web 不支持原生桌面窗口');

mixin WindowListener {
  void onWindowClose() {}
  void onWindowFocus() {}
  void onWindowMinimize() {}
  void onWindowMaximize() {}
  void onWindowRestore() {}
  void onWindowResize() {}
  void onWindowResized() {}
  void onWindowMove() {}
  void onWindowMoved() {}
}
