// 新版 window_manager 仍提供原有窗口事件接口，绑定由 runner 提供的窗口句柄。
// ignore_for_file: deprecated_member_use

import 'dart:ffi';
import 'dart:io';

import 'package:lddc_desktop_lyrics/lddc_desktop_lyrics.dart';
import 'package:window_manager/window_manager.dart' show Window;

Future<void> bindDesktopHostWindow() async {
  if (!Platform.isWindows && !Platform.isMacOS && !Platform.isLinux) {
    return;
  }
  // 不能按前台窗口查找。主窗口、浮窗和选择器各有独立 engine，启动时也可能隐藏。
  final int? address = await desktopWindowStyleChannel.invokeMethod<int>(
    'getNativeWindow',
  );
  if (address == null || address == 0) {
    throw StateError('当前 Flutter engine 没有关联的桌面窗口');
  }
  windowManager.bindWindow(
    Window.createWithNativeWindow(Pointer<Void>.fromAddress(address)),
  );
}
