#include "utils.h"

#include <windows.h>

#include <cwchar>
#include <limits>

std::string Utf8FromUtf16(const wchar_t* utf16_string) {
  if (utf16_string == nullptr) {
    return std::string();
  }
  return Utf8FromUtf16(utf16_string, wcslen(utf16_string));
}

std::string Utf8FromUtf16(const wchar_t* utf16_string, size_t length) {
  if (utf16_string == nullptr || length == 0 ||
      length > static_cast<size_t>((std::numeric_limits<int>::max)())) {
    return std::string();
  }
  const int input_length = static_cast<int>(length);
  const int required_length = ::WideCharToMultiByte(
      CP_UTF8, WC_ERR_INVALID_CHARS, utf16_string, input_length, nullptr, 0,
      nullptr, nullptr);
  // Windows API 失败时返回 0；必须先检查，再创建目标字符串以免发生长度下溢。
  if (required_length <= 0) {
    return std::string();
  }
  const size_t target_length = static_cast<size_t>(required_length);
  std::string utf8_string;
  if (target_length > utf8_string.max_size()) {
    return utf8_string;
  }
  utf8_string.resize(target_length);
  const int converted_length = ::WideCharToMultiByte(
      CP_UTF8, WC_ERR_INVALID_CHARS, utf16_string, input_length,
      utf8_string.data(), static_cast<int>(target_length), nullptr, nullptr);
  if (converted_length <= 0) {
    return std::string();
  }
  return utf8_string;
}
