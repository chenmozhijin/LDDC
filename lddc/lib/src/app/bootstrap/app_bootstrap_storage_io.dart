import 'dart:io';

import 'package:flutter/services.dart';

import '../../core/config/config.dart';
import '../../core/logging/logging.dart';
import '../../core/storage/app_storage_paths_port.dart';
import '../../infra/storage/app_storage_paths.dart';
import '../../infra/storage/default_config_storage.dart';

const MethodChannel _macOSDefaultSaveRootChannel = MethodChannel(
  'lddc/macos_default_save_root',
);

ConfigRepository createBootstrapConfigRepository() {
  final AppLogger logger = AppLogger.scope('config');
  return DefaultConfigRepository(
    storage: createDefaultConfigStorage(),
    defaultSavePathResolver: () async {
      final directory = await AppStoragePaths()
          .resolveDefaultSaveLyricsDirectory();
      return directory.path;
    },
    diagnosticSink: (String message, Map<String, Object?> fields) {
      logger.warning(message, fields: fields);
    },
  );
}

void registerBootstrapStoragePorts() {
  AppStoragePathsRegistry.register(AppStoragePaths());
}

Future<String?> pickMacOSDefaultSaveDirectory({
  String? initialDirectory,
}) async {
  if (!Platform.isMacOS) return null;
  final Map<Object?, Object?>? result = await _macOSDefaultSaveRootChannel
      .invokeMapMethod<Object?, Object?>(
        'prepareDefaultSaveDirectory',
        <String, Object?>{'initialDirectory': initialDirectory},
      );
  return result?['path'] as String?;
}

Future<bool> restoreMacOSDefaultSaveDirectory(String path) async {
  if (!Platform.isMacOS) return true;
  return await _macOSDefaultSaveRootChannel.invokeMethod<bool>(
        'restoreDefaultSaveDirectory',
        <String, Object?>{'path': path},
      ) ??
      false;
}

Future<bool> activateMacOSDefaultSaveDirectory(String path) async {
  if (!Platform.isMacOS) return true;
  return await _macOSDefaultSaveRootChannel.invokeMethod<bool>(
        'activateDefaultSaveDirectory',
        <String, Object?>{'path': path},
      ) ??
      false;
}

Future<void> cancelPreparedMacOSDefaultSaveDirectory() async {
  if (!Platform.isMacOS) return;
  await _macOSDefaultSaveRootChannel.invokeMethod<void>(
    'cancelPreparedDefaultSaveDirectory',
  );
}
