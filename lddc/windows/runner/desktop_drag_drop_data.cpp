#include "desktop_drag_drop_data.h"

#include <cstring>

#include "utils.h"

namespace lddc::windows {
namespace {

constexpr size_t kPrivateDataMaxBytes = 1024 * 1024;

}  // namespace

bool CopyHGlobalBytes(HGLOBAL global, std::vector<uint8_t>* bytes) {
  if (global == nullptr || bytes == nullptr) {
    return false;
  }
  const SIZE_T size = ::GlobalSize(global);
  if (size == 0 || size > kPrivateDataMaxBytes) {
    return false;
  }
  const void* locked = ::GlobalLock(global);
  if (locked == nullptr) {
    return false;
  }
  const auto* first = static_cast<const uint8_t*>(locked);
  bytes->assign(first, first + size);
  ::GlobalUnlock(global);
  return true;
}

std::string DecodeUnicodeTextBytes(const std::vector<uint8_t>& bytes) {
  if (bytes.size() < sizeof(wchar_t) || bytes.size() % sizeof(wchar_t) != 0) {
    return std::string();
  }
  // 在原始载荷大小范围内查找终止符，不把不可信 HGLOBAL 交给 wcslen。
  std::wstring text(bytes.size() / sizeof(wchar_t), L'\0');
  std::memcpy(text.data(), bytes.data(), bytes.size());
  const size_t end = text.find(L'\0');
  if (end == std::wstring::npos) {
    return std::string();
  }
  return Utf8FromUtf16(text.data(), end);
}

}  // namespace lddc::windows
