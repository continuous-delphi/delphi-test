# tests/pwsh/delphi-test.Repo.Tests.ps1
#
# Guards on the repository itself rather than on behaviour: the version
# declaration, the help text, and whether the files the suite depends on are
# actually committed. Each of these has broken once.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Describe 'Repository hygiene' {

    BeforeAll {
        . "$PSScriptRoot/TestHelpers.ps1"
        $script:ToolPath = Get-ScriptUnderTestPath
        $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../../')).Path
        $script:Source   = [System.IO.File]::ReadAllText($script:ToolPath)
    }

    Context 'the version declaration' {

        It 'is not named after a parameter' {
            # `$script:Version = '0.1.1'` assigned a string to the [switch]
            # $Version PARAMETER, which throws "Cannot convert value
            # System.String to type SwitchParameter" before the body runs. Every
            # invocation failed and 105 of 218 tests went red. The incver hook's
            # pattern has to target a name that is not also a parameter.
            $script:Source | Should -Not -Match '(?m)^\$script:Version\s*='
            $script:Source | Should -Match '(?m)^\$script:ToolVersion\s*='
        }

        It 'matches what -Version reports' {
            # The declaration and the reported version are rewritten by
            # different things -- the hook edits the declaration, the help and
            # the JSON read it -- so they can drift apart.
            $declared = ([regex]::Match($script:Source, "(?m)^\`$script:ToolVersion\s*=\s*'([^']+)'")).Groups[1].Value
            $declared | Should -Match '^\d+\.\d+\.\d+$'

            $reported = (Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @('-Version')).StdOut[0]
            $reported | Should -Be "delphi-test $declared"

            $json = (Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @('-Version', '-Format', 'json')).StdOut | ConvertFrom-Json
            $json.tool.version | Should -Be $declared
        }

        It 'is the name the pre-commit hook rewrites' {
            # The hook bumps the patch number by regex. If the two names part
            # company the hook silently stops bumping, or worse starts matching
            # something else.
            $hook = Join-Path $script:RepoRoot 'tools/hooks/pre-commit'
            if (-not (Test-Path -LiteralPath $hook)) { Set-ItResult -Skipped -Because 'no pre-commit hook in this checkout' }
            [System.IO.File]::ReadAllText($hook) | Should -BeLike '*script:ToolVersion*'
        }
    }

    Context 'the files the suite depends on' {

        BeforeAll {
            $script:GitAvailable = $null -ne (Get-Command git -ErrorAction SilentlyContinue)
            $script:Tracked = if ($script:GitAvailable) {
                @(& git -C $script:RepoRoot ls-files 'tests/pwsh/fixtures') 2>$null
            } else { @() }
        }

        It 'has every fixture on disk tracked by git' {
            # nunit3-with-failures.xml was referenced by the suite AND by the
            # Windows 5.1 CI step while untracked, so a clean clone reported
            # 207 passed / 10 failed / 1 skipped with every failure being
            # "Test fixture not found". The working tree passed, which is
            # exactly why nobody noticed.
            if (-not $script:GitAvailable) { Set-ItResult -Skipped -Because 'git is not on PATH' }

            $onDisk = @(Get-ChildItem -Path (Join-Path $script:RepoRoot 'tests/pwsh/fixtures') -Filter '*.xml' -File |
                            ForEach-Object { "tests/pwsh/fixtures/$($_.Name)" })
            $onDisk.Count | Should -BeGreaterThan 5 -Because 'an empty glob would make this assertion vacuous'

            $untracked = @($onDisk | Where-Object { $_ -notin $script:Tracked })
            $untracked | Should -BeNullOrEmpty -Because (
                "these fixtures exist on disk but are not committed, so a clean clone cannot run the suite:`n  " +
                ($untracked -join "`n  "))
        }

        It 'references no fixture that is missing from disk' {
            # The mirror image: a renamed fixture leaves a dangling reference
            # that only shows up as a runtime failure deep in a Describe.
            $referenced = [System.Collections.Generic.HashSet[string]]::new()
            foreach ($file in Get-ChildItem -Path $PSScriptRoot -Filter '*.Tests.ps1' -File) {
                foreach ($match in [regex]::Matches([System.IO.File]::ReadAllText($file.FullName), "Get-FixturePath\s+'([^']+)'")) {
                    [void]$referenced.Add($match.Groups[1].Value)
                }
            }
            $referenced.Count | Should -BeGreaterThan 3 -Because 'a regex that matched nothing would make this vacuous'

            $missing = @($referenced | Where-Object { -not (Test-Path -LiteralPath (Join-Path $script:RepoRoot "tests/pwsh/fixtures/$_")) })
            $missing | Should -BeNullOrEmpty -Because "referenced but absent: $($missing -join ', ')"
        }
    }

    Context 'the comment-based help' {

        It 'names every result format the parser accepts' {
            # The help said "the NUnit 2 or JUnit logger" for a while after
            # NUnit 3 was added, so Get-Help understated what the tool reads.
            $help = $script:Source.Substring(0, $script:Source.IndexOf('[CmdletBinding('))
            foreach ($format in 'NUnit 2', 'NUnit 3', 'JUnit') {
                $help | Should -BeLike "*$format*"
            }
        }

        It 'documents every parameter it has' {
            # A parameter added without a line in the help is invisible to
            # anyone reading Get-Help rather than the source.
            $command = Get-Command $script:ToolPath
            $documented = (Get-Help $script:ToolPath -Full | Out-String)
            $common = @(
                'Verbose','Debug','ErrorAction','WarningAction','InformationAction','ProgressAction',
                'ErrorVariable','WarningVariable','InformationVariable','OutVariable','OutBuffer',
                'PipelineVariable','WhatIf','Confirm'
            )
            $declared = @($command.Parameters.Keys | Where-Object { $_ -notin $common })
            $declared.Count | Should -BeGreaterThan 10 -Because 'an empty parameter list would make this vacuous'

            $undocumented = @($declared | Where-Object { $documented -notmatch "-$_\b" })
            $undocumented | Should -BeNullOrEmpty -Because "not mentioned in the help: $($undocumented -join ', ')"
        }
    }
}
