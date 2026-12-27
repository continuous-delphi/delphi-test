# TestHelpers.ps1
# Shared setup for delphi-test Pester tests.
#
# Dot-source this file inside each Describe-level BeforeAll:
#   BeforeAll {
#     . "$PSScriptRoot/TestHelpers.ps1"
#   }
#
# Provides:
#   Get-ScriptUnderTestPath  - absolute path to delphi-test.ps1
#   Get-FixturePath          - absolute path to a file in fixtures/, asserting
#                              that it exists (a fixture that silently went
#                              missing otherwise reads as an empty input)
#   Initialize-TestWorkDir   - fresh temp directory with $HOME redirected away
#                              from the real user config
#   Invoke-ToolProcess       - runs a .ps1 as a child process and returns
#                              [pscustomobject]@{ ExitCode; StdOut; StdErr }
#                              Optional -Shell parameter selects the host
#                              executable (default: 'pwsh').

function Get-ScriptUnderTestPath {
  $path = Join-Path $PSScriptRoot '..\..\source\delphi-test.ps1'
  return [System.IO.Path]::GetFullPath($path)
}

function Get-FixturePath {
  param([Parameter(Mandatory=$true)][string]$Name)

  $path = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot "fixtures/$Name"))
  if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
    throw "Test fixture not found: $path"
  }
  return $path
}

function Initialize-TestWorkDir {
  <#
  .SYNOPSIS
    Creates an isolated temp directory and points DELPHI_TEST_HOME_OVERRIDE at it.

  .DESCRIPTION
    The config hierarchy reads $HOME/delphi-test.json. Without the override a
    developer's own config silently becomes part of every test's input, so the
    suite passes or fails differently on their machine than in CI.
  #>
  $dir = Join-Path ([System.IO.Path]::GetTempPath()) "delphi-test-$([guid]::NewGuid().ToString('N'))"
  New-Item -Path $dir -ItemType Directory -Force | Out-Null
  $fakeHome = Join-Path $dir 'fakehome'
  New-Item -Path $fakeHome -ItemType Directory -Force | Out-Null
  $env:DELPHI_TEST_HOME_OVERRIDE = $fakeHome
  return $dir
}

function Write-StubTestExecutable {
  <#
  .SYNOPSIS
    Creates a stand-in for a DUnitX test executable and returns its path.

  .DESCRIPTION
    The -Execute path cannot be covered by a real DUnitX build (the suite runs
    without a Delphi toolchain, on Linux in CI), but it is where the behaviour
    that matters most lives: deleting stale results, distrusting the exit code,
    and closing stdin. A stub script is enough to exercise all three.

    -ResultsSource/-ResultsTarget make the stub copy a prepared results file
    into place; omitting them makes it write nothing, which is the shape of an
    executable that rejected its command line.

    -ReadStdin makes the stub block on a read, standing in for the
    "press <Enter> to quit" prompt a DUnitX project built without the CI define
    emits under -exit:Pause. With stdin closed the read returns at once; without
    it the stub hangs until the timeout.
  #>
  param(
    [Parameter(Mandatory=$true)][string]$Path,
    [Parameter()][string]$ResultsSource = '',
    [Parameter()][string]$ResultsTarget = '',
    [Parameter()][int]$ExitCode = 0,
    [Parameter()][switch]$ReadStdin
  )

  $copies = -not [string]::IsNullOrEmpty($ResultsSource) -and -not [string]::IsNullOrEmpty($ResultsTarget)

  if ($IsWindows -or $null -eq $IsWindows) {
    $full  = "$Path.cmd"
    $lines = @('@echo off')
    if ($ReadStdin) { $lines += 'set /p DUMMY=Done.. press ^<Enter^> key to quit.' }
    if ($copies)    { $lines += "copy /y `"$ResultsSource`" `"$ResultsTarget`" >nul" }
    $lines += "exit /b $ExitCode"
    [System.IO.File]::WriteAllText($full, ($lines -join "`r`n") + "`r`n")
  }
  else {
    $full  = "$Path.sh"
    $lines = @('#!/bin/sh')
    if ($ReadStdin) { $lines += 'read DUMMY' }
    if ($copies)    { $lines += "cp `"$ResultsSource`" `"$ResultsTarget`"" }
    $lines += "exit $ExitCode"
    [System.IO.File]::WriteAllText($full, ($lines -join "`n") + "`n")
    & chmod +x $full
  }
  return $full
}

function Invoke-ToolProcess {
  param(
    [Parameter(Mandatory=$true)][string]$ScriptPath,
    [Parameter()][string[]]$Arguments = @(),
    [Parameter()][string]$Shell = 'pwsh',
    [Parameter()][string]$ExecutionPolicy = ''
  )

  $shellArgs = @('-NoProfile', '-NonInteractive')
  if ($ExecutionPolicy) { $shellArgs += @('-ExecutionPolicy', $ExecutionPolicy) }
  $shellArgs += @('-File', $ScriptPath)

  $psi = [System.Diagnostics.ProcessStartInfo]::new()
  $psi.FileName = $Shell
  foreach ($a in $shellArgs + $Arguments) {
    [void]$psi.ArgumentList.Add($a)
  }
  $psi.RedirectStandardOutput = $true
  $psi.RedirectStandardError  = $true
  $psi.UseShellExecute        = $false

  $p = [System.Diagnostics.Process]::new()
  $p.StartInfo = $psi
  [void]$p.Start()

  $stdoutTask = $p.StandardOutput.ReadToEndAsync()
  $stderrTask = $p.StandardError.ReadToEndAsync()
  $p.WaitForExit()
  $stdout = $stdoutTask.GetAwaiter().GetResult()
  $stderr = $stderrTask.GetAwaiter().GetResult()

  [pscustomobject]@{
    ExitCode = $p.ExitCode
    StdOut   = @($stdout -split '\r?\n' | Where-Object { $_ -ne '' })
    StdErr   = @($stderr -split '\r?\n' | Where-Object { $_ -ne '' })
  }
}
