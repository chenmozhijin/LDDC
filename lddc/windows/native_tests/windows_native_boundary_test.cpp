#include <windows.h>

#include <algorithm>
#include <climits>
#include <cstdint>
#include <cstring>
#include <iostream>
#include <iterator>
#include <string>
#include <vector>

#include "desktop_drag_drop_data.h"
#include "utils.h"

namespace {

int failures = 0;

void Expect(bool condition, const char* description) {
  if (!condition) {
    ++failures;
    std::cerr << "FAIL: " << description << '\n';
  }
}

HGLOBAL MakeGlobalBlock(const void* data, size_t size) {
  HGLOBAL global = ::GlobalAlloc(GMEM_MOVEABLE, size);
  if (global == nullptr) {
    return nullptr;
  }
  void* locked = ::GlobalLock(global);
  if (locked == nullptr) {
    ::GlobalFree(global);
    return nullptr;
  }
  std::memcpy(locked, data, size);
  ::GlobalUnlock(global);
  return global;
}

void TestExplicitUtf16Lengths() {
  // 载荷没有结尾 NUL，转换必须严格遵守调用方给出的 code-unit 数量。
  const wchar_t valid[] = {L'A', static_cast<wchar_t>(0xD83D),
                           static_cast<wchar_t>(0xDCA9)};
  Expect(Utf8FromUtf16(valid, 3) == std::string("A\xF0\x9F\x92\xA9"),
         "explicit UTF-16 length converts a non-terminated surrogate pair");

  const wchar_t embedded_null[] = {L'A', L'\0', L'B'};
  Expect(Utf8FromUtf16(embedded_null, 3) == std::string("A\0B", 3),
         "explicit length preserves embedded NUL code units");

  const wchar_t invalid_surrogate[] = {static_cast<wchar_t>(0xD800)};
  Expect(Utf8FromUtf16(invalid_surrogate, 1).empty(),
         "invalid UTF-16 surrogate is rejected");
  Expect(Utf8FromUtf16(valid, static_cast<size_t>(INT_MAX) + 1).empty(),
         "length outside the Win32 API range is rejected before reading input");
  Expect(Utf8FromUtf16(nullptr, 1).empty(), "null input is rejected");
}

void TestHGlobalCopyBoundary() {
  const uint8_t payload[] = {0x41, 0x00, 0x42, 0x00};
  HGLOBAL global = MakeGlobalBlock(payload, sizeof(payload));
  Expect(global != nullptr, "test HGLOBAL allocation succeeds");
  if (global != nullptr) {
    std::vector<uint8_t> copied;
    const bool copied_ok = lddc::windows::CopyHGlobalBytes(global, &copied);
    const SIZE_T actual_size = ::GlobalSize(global);
    Expect(copied_ok, "bounded HGLOBAL data is copied");
    Expect(copied.size() == actual_size, "copy stays within GlobalSize");
    Expect(copied.size() >= sizeof(payload) &&
               std::equal(std::begin(payload), std::end(payload), copied.begin()),
           "copied HGLOBAL bytes match the source prefix");
    Expect(!lddc::windows::CopyHGlobalBytes(global, nullptr),
           "null output is rejected");
    ::GlobalFree(global);
  }

  std::vector<uint8_t> untouched = {0x7F};
  Expect(!lddc::windows::CopyHGlobalBytes(nullptr, &untouched),
         "null HGLOBAL is rejected");

  const size_t max_size = 1024 * 1024;
  HGLOBAL at_limit = ::GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, max_size);
  Expect(at_limit != nullptr, "maximum-size test HGLOBAL allocation succeeds");
  if (at_limit != nullptr) {
    std::vector<uint8_t> copied;
    Expect(lddc::windows::CopyHGlobalBytes(at_limit, &copied),
           "HGLOBAL at the production size limit is accepted");
    Expect(copied.size() == max_size,
           "accepted HGLOBAL retains the bounded payload length");
    ::GlobalFree(at_limit);
  }

  const size_t oversized_size = 1024 * 1024 + 1;
  HGLOBAL oversized = ::GlobalAlloc(GMEM_MOVEABLE, oversized_size);
  Expect(oversized != nullptr, "oversized test HGLOBAL allocation succeeds");
  if (oversized != nullptr) {
    std::vector<uint8_t> copied;
    Expect(!lddc::windows::CopyHGlobalBytes(oversized, &copied),
           "HGLOBAL over the production size limit is rejected");
    ::GlobalFree(oversized);
  }
}

void TestUnicodeHGlobalPayloadParsing() {
  const wchar_t valid[] = {L'A', static_cast<wchar_t>(0xD83D),
                           static_cast<wchar_t>(0xDCA9), L'\0'};
  std::vector<uint8_t> bytes(sizeof(valid));
  std::memcpy(bytes.data(), valid, sizeof(valid));
  Expect(lddc::windows::DecodeUnicodeTextBytes(bytes) ==
             std::string("A\xF0\x9F\x92\xA9"),
         "bounded Unicode HGLOBAL payload decodes valid UTF-16");

  Expect(lddc::windows::DecodeUnicodeTextBytes({0x41}).empty(),
         "odd byte count is rejected");
  Expect(lddc::windows::DecodeUnicodeTextBytes({0x41, 0x00}).empty(),
         "missing terminator is rejected within the payload boundary");
  Expect(lddc::windows::DecodeUnicodeTextBytes({}).empty(),
         "empty Unicode payload is rejected");

  const wchar_t invalid[] = {static_cast<wchar_t>(0xD800), L'\0'};
  std::vector<uint8_t> invalid_bytes(sizeof(invalid));
  std::memcpy(invalid_bytes.data(), invalid, sizeof(invalid));
  Expect(lddc::windows::DecodeUnicodeTextBytes(invalid_bytes).empty(),
         "invalid surrogate in HGLOBAL payload is rejected");
}

}  // namespace

int main() {
  TestExplicitUtf16Lengths();
  TestHGlobalCopyBoundary();
  TestUnicodeHGlobalPayloadParsing();
  if (failures != 0) {
    std::cerr << failures << " native boundary assertion(s) failed\n";
    return 1;
  }
  std::cout << "All Windows native boundary tests passed\n";
  return 0;
}
