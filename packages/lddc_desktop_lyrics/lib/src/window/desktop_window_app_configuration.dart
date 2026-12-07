import 'package:flutter/foundation.dart';

/// 子窗口所需的最小应用级显示配置。
///
/// locale 与主题模式原先只在子窗口创建时从磁盘读取。主窗口配置变化后，现通过
/// 已有内容快照传递此投影，避免子窗口重建完整配置仓储或 Provider 树。
@immutable
class DesktopWindowAppConfiguration {
  const DesktopWindowAppConfiguration({
    required this.revision,
    required this.localeTag,
    required this.themeMode,
  });

  static const DesktopWindowAppConfiguration defaults =
      DesktopWindowAppConfiguration(
        revision: 0,
        localeTag: null,
        themeMode: 'auto',
      );

  final int revision;
  final String? localeTag;
  final String themeMode;

  @override
  bool operator ==(Object other) {
    return other is DesktopWindowAppConfiguration &&
        revision == other.revision &&
        localeTag == other.localeTag &&
        themeMode == other.themeMode;
  }

  @override
  int get hashCode => Object.hash(revision, localeTag, themeMode);

  Map<String, Object?> toJson() => <String, Object?>{
    'revision': revision,
    'localeTag': localeTag,
    'themeMode': themeMode,
  };

  factory DesktopWindowAppConfiguration.fromMap(Map<Object?, Object?> map) {
    return DesktopWindowAppConfiguration(
      revision: _readInt(map['revision']) ?? 0,
      localeTag: map['localeTag']?.toString(),
      themeMode: _readThemeMode(map['themeMode']),
    );
  }
}

/// 子窗口根应用共享一个 notifier；旧内容到达时由配置 revision 阻止回滚。
final class DesktopWindowAppConfigurationRuntime {
  DesktopWindowAppConfigurationRuntime._();

  static final DesktopWindowAppConfigurationRuntime instance =
      DesktopWindowAppConfigurationRuntime._();

  final ValueNotifier<DesktopWindowAppConfiguration?> configuration =
      ValueNotifier<DesktopWindowAppConfiguration?>(null);

  bool applyIfNewer(DesktopWindowAppConfiguration next) {
    final DesktopWindowAppConfiguration? current = configuration.value;
    if (current != null && next.revision <= current.revision) {
      return false;
    }
    configuration.value = next;
    return true;
  }

  void clear() {
    configuration.value = null;
  }

  @visibleForTesting
  void debugResetForTests() => clear();
}

int? _readInt(Object? value) {
  if (value is int) return value;
  if (value is num && value.isFinite && value == value.truncateToDouble()) {
    return value.toInt();
  }
  if (value is String) return int.tryParse(value);
  return null;
}

String _readThemeMode(Object? value) {
  return switch (value) {
    'light' || 'dark' => value as String,
    _ => 'auto',
  };
}
