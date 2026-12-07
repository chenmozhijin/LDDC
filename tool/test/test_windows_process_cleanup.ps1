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
    if ($ownedChildren.Count -gt 0) {
      break
    }
    Start-Sleep -Milliseconds 100
  } while ([DateTimeOffset]::UtcNow -lt $deadline)

  if ($ownedChildren.Count -lt 1) {
    throw "进程树追踪未发现受控 runner 子进程"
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
