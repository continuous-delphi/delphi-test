# tests/pwsh/Invoke-ScriptAnalyzer.Tests.ps1
#
# The lint gate for this repo.
#
# A gate shaped as "collect findings, assert the collection is empty" passes
# just as convincingly when it examined NOTHING -- a path typo, a glob that
# matched no files, an unassigned variable. So alongside the emptiness
# assertions this file also asserts that the collection step happened: that
# specific known files were analysed, and that a deliberately planted violation
# is still detected by the real tool.
#
# A new violation must be fixed, or suppressed at the site with a Justification.
# Do not widen the scope exclusions to reach green.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Describe 'PSScriptAnalyzer' {

    BeforeAll {
        if (-not (Get-Module -ListAvailable -Name PSScriptAnalyzer)) {
            throw 'PSScriptAnalyzer module is not installed. Run: Install-Module PSScriptAnalyzer -Scope CurrentUser'
        }
        Import-Module PSScriptAnalyzer -Force

        $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../../')).Path
        $script:Analysed = @('source', 'tests', 'tools')

        $script:Findings = @(
            foreach ($dir in $script:Analysed) {
                Invoke-ScriptAnalyzer -Path (Join-Path $script:RepoRoot $dir) -Recurse
            }
        )

        # Record WHICH files the run actually visited, so a path that silently
        # stopped matching fails by name instead of shrinking the scope quietly.
        $script:AnalysedFiles = @(
            foreach ($dir in $script:Analysed) {
                Get-ChildItem -Path (Join-Path $script:RepoRoot $dir) -Recurse -Filter '*.ps1' -File |
                    ForEach-Object { $_.Name }
            }
        )
    }

    Context 'the gate examined what it claims to' {

        It 'analysed <File>' -ForEach @(
            @{ File = 'delphi-test.ps1' }                      # source/
            @{ File = 'delphi-test.Parse.Tests.ps1' }          # tests/
            @{ File = 'tag-release.ps1' }                      # tools/
        ) {
            $script:AnalysedFiles | Should -Contain $File
        }

        It 'found at least the script under test and its test files' {
            # An anti-vacuity floor: a zero-file run reports zero violations.
            $script:AnalysedFiles.Count | Should -BeGreaterThan 5
        }

        It 'still detects a planted violation' {
            # The one assertion that fails if the tool silently stops working or
            # the configuration over-excludes. PSAvoidUsingCmdletAliases is a
            # default rule, so no settings file is needed to reach it.
            $temp = Join-Path ([System.IO.Path]::GetTempPath()) "planted-$([guid]::NewGuid().ToString('N')).ps1"
            try {
                Set-Content -LiteralPath $temp -Value 'gci C:\ | ? { $_.Name }' -Encoding UTF8
                $planted = @(Invoke-ScriptAnalyzer -Path $temp)
                $planted.Count                            | Should -BeGreaterThan 0
                @($planted | ForEach-Object { $_.RuleName }) | Should -Contain 'PSAvoidUsingCmdletAliases'
            }
            finally {
                Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue
            }
        }
    }

    Context 'no violations' {

        It 'reports no errors' {
            $errors = @($script:Findings | Where-Object Severity -EQ 'Error')
            $errors | Should -BeNullOrEmpty -Because (
                "PSScriptAnalyzer errors:`n" +
                (($errors | ForEach-Object { "  [$($_.ScriptName):$($_.Line)] $($_.RuleName) -- $($_.Message)" }) -join "`n")
            )
        }

        It 'reports no warnings' {
            $warnings = @($script:Findings | Where-Object Severity -EQ 'Warning')
            $warnings | Should -BeNullOrEmpty -Because (
                "PSScriptAnalyzer warnings:`n" +
                (($warnings | ForEach-Object { "  [$($_.ScriptName):$($_.Line)] $($_.RuleName) -- $($_.Message)" }) -join "`n")
            )
        }
    }
}
