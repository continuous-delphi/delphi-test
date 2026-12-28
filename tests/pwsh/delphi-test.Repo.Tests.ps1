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

    Context 'the pre-commit hook' {

        BeforeAll {
            $script:HookPath = Join-Path $script:RepoRoot 'tools/hooks/pre-commit'
            $script:Hook = if (Test-Path -LiteralPath $script:HookPath) {
                [System.IO.File]::ReadAllText($script:HookPath)
            } else { '' }
        }

        It 'does not let a later command mask a failed version bump' {
            # A shell script exits with the status of its LAST command. The hook
            # ends with `git add`, so without an explicit failure exit the pwsh
            # block's `exit 1` was discarded and an unbumped commit landed with
            # "IncVer failed" printed above it. MEASURED in a scratch repo:
            # commit exit code 0, commit present, version untouched.
            if ([string]::IsNullOrEmpty($script:Hook)) { Set-ItResult -Skipped -Because 'no pre-commit hook in this checkout' }
            $script:Hook | Should -Match "'\s*\|\|\s*exit 1"
        }

        It 'stages the version file after the bump, not before' {
            if ([string]::IsNullOrEmpty($script:Hook)) { Set-ItResult -Skipped -Because 'no pre-commit hook in this checkout' }
            $addIndex  = $script:Hook.IndexOf('git add')
            $exitIndex = $script:Hook.IndexOf("' || exit 1")
            $exitIndex | Should -BeGreaterThan 0
            $addIndex  | Should -BeGreaterThan $exitIndex -Because 'a failed bump must abort before anything is staged'
        }
    }

    Context 'the workflows' {

        BeforeAll {
            $script:CiYml      = [System.IO.File]::ReadAllText((Join-Path $script:RepoRoot '.github/workflows/ci.yml'))
            $script:ReleaseYml = [System.IO.File]::ReadAllText((Join-Path $script:RepoRoot '.github/workflows/release.yml'))
        }

        It 'keeps CI and release in separate concurrency groups' {
            # Both used to resolve to `tests-refs/heads/main` on the default
            # branch with cancel-in-progress on each, so tagging cancelled the
            # in-flight CI run -- including the Windows 5.1 smoke step, the only
            # 5.1 check there is and one the release job does not run.
            $ciGroup      = ([regex]::Match($script:CiYml,      '(?m)^concurrency:\s*\r?\n\s*group:\s*(.+?)\s*$')).Groups[1].Value
            $releaseGroup = ([regex]::Match($script:ReleaseYml, '(?m)^concurrency:\s*\r?\n\s*group:\s*(.+?)\s*$')).Groups[1].Value
            $ciGroup      | Should -Not -BeNullOrEmpty
            $releaseGroup | Should -Not -BeNullOrEmpty
            $releaseGroup | Should -Not -Be $ciGroup

            # Not just textually different -- they must not COLLIDE once the
            # expressions are evaluated on the default branch.
            $resolve = {
                param($g)
                $g -replace '\$\{\{\s*github\.event\.pull_request\.number\s*\|\|\s*github\.ref\s*\}\}', 'refs/heads/main' `
                   -replace '\$\{\{\s*github\.event\.repository\.default_branch\s*\}\}', 'main' `
                   -replace '\$\{\{\s*github\.ref\s*\}\}', 'refs/tags/v0.0.0'
            }
            (& $resolve $releaseGroup) | Should -Not -Be (& $resolve $ciGroup)
        }

        It 'does not cancel a release in progress' {
            # A cancelled release leaves a tag with no artifacts.
            $script:ReleaseYml | Should -Match '(?m)^\s*cancel-in-progress:\s*false\s*$'
        }

        It 'ends the 5.1 gate with an explicit exit' {
            # The gate asserts that fixtures exit 4, 5 and 6, so $LASTEXITCODE is
            # left non-zero and the Actions pwsh shell appends `exit
            # $LASTEXITCODE`. Without this the step fails with every fixture
            # reporting [ok] and no error text.
            $step = $script:CiYml.Substring($script:CiYml.IndexOf('Smoke-test under Windows PowerShell 5.1'))
            $step | Should -Match '(?m)^\s+exit 0\s*$'
        }
    }

    Context 'the documentation tracks the code' {

        # The README and docs/ have gone stale three times: a parameter table
        # missing -IncludeTimes, a field table missing fixtureKey, and a
        # "two formats" sentence above a three-row table. Each was found by
        # reading rather than by anything failing, so these compare the prose
        # against the code.

        BeforeAll {
            $script:Readme = [System.IO.File]::ReadAllText((Join-Path $script:RepoRoot 'README.md'))
            $script:ConfigDoc = [System.IO.File]::ReadAllText((Join-Path $script:RepoRoot 'docs/configuration.md'))
            $script:JsonDoc   = [System.IO.File]::ReadAllText((Join-Path $script:RepoRoot 'docs/json-output.md'))
        }

        It 'documents every parameter in the README table' {
            $common = @(
                'Verbose','Debug','ErrorAction','WarningAction','InformationAction','ProgressAction',
                'ErrorVariable','WarningVariable','InformationVariable','OutVariable','OutBuffer','PipelineVariable'
            )
            $declared = @((Get-Command $script:ToolPath).Parameters.Keys | Where-Object { $_ -notin $common })
            $declared.Count | Should -BeGreaterThan 15 -Because 'an empty parameter list would make this vacuous'

            $missing = @($declared | Where-Object { $script:Readme -notmatch ('\|\s*`-' + $_ + '`') })
            $missing | Should -BeNullOrEmpty -Because "absent from the README parameter table: $($missing -join ', ')"
        }

        It 'documents every exit code the script defines' {
            $source = $script:Source
            $codes = @([regex]::Matches($source, '(?m)^\$Exit\w+\s*=\s*(\d+)') | ForEach-Object { $_.Groups[1].Value })
            $codes.Count | Should -BeGreaterThan 5 -Because 'the constants must have been found'

            $missing = @($codes | Where-Object { $script:Readme -notmatch ('(?m)^\|\s*' + $_ + '\s*\|') })
            $missing | Should -BeNullOrEmpty -Because "exit codes missing from the README table: $($missing -join ', ')"
        }

        It 'documents every key in the JSON result' {
            # Read a real document rather than scraping the source, so a key
            # added to the result literal cannot slip past.
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-ResultsFile', (Get-FixturePath 'with-failures.xml'), '-Json'
            )
            $result = $run.StdOut -join "`n" | ConvertFrom-Json
            $keys = @($result.PSObject.Properties.Name)
            $keys.Count | Should -BeGreaterThan 15

            $missing = @($keys | Where-Object { $script:JsonDoc -notmatch ('\|\s*`' + $_ + '`') })
            $missing | Should -BeNullOrEmpty -Because "absent from the json-output field table: $($missing -join ', ')"

            # And the per-failure entry, which is where fixtureKey was missed.
            $failureKeys = @($result.failures[0].PSObject.Properties.Name)
            $undocumented = @($failureKeys | Where-Object { $script:JsonDoc -notmatch ('`' + $_ + '`') })
            $undocumented | Should -BeNullOrEmpty -Because "absent from the failures[] description: $($undocumented -join ', ')"
        }

        It 'documents every config key the tool recognises' {
            # The recognised set drives the unknown-key warning, so a key the
            # tool accepts but the docs omit is undiscoverable.
            $known = @([regex]::Match($script:Source, "(?s)\`$knownConfigKeys = @\((.*?)\)").Groups[1].Value |
                        ForEach-Object { [regex]::Matches($_, "'([^']+)'") } |
                        ForEach-Object { $_.Groups[1].Value })
            $known.Count | Should -BeGreaterThan 10 -Because 'the key list must have been found'

            $missing = @($known | Where-Object { $script:ConfigDoc -notmatch ('\|\s*`' + $_ + '`') })
            $missing | Should -BeNullOrEmpty -Because "absent from the configuration key table: $($missing -join ', ')"
        }

        It 'names every result format in the README' {
            foreach ($format in 'test-results', 'test-run', 'testsuites') {
                $script:Readme | Should -BeLike "*$format*" -Because 'each supported root element should be findable in the README'
            }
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
