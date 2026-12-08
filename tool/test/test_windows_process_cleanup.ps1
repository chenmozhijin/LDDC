$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "windows_process_tree.ps1")

$shellPath = (Get-Process -Id $PID).Path
if (-not (Test-Path -LiteralPath $shellPath -PathType Leaf)) {
  throw "无法定位当前 PowerShell 可执行文件"
}

function Convert-ToEncodedCommand {
  param([Parameter(Mandatory = $true)][string]$Command)
  return [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($Command))
}

$ownership = New-RunnerProcessOwnership
$childProcess = $null
try {
  $grandchildCommand = Convert-ToEncodedCommand -Command "Start-Sleep -Seconds 30"
  $childCommand = Convert-ToEncodedCommand -Command @"
Start-Process -FilePath '$shellPath' -WindowStyle Hidden -ArgumentList @('-NoProfile', '-EncodedCommand', '$grandchildCommand') | Out-Null
Start-Sleep -Seconds 30
"@
  $childProcess = Start-Process `
    -FilePath $shellPath `
    -WindowStyle Hidden `
    -ArgumentList @("-NoProfile", "-EncodedCommand", $childCommand) `
    -PassThru

  Register-RunnerProcessRoots `
    -Ownership $ownership `
    -ProcessIds @($childProcess.Id) | Out-Null

  $deadline = [DateTimeOffset]::UtcNow.AddSeconds(10)
  $ownedChildren = @()
  do {
    Register-RunnerOwnedProcesses `
      -Ownership $ownership `
      -Snapshot (Get-NativeProcessSnapshot)
    $ownedChildren = @(Get-RemainingRunnerProcesses -Ownership $ownership)
    # 等孙进程已经被追踪，避免只测到直接子进程就开始清理。
    if ($ownedChildren.Count -ge 2) {
      break
    }
    Start-Sleep -Milliseconds 100
  } while ([DateTimeOffset]::UtcNow -lt $deadline)

  if ($ownedChildren.Count -lt 2) {
    throw "进程树追踪应发现子进程和孙进程，实际发现 $($ownedChildren.Count) 个后代"
  }

  $remaining = @(Stop-RemainingRunnerProcesses -Ownership $ownership)
  if ($remaining.Count -gt 0) {
    throw "受控清理后仍有 $($remaining.Count) 个 runner 子进程"
  }

  Write-Output "Windows owned-process cleanup passed"
} finally {
  if ($null -ne $childProcess) {
    $childProcess.Refresh()
    if (-not $childProcess.HasExited) {
      $childProcess.Kill()
      $childProcess.WaitForExit()
    }
    $childProcess.Dispose()
  }
  $remaining = @(Stop-RemainingRunnerProcesses -Ownership $ownership)
  if ($remaining.Count -gt 0) {
    throw "清理测试结束后仍有 $($remaining.Count) 个受控子进程"
  }
}
