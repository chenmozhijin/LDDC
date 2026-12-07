#ifndef RUNNER_UTILS_H_
#define RUNNER_UTILS_H_

#include <string>
#include <vector>

// Creates a console for the process, and redirects stdout and stderr to
// it for both the runner and the Flutter library.
void CreateAndAttachConsole();

// Attaches to the parent console, and redirects stdout and stderr to it for
// both the runner and the Flutter library. Returns true on success.
bool AttachToParentConsole();

// Takes a null-terminated wchar_t* encoded in UTF-16 and returns a std::string
// encoded in UTF-8. Returns an empty std::string on failure.
std::string Utf8FromUtf16(const wchar_t* utf16_string);
// 外部载荷必须传显式 UTF-16 单元数，转换器不会越过该边界查找终止符。
std::string Utf8FromUtf16(const wchar_t* utf16_string, size_t length);

// Gets the command line arguments passed in as a std::vector<std::string>,
// encoded in UTF-8. Returns an empty std::vector<std::string> on failure.
std::vector<std::string> GetCommandLineArguments();

// Returns the absolute directory containing the current executable.
// Returns an empty string if the path cannot be resolved.
std::wstring GetExecutableDirectory();

#endif  // RUNNER_UTILS_H_
