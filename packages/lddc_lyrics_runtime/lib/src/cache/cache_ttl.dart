/// 统一缓存 TTL 策略常量（按Python版链路习惯值）。
class CacheTtl {
  CacheTtl._();

  /// 翻译缓存：4 小时。
  static const Duration translate = Duration(hours: 4);
}
