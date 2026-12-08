import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lddc/src/core/config/config.dart';
import 'package:lddc/src/core/config/config_legacy_keys.dart';
import 'package:lddc/src/infra/storage/legacy_config_file_codec.dart';

void main() {
  const codec = LegacyConfigFileCodec();
  test('Python默认配置全部键值往返保留，仅增加显式legacy版本', () {
    final pythonConfig = _readPythonDefaultConfig();
    final decoded = codec.decode(pythonConfig);
    final encoded = codec.encode(decoded);
    expect(decoded[configSchemaVersionKey], 0);
    expect(encoded, {...pythonConfig, configSchemaVersionKey: 0});
    for (final legacyKey in pythonConfig.keys) {
      final currentKey = LegacyConfigKeyMap.legacyToCurrent[legacyKey];
      if (currentKey == null) continue;
      expect(decoded.containsKey(legacyKey), isFalse);
      expect(decoded[currentKey], pythonConfig[legacyKey]);
    }
  });
  test('编解码器深拷贝Python嵌套配置，不修改调用方对象', () {
    final pythonConfig = _readPythonDefaultConfig();
    final original =
        pythonConfig['desktop_lyrics_played_colors']! as List<Object?>;
    final decoded = codec.decode(pythonConfig);
    final colors =
        decoded[LegacyConfigKeyMap
                .legacyToCurrent['desktop_lyrics_played_colors']]!
            as List<Object?>;
    (colors.first! as List<Object?>)[0] = 99;
    expect((original.first! as List<Object?>).first, 0);
  });
  test('无版本Python配置先映射再迁移，持久化后不再重复迁移', () {
    final legacy = codec.decode({
      'language': 'en',
      'unknown': {
        'nested': [1, 2],
      },
    });
    final first = ConfigMigrator.migrate(legacy);
    expect(first.sourceVersion, 0);
    expect(first.values?[ConfigKey.appLanguage], 'en');
    final stored = codec.encode(first.values!);
    expect(stored[configSchemaVersionKey], ConfigDefaults.currentSchemaVersion);
    expect(stored['language'], 'en');
    final second = ConfigMigrator.migrate(codec.decode(stored));
    expect(second.changed, isFalse);
    expect(second.values?['unknown'], {
      'nested': [1, 2],
    });
  });
  test('未来版本及新旧键冲突往返不丢失', () {
    final decoded = codec.decode({
      configSchemaVersionKey: 999,
      'language': 'zh',
      ConfigKey.appLanguage: 'en',
      'future': {'x': true},
    });
    expect(decoded[ConfigKey.appLanguage], 'en');
    final stored = codec.encode(decoded);
    expect(stored[configSchemaVersionKey], 999);
    expect(stored['language'], 'en');
    expect(codec.decode(stored), decoded);
  });
}

Map<String, Object?> _readPythonDefaultConfig() => Map<String, Object?>.from(
  jsonDecode(File('test/data/python_default_config.json').readAsStringSync())
      as Map,
);
