function New-RunnerProcessOwnership {
  return [pscustomobject]@{
    Roots = @{}
    Owned = @{}
  }
}

function Get-NativeProcessSnapshot {
  $snapshot = @{}
  foreach ($process in Get-CimInstance Win32_Process) {
    $identity = "{0}:{1}" -f $process.ProcessId, $process.CreationDate.ToUniversalTime().Ticks
    $snapshot[[int]$process.ProcessId] = @{
      Id = [int]$process.ProcessId
      ParentId = [int]$process.ParentProcessId
      Name = [string]$process.Name
      Identity = $identity
      CreationDate = $process.CreationDate
    }
  }
  return $snapshot
}

function Register-RunnerProcessRoots {
  param(
    [Parameter(Mandatory = $true)]$Ownership,
    [Parameter(Mandatory = $true)][int[]]$ProcessIds
  )

  $snapshot = Get-NativeProcessSnapshot
  foreach ($processId in $ProcessIds) {
    if (-not $snapshot.ContainsKey($processId)) {
      throw "无法读取 runner 进程身份 PID=$processId"
    }
    $process = $snapshot[$processId]
    $Ownership.Roots[$process.Id] = $process.Identity
    $Ownership.Owned[$process.Identity] = $process
  }
  return $snapshot
}

function Register-RunnerOwnedProcesses {
  param(
    [Parameter(Mandatory = $true)]$Ownership,
    [Parameter(Mandatory = $true)][hashtable]$Snapshot
  )

  $changed = $true
  while ($changed) {
    $changed = $false
    foreach ($process in $Snapshot.Values) {
      if ($Ownership.Roots.ContainsKey($process.Id)) {
        if ($Ownership.Roots[$process.Id] -eq $process.Identity) {
          $Ownership.Owned[$process.Identity] = $process
        }
        continue
      }
      if (-not $Snapshot.ContainsKey($process.ParentId)) {
        continue
      }
      $parent = $Snapshot[$process.ParentId]
      if ($Ownership.Owned.ContainsKey($parent.Identity) -and
          -not $Ownership.Owned.ContainsKey($process.Identity)) {
        $Ownership.Owned[$process.Identity] = $process
        $changed = $true
      }
    }
  }
}

function Get-RemainingRunnerProcesses {
  param([Parameter(Mandatory = $true)]$Ownership)

  $snapshot = Get-NativeProcessSnapshot
  Register-RunnerOwnedProcesses -Ownership $Ownership -Snapshot $snapshot
  return @(
    foreach ($owned in $Ownership.Owned.Values) {
      if ($Ownership.Roots.ContainsKey($owned.Id) -and
          $Ownership.Roots[$owned.Id] -eq $owned.Identity) {
        continue
      }
      if ($snapshot.ContainsKey($owned.Id) -and
          $snapshot[$owned.Id].Identity -eq $owned.Identity) {
        $snapshot[$owned.Id]
      }
    }
  )
}

function Stop-RemainingRunnerProcesses {
  param([Parameter(Mandatory = $true)]$Ownership)

  $remaining = @(Get-RemainingRunnerProcesses -Ownership $Ownership)
  foreach ($process in $remaining) {
    $current = Get-CimInstance Win32_Process -Filter "ProcessId=$($process.Id)" -ErrorAction SilentlyContinue
    if ($null -eq $current) {
      continue
    }
    $identity = "{0}:{1}" -f $current.ProcessId, $current.CreationDate.ToUniversalTime().Ticks
    if ($identity -eq $process.Identity) {
      try {
        Stop-Process -Id $process.Id -Force -ErrorAction Stop
      } catch {
        # 进程可能已自行退出，最终结果仍由身份校验后的存活检查决定。
        Write-Warning "终止受控进程 PID=$($process.Id) 失败：$($_.Exception.Message)"
      }
    }
  }
  $deadline = [DateTimeOffset]::UtcNow.AddSeconds(5)
  do {
    $remaining = @(Get-RemainingRunnerProcesses -Ownership $Ownership)
    if ($remaining.Count -eq 0) {
      break
    }
    Start-Sleep -Milliseconds 100
  } while ([DateTimeOffset]::UtcNow -lt $deadline)
  return @(Get-RemainingRunnerProcesses -Ownership $Ownership)
}
