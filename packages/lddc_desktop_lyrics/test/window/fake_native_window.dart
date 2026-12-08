import 'dart:async';
import 'dart:ui' as ui;

import 'package:nativeapi/nativeapi.dart';
import 'package:window_manager/window_manager.dart'
    show RectToNative, SizeToNative;

// 在原生窗口边界记录调用，测试仍通过 window_manager 的实际适配层执行。
class FakeNativeWindow implements Window {
  final List<String> calls = <String>[];
  bool minimized = false;
  bool alwaysOnTop = false;
  bool visible = false;
  bool frameless = false;
  ui.Size? configuredMinimumSize;

  @override
  WindowId get id => 4242;

  @override
  bool get isVisible => visible;

  @override
  bool get isMaximized => false;

  @override
  bool get isFullScreen => false;

  @override
  bool get isMinimized {
    calls.add('isMinimized');
    return minimized;
  }

  @override
  bool get isAlwaysOnTop {
    calls.add('isAlwaysOnTop');
    return alwaysOnTop;
  }

  @override
  set isAlwaysOnTop(bool value) {
    calls.add('setAlwaysOnTop');
    alwaysOnTop = value;
  }

  @override
  bool get isFrameless => frameless;

  @override
  bool setFrameless(bool value) {
    calls.add('setFrameless');
    frameless = value;
    return true;
  }

  @override
  set titleBarStyle(TitleBarStyle value) {
    calls.add('setTitleBarStyle');
    frameless = false;
  }

  @override
  set isWindowControlButtonsVisible(bool value) {}

  @override
  set hasShadow(bool value) {
    calls.add('setHasShadow');
  }

  @override
  bool setIgnoreMouseEvents(bool ignore, bool forward) {
    calls.add('setIgnoreMouseEvents');
    return true;
  }

  @override
  set opacity(double value) {}

  @override
  set backgroundColor(Color value) {}

  @override
  Rectangle bounds = const ui.Rect.fromLTWH(20, 30, 1200, 150).toNative();

  @override
  set minimumSize(Size value) {
    configuredMinimumSize = ui.Size(value.width, value.height);
  }

  @override
  void setSize(Size size, bool animate) {
    bounds = Rectangle(
      x: bounds.x,
      y: bounds.y,
      width: size.width,
      height: size.height,
    );
  }

  @override
  Size get size => ui.Size(bounds.width, bounds.height).toNative();

  @override
  void restore() {
    calls.add('restore');
    minimized = false;
  }

  @override
  void show() {
    calls.add('show');
    visible = true;
  }

  @override
  void hide() {
    calls.add('hide');
    visible = false;
  }

  @override
  void focus() => calls.add('focus');

  @override
  bool close() {
    calls.add('close');
    return true;
  }

  @override
  ListenerId addListener(FutureOr<void> Function(WindowEvent) callback) => 1;

  @override
  bool removeListener(ListenerId listenerId) => true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
