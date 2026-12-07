import 'app_config.dart';

/// OpenAI 兼容接口预设的集中描述。
///
/// `OpenAiProfile` 只负责保存配置文件中的枚举值；不同供应商的默认地址、
/// 展示名称以及请求体私有字段都集中放在这里。这样新增供应商时只改这一处，
/// 设置页和请求执行器不会继续各自维护一份容易漏改的 switch。
class OpenAiProfileSpec {
  const OpenAiProfileSpec._({required this.defaultBaseUrl});

  final String defaultBaseUrl;

  /// 非自定义预设选择后自动写入默认 Base URL。
  bool get shouldFillDefaultBaseUrl => defaultBaseUrl.isNotEmpty;

  static OpenAiProfileSpec of(OpenAiProfile profile) {
    return switch (profile) {
      OpenAiProfile.custom => const OpenAiProfileSpec._(defaultBaseUrl: ''),
      OpenAiProfile.openRouter => const OpenAiProfileSpec._(
        defaultBaseUrl: 'https://openrouter.ai/api/v1',
      ),
      OpenAiProfile.siliconFlow => const OpenAiProfileSpec._(
        defaultBaseUrl: 'https://api.siliconflow.cn/v1',
      ),
      OpenAiProfile.deepSeek => const OpenAiProfileSpec._(
        defaultBaseUrl: 'https://api.deepseek.com',
      ),
      OpenAiProfile.kimi => const OpenAiProfileSpec._(
        defaultBaseUrl: 'https://api.moonshot.cn/v1',
      ),
    };
  }
}
