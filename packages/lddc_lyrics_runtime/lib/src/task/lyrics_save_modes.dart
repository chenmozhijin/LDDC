/// 保存位置与命名策略；数值仅用于兼容 Python 配置，所有流程使用同一组枚举。
enum LocalMatchSaveMode {
  mirror(0),
  song(1),
  specify(2);

  const LocalMatchSaveMode(this.code);
  final int code;
}

enum LocalMatchFileNameMode {
  formatByLyrics(0),
  formatBySong(1),
  song(2);

  const LocalMatchFileNameMode(this.code);
  final int code;
}

enum LocalMatchSaveToTagMode {
  onlyFile(0),
  onlyTag(1),
  both(2);

  const LocalMatchSaveToTagMode(this.code);
  final int code;
}
