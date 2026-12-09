param(
  [int]$Cycles = 100,
  [int]$SettleSeconds = 10,
  [string]$ReportPath = "build/windows_multi_window_smoke/report.json",
  [ValidateRange(30, 1800)]
  [int]$ProcessTimeoutSeconds = 900,
  [ValidateSet("both", "floating", "selector")]
  [string]$WindowMode = "both",
  [ValidateSet("resident", "rebuild")]
  [string]$Scenario = "resident",
  [ValidateSet("Debug", "Release")]
  [string]$Configuration = "Release",
  [switch]$ObserveIdleRecovery,
  [switch]$SkipBuild
)

$ErrorActionPreference = "Stop"
$reportFullPath = [System.IO.Path]::GetFullPath(
  (Join-Path (Get-Location) $ReportPath)
)
$reportDirectory = Split-Path -Parent $reportFullPath
$traceFullPath = Join-Path $reportDirectory "trace.log"
$crashTraceFullPath = Join-Path $reportDirectory "native-crash.log"
$runnerDiagnosticPath = Join-Path $reportDirectory "runner-diagnostic.json"
New-Item -ItemType Directory -Force $reportDirectory | Out-Null
Remove-Item -LiteralPath $reportFullPath -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $traceFullPath -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $crashTraceFullPath -Force -ErrorAction SilentlyContinue

if (-not $SkipBuild) {
  # Flutter 3.50.2 多窗口验证需使用 ANGLE 88080 补丁引擎。用带补丁的
  # Release 方式预构建本入口后传 -SkipBuild，避免 Flutter 覆盖补丁 DLL。
  $buildMode = "--$($Configuration.ToLowerInvariant())"
  flutter build windows $buildMode --no-pub `
    -t integration_test\standalone\windows_multi_window_smoke_main.dart
  if ($LASTEXITCODE -ne 0) {
    # PowerShell 不会默认把原生命令的非零退出码转换成异常。必须在解析旧 exe
    # 之前立即失败，否则编译错误后可能继续执行上一次构建并生成假绿报告。
    [ordered]@{
      schema = "lddc.windows_resource_runner"
      phase = "build"
      exitCode = $LASTEXITCODE
      reportExists = Test-Path -LiteralPath $reportFullPath
    } | ConvertTo-Json -Depth 4 | Set-Content `
      -LiteralPath $runnerDiagnosticPath -Encoding utf8
    throw "Windows multi-window smoke build failed with exit code $LASTEXITCODE. Diagnostic: $runnerDiagnosticPath"
  }
}

$exe = Resolve-Path "build\windows\x64\runner\$Configuration\lddc.exe"
$startInfo = [System.Diagnostics.ProcessStartInfo]::new()
$startInfo.FileName = $exe.Path
$startInfo.UseShellExecute = $false
$startInfo.CreateNoWindow = $true
# 每次 smoke 使用自己的配置与日志目录。子 engine 的初始化和预热结果不依赖用户配置，
# PowerShell 以及其他进程继续使用各自的环境变量。
$profileDirectory = Join-Path $reportDirectory ("profile-" + [Guid]::NewGuid().ToString("N"))
$startInfo.Environment["APPDATA"] = Join-Path $profileDirectory "Roaming"
$startInfo.Environment["LOCALAPPDATA"] = Join-Path $profileDirectory "Local"
$startInfo.Environment["LDDC_CRASH_TRACE"] = $crashTraceFullPath
[void]$startInfo.ArgumentList.Add("--cycles=$Cycles")
[void]$startInfo.ArgumentList.Add("--settle-seconds=$SettleSeconds")
[void]$startInfo.ArgumentList.Add("--report=$reportFullPath")
[void]$startInfo.ArgumentList.Add("--trace=$traceFullPath")
[void]$startInfo.ArgumentList.Add("--window-mode=$WindowMode")
[void]$startInfo.ArgumentList.Add("--scenario=$Scenario")
if ($ObserveIdleRecovery) {
  # 常驻场景在标准采样后继续观察到第 60 秒。
  [void]$startInfo.ArgumentList.Add('--observe-idle-recovery')
}
$startedAt = [DateTimeOffset]::UtcNow
$exitCode = $null
$launchError = $null
$processTimedOut = $false
try {
  # lddc.exe 使用 Windows GUI 子系统。PowerShell 的调用运算符不会等待这类
  # 进程，CI 会在报告落盘前进入 artifact 上传；直接使用 Process 并等待退出。
  $smokeProcess = [System.Diagnostics.Process]::Start($startInfo)
  if ($smokeProcess.WaitForExit($ProcessTimeoutSeconds * 1000)) {
    $exitCode = $smokeProcess.ExitCode
  } else {
    $processTimedOut = $true
    # 该 Process 由本 runner 刚创建；只结束它拥有的 smoke 子进程树，
    # 避免启动卡住时无限等待，也不按名称触碰其他用户的应用进程。
    $smokeProcess.Kill($true)
    $smokeProcess.WaitForExit()
  }
} catch {
  $launchError = $_.Exception.ToString()
} finally {
  $diagnostic = [ordered]@{
    schema = "lddc.windows_resource_runner"
    startedAt = $startedAt.ToString("O")
    finishedAt = [DateTimeOffset]::UtcNow.ToString("O")
    exitCode = $exitCode
    processTimeoutSeconds = $ProcessTimeoutSeconds
    processTimedOut = $processTimedOut
    profileDirectory = $profileDirectory
    reportExists = Test-Path -LiteralPath $reportFullPath
    traceExists = Test-Path -LiteralPath $traceFullPath
    crashTraceExists = Test-Path -LiteralPath $crashTraceFullPath
    launchError = $launchError
  }
  $diagnostic | ConvertTo-Json -Depth 4 | Set-Content `
    -LiteralPath $runnerDiagnosticPath -Encoding utf8
}

if ($null -ne $launchError) {
  throw "Windows multi-window smoke failed to start or stop cleanly. Diagnostic: $runnerDiagnosticPath"
}
if ($processTimedOut) {
  throw "Windows multi-window smoke exceeded $ProcessTimeoutSeconds seconds. Diagnostic: $runnerDiagnosticPath"
}
if ($exitCode -ne 0) {
  throw "Windows multi-window smoke failed with exit code $exitCode. Report: $reportFullPath"
}

if (-not (Test-Path -LiteralPath $reportFullPath)) {
  throw "Windows multi-window smoke did not write a report: $reportFullPath"
}
$report = Get-Content -LiteralPath $reportFullPath -Raw | ConvertFrom-Json
if ($report.success -ne $true) {
  if ($Scenario -eq "resident") {
    throw "Windows resident multi-window smoke assertions failed. Report: $reportFullPath"
  }
  # 完整重建用于追踪 Flutter engine 上游残余；崩溃仍由进程退出码阻断，
  # 但资源阈值单独失败只记录报告，不替代长驻显隐场景的发布判定。
  Write-Warning "Windows rebuild stress metrics exceeded thresholds. Report: $reportFullPath"
}
$report | ConvertTo-Json -Depth 8
