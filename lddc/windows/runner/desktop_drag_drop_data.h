#ifndef RUNNER_DESKTOP_DRAG_DROP_DATA_H_
#define RUNNER_DESKTOP_DRAG_DROP_DATA_H_

#include <windows.h>

#include <cstdint>
#include <string>
#include <vector>

namespace lddc::windows {

// 直接测试被拖放插件复用的 HGLOBAL 读取与 Unicode 文本解码实现。
bool CopyHGlobalBytes(HGLOBAL global, std::vector<uint8_t>* bytes);
std::string DecodeUnicodeTextBytes(const std::vector<uint8_t>& bytes);

}  // namespace lddc::windows

#endif  // RUNNER_DESKTOP_DRAG_DROP_DATA_H_
