param([Parameter(Mandatory)] [string]$WorkDirectory)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$engineRevision = '243fd893673d44defeb76ee3f6d310a5f386b419'
$angleRevision = '41c0f6c453cc35c6750c3ef7137f1ef395cc2bc8'
$checkout = Join-Path $WorkDirectory 'flutter'
$depotTools = Join-Path $WorkDirectory 'depot_tools'
$source = Join-Path $checkout 'engine/src'

# VS 2022 是 windows-2022 runner 自带的工具链。gclient 按该提交的 DEPS 安装 Clang、GN 和 Ninja。
$env:DEPOT_TOOLS_UPDATE = '0'
$env:DEPOT_TOOLS_WIN_TOOLCHAIN = '0'
$env:GYP_MSVS_VERSION = '2022'
$env:GYP_MSVS_OVERRIDE_PATH = & "${env:ProgramFiles(x86)}/Microsoft Visual Studio/Installer/vswhere.exe" `
  -version '[17.0,18.0)' -latest -products '*' -property installationPath
$env:Path = "$depotTools;$checkout/third_party/ninja;$env:Path"

New-Item -ItemType Directory -Path $WorkDirectory -Force | Out-Null
git clone --depth 1 https://chromium.googlesource.com/chromium/tools/depot_tools.git $depotTools
& (Join-Path $depotTools 'bootstrap/win_tools.bat')
git init $checkout
git -C $checkout remote add origin https://github.com/flutter/flutter.git
git -C $checkout fetch --depth 1 origin $engineRevision
git -C $checkout checkout --detach FETCH_HEAD

# 这里只编译 Windows x64 DLL，关闭 Android 和 Web 工具下载。
@'
solutions = [{
    "name": ".",
    "url": "https://github.com/flutter/flutter.git",
    "deps_file": "DEPS",
    "managed": False,
    "custom_vars": {"download_android_deps": False, "download_esbuild": False},
}]
'@ | Set-Content -LiteralPath (Join-Path $checkout '.gclient') -Encoding ascii

Push-Location -LiteralPath $checkout
try {
  & (Join-Path $depotTools 'gclient.bat') sync --no-history --nohooks
  # 取 Flutter 维护者的 ANGLE 88080 补丁，让 EGL 和 GL 共用同一把锁。
  $angle = Join-Path $source 'flutter/third_party/angle'
  git -C $angle fetch --depth 1 https://flutter.googlesource.com/third_party/angle refs/changes/80/88080/1
  git -C $angle checkout --detach $angleRevision

  Set-Location -LiteralPath $source
  python flutter/third_party/dart/tools/generate_package_config.py
  python flutter/third_party/dart/tools/generate_sdk_version_file.py
  python flutter/tools/gn --runtime-mode=release --no-rbe --no-goma --no-lto --no-stripped --no-enable-unittests
  & (Join-Path $checkout 'third_party/ninja/ninja.exe') -C out/host_release `
    flutter/shell/platform/windows:flutter_windows
  Copy-Item -LiteralPath 'out/host_release/flutter_windows.dll' -Destination $WorkDirectory -Force
} finally {
  Pop-Location
}
