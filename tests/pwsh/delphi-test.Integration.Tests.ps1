# tests/pwsh/delphi-test.Integration.Tests.ps1
#
# End-to-end tests that run delphi-test.ps1 as a child process, the way a CI
# pipeline does. These cover the exit-code contract, the JSON result shape, the
# published artifacts, and the cases that must NOT be reported as a clean pass.
#
# Running the script in-process via `& $path` shares state, masks exit codes,
# and cannot observe a fatal error that terminates the host. It also cannot
# observe the `pwsh -File` parameter binding, which is where -Arguments has to
# work and where a binding failure exits 0.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Describe 'delphi-test.ps1 end to end' {

    BeforeAll {
        . "$PSScriptRoot/TestHelpers.ps1"
        $script:ToolPath = Get-ScriptUnderTestPath
        $script:WorkDir  = Initialize-TestWorkDir

        function Get-IgnoredOnlyResultXml {
            # A run whose ONLY blemish is one ignored test, so a failOnIgnored
            # gate is the difference between exit 0 and exit 5.
            return @'
<?xml version="1.0" encoding="UTF-8" standalone="yes" ?>
<test-results name="x" total="1" errors="0" failures="0" ignored="1" not-run="1" date="2026-12-28" time="10:00:00">
  <test-suite type="Assembly" name="x" time="10:00:00">
    <results>
      <test-suite type="Fixture" name="TGated" time="0.001"><results>
        <test-case name="Kept" result="Success" success="True" time="0.000" />
        <test-case name="Skipped" executed="False" result="Ignored" time="0.000">
          <reason><message><![CDATA[ deliberately skipped ]]></message></reason>
        </test-case>
      </results></test-suite>
    </results>
  </test-suite>
</test-results>
'@
        }

        function Get-AmbiguousFixtureXml {
            # Two fixtures with the SAME class name under different namespaces,
            # one of them failing.
            return @'
<?xml version="1.0" encoding="UTF-8" standalone="yes" ?>
<test-results name="x" total="2" errors="0" failures="1" ignored="0" not-run="0" date="2026-12-27" time="10:00:00">
  <test-suite type="Assembly" name="x" time="10:00:00">
    <results>
      <test-suite type="Namespace" name="UnitA" time="0.001"><results>
        <test-suite type="Fixture" name="TSharedTests" time="0.001"><results>
          <test-case name="One" result="Success" success="True" time="0.000" />
        </results></test-suite>
      </results></test-suite>
      <test-suite type="Namespace" name="UnitB" time="0.002"><results>
        <test-suite type="Fixture" name="TSharedTests" time="0.002"><results>
          <test-case name="Two" result="Failure" success="False" time="0.000">
            <failure>
              <message><![CDATA[ the second TSharedTests failed ]]></message>
              <stack-trace><![CDATA[ UnitB.pas:12 ]]></stack-trace>
            </failure>
          </test-case>
        </results></test-suite>
      </results></test-suite>
    </results>
  </test-suite>
</test-results>
'@
        }
    }

    AfterAll {
        if ($script:WorkDir) { Remove-Item -LiteralPath $script:WorkDir -Recurse -Force -ErrorAction SilentlyContinue }
        $env:DELPHI_TEST_HOME_OVERRIDE = $null
        $env:DELPHI_TEST_ARGS          = $null
    }

    Context 'reporting on a passing results file' {

        BeforeAll {
            $script:BadgePath   = Join-Path $script:WorkDir 'out/tests.svg'
            $script:SummaryPath = Join-Path $script:WorkDir 'out/test-summary.md'
            $script:OutputPath  = Join-Path $script:WorkDir 'out/result.json'
            $script:Run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-ResultsFile', (Get-FixturePath 'all-passing.xml')
                '-Badge',       $script:BadgePath
                '-Summary',     $script:SummaryPath
                '-OutputFile',  $script:OutputPath
                '-Json'
            )
            $script:Result = $script:Run.StdOut -join "`n" | ConvertFrom-Json
        }

        It 'exits 0' {
            $script:Run.ExitCode | Should -Be 0 -Because ($script:Run.StdErr -join "`n")
        }

        It 'reports ok and a passing status' {
            $script:Result.ok     | Should -BeTrue
            $script:Result.status | Should -Be 'passing'
        }

        It 'reports the counts and the format it read' {
            $script:Result.total    | Should -Be 4
            $script:Result.passed   | Should -Be 4
            $script:Result.failed   | Should -Be 0
            $script:Result.errors   | Should -Be 0
            $script:Result.ignored  | Should -Be 0
            $script:Result.executed | Should -Be 4
            $script:Result.passRate | Should -Be 100
            $script:Result.format   | Should -Be 'NUnit2'
        }

        It 'reports that nothing was executed' {
            $script:Result.mode | Should -Be 'Report (no run)'
        }

        It 'writes a badge carrying the parsed count' {
            Test-Path -LiteralPath $script:BadgePath -PathType Leaf | Should -BeTrue
            [System.IO.File]::ReadAllText($script:BadgePath) | Should -BeLike '*4 passed*'
        }

        It 'writes the Markdown summary' {
            [System.IO.File]::ReadAllText($script:SummaryPath) | Should -BeLike '*| 4 | 4 | 0 | 0 | 0 |*'
        }

        It 'writes the structured result file with the same numbers as stdout' {
            $fromFile = [System.IO.File]::ReadAllText($script:OutputPath) | ConvertFrom-Json
            $fromFile.total  | Should -Be $script:Result.total
            $fromFile.passed | Should -Be $script:Result.passed
            $fromFile.ok     | Should -Be $script:Result.ok
        }

        It 'emits nothing but JSON on stdout under -Json' {
            # The CI wrapper parses stdout; a stray status line makes it unparseable.
            { $script:Run.StdOut -join "`n" | ConvertFrom-Json } | Should -Not -Throw
        }

        It 'carries the full property set the CI wrapper dereferences' {
            # delphi-powershell-ci runs under Set-StrictMode -Version Latest, where
            # a missing property throws at the point it is read rather than where
            # it was forgotten. Every key the wrapper will touch is asserted here.
            foreach ($key in @('ok','tool','status','mode','format','execute','resultsFile','exitCode',
                               'total','passed','failed','errors','ignored','executed','passRate',
                               'durationSeconds','elapsedSeconds','fixtureCount','failures','badge',
                               'readme','summary','message','error')) {
                $script:Result.PSObject.Properties.Name | Should -Contain $key
            }
        }
    }

    Context 'reporting on a failing results file' {

        BeforeAll {
            $script:Run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-ResultsFile', (Get-FixturePath 'with-failures.xml'), '-Json'
            )
            $script:Result = $script:Run.StdOut -join "`n" | ConvertFrom-Json
        }

        It 'exits 5' {
            $script:Run.ExitCode | Should -Be 5
        }

        It 'reports not ok and a failing status' {
            $script:Result.ok     | Should -BeFalse
            $script:Result.status | Should -Be 'failing'
        }

        It 'lists every failure with its message' {
            @($script:Result.failures).Count | Should -Be 4
            @($script:Result.failures | ForEach-Object { $_.name }) | Should -Contain 'B_Fails'
            @($script:Result.failures | Where-Object { $_.name -eq 'B_Fails' })[0].message |
                Should -Be 'Expected <begin x end> but got <begin x>'
        }

        It 'does not count the ignored test as a failure' {
            @($script:Result.failures | ForEach-Object { $_.name }) | Should -Not -Contain 'F_Ignored'
            $script:Result.ignored | Should -Be 1
        }
    }

    Context 'the JUnit logger reaches the same verdict' {

        It 'reports identical counts and exit code to the NUnit run' {
            $junit = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-ResultsFile', (Get-FixturePath 'junit-with-failures.xml'), '-Json'
            )
            $junit.ExitCode | Should -Be 5
            $result = $junit.StdOut -join "`n" | ConvertFrom-Json
            $result.format | Should -Be 'JUnit'
            $result.total  | Should -Be 7
            $result.passed | Should -Be 2
            $result.failed | Should -Be 3
            $result.errors | Should -Be 1
            @($result.failures).Count | Should -Be 4
        }
    }

    Context '-Arguments under pwsh -File' {

        # The reason -Arguments is a single raw string and not an array. Under
        # -File, PowerShell reads an array element that starts with '-' as a
        # parameter name -- and a binding failure exits 0, so it looks like a
        # pass. The DUnitX options that matter all start with '-'.
        BeforeAll {
            $script:ArgProbe = Join-Path $script:WorkDir 'argprobe.xml'
            Copy-Item -LiteralPath (Get-FixturePath 'all-passing.xml') -Destination $script:ArgProbe
        }

        It 'accepts a colon-joined value whose content starts with a dash' {
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-ResultsFile', $script:ArgProbe, '-Arguments:--hidebanner --consolemode:Quiet', '-OutputLevel', 'quiet'
            )
            $run.ExitCode | Should -Be 0 -Because ($run.StdErr -join "`n")
            ($run.StdErr -join "`n") | Should -Not -BeLike '*ambiguous*'
            ($run.StdErr -join "`n") | Should -Not -BeLike '*Missing an argument*'
        }

        It 'lets DELPHI_TEST_ARGS outrank a config arguments, and the CLI outrank both' {
            # The environment variable is how a CI wrapper hands pipeline
            # arguments to the tool, so a delphi-test.json sitting in the repo
            # must not silently replace what the pipeline asked for.
            $dir = Join-Path $script:WorkDir 'argprec'
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
            $probe = Join-Path $dir 'results.xml'
            Copy-Item -LiteralPath (Get-FixturePath 'all-passing.xml') -Destination $probe -Force
            [System.IO.File]::WriteAllText((Join-Path $dir 'delphi-test.json'), (@{ arguments = '--from-config' } | ConvertTo-Json))
            $stub = Write-StubTestExecutable -Path (Join-Path $dir 'noop') -ResultsSource $probe -ResultsTarget $probe

            try {
                $env:DELPHI_TEST_ARGS = '--from-env'
                $fromEnv = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                    '-RootPath', $dir, '-Execute', $stub, '-ResultsFile', $probe, '-OutputLevel', 'detailed'
                )
                $fromCli = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                    '-RootPath', $dir, '-Execute', $stub, '-ResultsFile', $probe, '-OutputLevel', 'detailed', '-Arguments:--from-cli'
                )
            }
            finally { $env:DELPHI_TEST_ARGS = $null }

            ($fromEnv.StdOut -join "`n") | Should -BeLike '*--from-env*'
            ($fromEnv.StdOut -join "`n") | Should -Not -BeLike '*--from-config*'
            ($fromCli.StdOut -join "`n") | Should -BeLike '*--from-cli*'
            ($fromCli.StdOut -join "`n") | Should -Not -BeLike '*--from-env*'
        }

        It 'accepts the same value through DELPHI_TEST_ARGS' {
            try {
                $env:DELPHI_TEST_ARGS = '--hidebanner --consolemode:Quiet'
                $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                    '-ResultsFile', $script:ArgProbe, '-OutputLevel', 'quiet'
                )
                $run.ExitCode | Should -Be 0 -Because ($run.StdErr -join "`n")
            }
            finally { $env:DELPHI_TEST_ARGS = $null }
        }

        It 'takes the results path from an -xml: inside -Arguments' {
            # An existing pipeline may already pass DUnitX's own -xml:. It wins,
            # because appending a second one would be ambiguous.
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                "-Arguments:-xml:$script:ArgProbe", '-Execute', 'does-not-matter.exe', '-OutputLevel', 'quiet'
            )
            # The executable is missing, so this stops at exit 3 -- but the
            # message proves the path came from -Arguments rather than defaulting.
            $run.ExitCode | Should -Be 3
            ($run.StdErr -join "`n") | Should -BeLike '*does-not-matter.exe*'
        }
    }

    Context 'running a test executable' {

        BeforeAll {
            $script:ExecDir = Join-Path $script:WorkDir 'exec'
            New-Item -Path $script:ExecDir -ItemType Directory -Force | Out-Null
            $script:ExecResults = Join-Path $script:ExecDir 'dunitx-results.xml'
            $script:GoodSource  = Get-FixturePath 'all-passing.xml'
            $script:BadSource   = Get-FixturePath 'with-failures.xml'
        }

        AfterEach {
            Remove-Item -LiteralPath $script:ExecResults -Force -ErrorAction SilentlyContinue
        }

        It 'runs the executable and reports the results it wrote' {
            $stub = Write-StubTestExecutable -Path (Join-Path $script:ExecDir 'passing') `
                -ResultsSource $script:GoodSource -ResultsTarget $script:ExecResults
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-Execute', $stub, '-ResultsFile', $script:ExecResults, '-Json'
            )
            $run.ExitCode | Should -Be 0 -Because ($run.StdErr -join "`n")
            $result = $run.StdOut -join "`n" | ConvertFrom-Json
            $result.mode     | Should -Be 'Execute'
            $result.total    | Should -Be 4
            $result.exitCode | Should -Be 0
            $result.elapsedSeconds | Should -BeGreaterOrEqual 0
        }

        It 'exits 4 when the executable exits 0 having written nothing' {
            # THE failure mode this tool exists for: an executable that rejects
            # its command line prints a usage error and exits 0 without running
            # a test, which is byte-identical to a clean pass by exit code.
            $stub = Write-StubTestExecutable -Path (Join-Path $script:ExecDir 'silent')
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-Execute', $stub, '-ResultsFile', $script:ExecResults
            )
            $run.ExitCode | Should -Be 4
            ($run.StdErr -join "`n") | Should -BeLike '*Results file not found*'
            ($run.StdErr -join "`n") | Should -BeLike '*exit code 0*' -Because 'the disagreement is the diagnostic'
        }

        It 'does not report a previous run when this one writes nothing' {
            # The stale results are removed BEFORE the run, so a green file left
            # by yesterday cannot be served up as today's result.
            Copy-Item -LiteralPath $script:GoodSource -Destination $script:ExecResults -Force
            $stub = Write-StubTestExecutable -Path (Join-Path $script:ExecDir 'silent2')
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-Execute', $stub, '-ResultsFile', $script:ExecResults, '-Json'
            )
            $run.ExitCode | Should -Be 4
            ($run.StdOut -join "`n") | Should -Not -BeLike '*"passed": 4*'
            # Pin the DELETION specifically. There is a timestamp fallback for a
            # file that could not be removed, and it catches this case too -- so
            # without this assertion the test passes whether or not the delete
            # ever happens, and the stronger of the two guards goes untested.
            Test-Path -LiteralPath $script:ExecResults | Should -BeFalse -Because 'the previous results are deleted before the run, not merely compared afterwards'
        }

        It 'falls back to a timestamp check when the stale file cannot be removed' -Skip:(-not $IsWindows) {
            # Deletion can fail on a locked or read-only file. That must degrade
            # to "not updated by this run", not to reporting the old numbers.
            #
            # Windows only: the guard relies on a mandatory file lock, which is
            # a Windows semantic. POSIX advisory locks do not stop unlink, and
            # root ignores permissions entirely -- so on Linux the delete
            # succeeds, the fallback never engages, and the test would fail for
            # a reason that has nothing to do with the tool. (Reported from a
            # root Linux container; reproduced as a skip rather than papered
            # over with a permission tweak that root would also ignore.)
            Copy-Item -LiteralPath $script:GoodSource -Destination $script:ExecResults -Force
            $handle = [System.IO.File]::Open($script:ExecResults, 'Open', 'Read', 'None')
            try {
                $stub = Write-StubTestExecutable -Path (Join-Path $script:ExecDir 'locked')
                $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                    '-Execute', $stub, '-ResultsFile', $script:ExecResults, '-Json'
                )
                $run.ExitCode | Should -Be 4
                ($run.StdErr -join "`n") | Should -BeLike '*not updated by this run*'
                ($run.StdOut -join "`n") | Should -Not -BeLike '*"passed": 4*'
            }
            finally { $handle.Dispose() }
        }

        It 'exits 4 when the executable fails but the results record no failure' {
            # The two sources disagree, so neither is trusted.
            $stub = Write-StubTestExecutable -Path (Join-Path $script:ExecDir 'liar') `
                -ResultsSource $script:GoodSource -ResultsTarget $script:ExecResults -ExitCode 3
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-Execute', $stub, '-ResultsFile', $script:ExecResults
            )
            $run.ExitCode | Should -Be 4
            ($run.StdErr -join "`n") | Should -BeLike '*record no failure*'
        }

        It 'accepts a non-zero exit code when the results DO record the failure' {
            # A DUnitX exe sets ExitCode on failure, so this is the normal red run.
            $stub = Write-StubTestExecutable -Path (Join-Path $script:ExecDir 'honest') `
                -ResultsSource $script:BadSource -ResultsTarget $script:ExecResults -ExitCode 1
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-Execute', $stub, '-ResultsFile', $script:ExecResults, '-Json'
            )
            $run.ExitCode | Should -Be 5
            ($run.StdOut -join "`n" | ConvertFrom-Json).status | Should -Be 'failing'
        }

        It 'closes stdin so a "press Enter to quit" prompt does not hang the run' {
            # A DUnitX project built WITHOUT the CI define calls System.Readln
            # under -exit:Pause. With stdin left open this blocks for the full
            # timeout; the 5s timeout here is far below the 300s default, so a
            # regression shows up as a timeout exit rather than a slow pass.
            $stub = Write-StubTestExecutable -Path (Join-Path $script:ExecDir 'prompt') `
                -ResultsSource $script:GoodSource -ResultsTarget $script:ExecResults -ReadStdin
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-Execute', $stub, '-ResultsFile', $script:ExecResults, '-TimeoutSeconds', '5', '-Json'
            )
            $run.ExitCode | Should -Be 0 -Because ($run.StdErr -join "`n")
            ($run.StdOut -join "`n" | ConvertFrom-Json).total | Should -Be 4
        }
    }

    Context 'gating switches' {

        BeforeAll {
            # with-failures.xml already fails, so -FailOnIgnored is proved
            # against a file whose ONLY blemish is the ignored test.
            $xml = [System.IO.File]::ReadAllText((Get-FixturePath 'with-failures.xml'))
            $xml = $xml -replace 'result="Failure" success="False"', 'result="Success" success="True"'
            $xml = $xml -replace 'result="Error" success="False"',   'result="Success" success="True"'
            $xml = $xml -replace 'errors="1" failures="3"',          'errors="0" failures="0"'
            $script:IgnoredOnly = Join-Path $script:WorkDir 'ignored-only.xml'
            [System.IO.File]::WriteAllText($script:IgnoredOnly, $xml)
        }

        It 'passes a run with ignored tests by default' {
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @('-ResultsFile', $script:IgnoredOnly, '-OutputLevel', 'quiet')
            $run.ExitCode | Should -Be 0
        }

        It 'fails that same run under -FailOnIgnored' {
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @('-ResultsFile', $script:IgnoredOnly, '-OutputLevel', 'quiet', '-FailOnIgnored')
            $run.ExitCode | Should -Be 5
        }

        It 'exits 0 on a failing run under -AllowFailure, having still published' {
            $badge = Join-Path $script:WorkDir 'allowed/tests.svg'
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-ResultsFile', (Get-FixturePath 'with-failures.xml'), '-Badge', $badge, '-Json', '-AllowFailure'
            )
            $run.ExitCode | Should -Be 0
            $result = $run.StdOut -join "`n" | ConvertFrom-Json
            $result.status | Should -Be 'failing' -Because '-AllowFailure changes the exit code, not the verdict'
            $result.failed | Should -Be 3
            [System.IO.File]::ReadAllText($badge) | Should -BeLike '*3 failed*'
        }

        It 'does not let -AllowFailure mask a run that produced no results' {
            # -AllowFailure covers RECORDED test failures only.
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-ResultsFile', (Join-Path $script:WorkDir 'absent.xml'), '-OutputLevel', 'quiet', '-AllowFailure'
            )
            $run.ExitCode | Should -Be 4
        }
    }

    Context 'results that must not read as a clean pass' {

        It 'exits 4 when the results file does not exist' {
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-ResultsFile', (Join-Path $script:WorkDir 'no-such-results.xml')
            )
            $run.ExitCode | Should -Be 4
            ($run.StdErr -join "`n") | Should -BeLike '*Results file not found*'
        }

        It 'exits 6 on a results file with no test cases' {
            # Zero failures and zero tests are not the same thing.
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @('-ResultsFile', (Get-FixturePath 'empty-suite.xml'))
            $run.ExitCode | Should -Be 6
            ($run.StdErr -join "`n") | Should -BeLike '*No tests were executed*'
        }

        It 'exits 4 on a truncated results file' {
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @('-ResultsFile', (Get-FixturePath 'truncated.xml'))
            $run.ExitCode | Should -Be 4
            ($run.StdErr -join "`n") | Should -BeLike '*incomplete*'
        }

        It 'exits 4 on XML from a runner DUnitX is not' {
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @('-ResultsFile', (Get-FixturePath 'unsupported-root.xml'))
            $run.ExitCode | Should -Be 4
            ($run.StdErr -join "`n") | Should -BeLike '*test-run*'
        }

        It 'exits 4 on malformed XML' {
            $broken = Join-Path $script:WorkDir 'broken.xml'
            [System.IO.File]::WriteAllText($broken, '<test-results total="1"><test-case name="x"')
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @('-ResultsFile', $broken)
            $run.ExitCode | Should -Be 4
            ($run.StdErr -join "`n") | Should -BeLike '*Could not read*'
        }

        It 'refuses a document with a DTD instead of processing it' {
            # These files come out of a build, so an entity reference in one must
            # not reach the filesystem or the network.
            #
            # MEASURED on this machine with a bare XmlDocument.Load and the
            # entity in ELEMENT TEXT: Windows PowerShell 5.1 loaded the document
            # and put the file's contents in the message -- a real
            # exfiltration, because .NET Framework supplies a resolver by
            # default. PowerShell 7 resolved it to empty. (An entity in an
            # ATTRIBUTE value is illegal XML and is rejected either way, so that
            # shape proves nothing.) Prohibiting the DTD outright is what makes
            # both hosts behave the same, so the diagnostic is asserted too:
            # without DtdProcessing = Prohibit the document parses and this test
            # would go green on a tool that merely got lucky with its host.
            $secret = Join-Path $script:WorkDir 'secret.txt'
            [System.IO.File]::WriteAllText($secret, 'TOP-SECRET-VALUE')
            $uri = 'file:///' + ($secret -replace '\\', '/')
            $xxe = Join-Path $script:WorkDir 'xxe.xml'
            [System.IO.File]::WriteAllText($xxe, @"
<?xml version="1.0"?>
<!DOCTYPE test-results [<!ENTITY leak SYSTEM "$uri">]>
<test-results total="1" ignored="0"><test-suite type="Fixture" name="TA" time="0.001"><results>
<test-case name="Leaky" result="Failure" time="0.000"><failure><message>&leak;</message></failure></test-case>
</results></test-suite></test-results>
"@)
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @('-ResultsFile', $xxe, '-Json')
            $run.ExitCode | Should -Be 4
            ($run.StdErr -join "`n") | Should -BeLike '*DTD is prohibited*'
            ($run.StdOut -join "`n") | Should -Not -BeLike '*TOP-SECRET-VALUE*'
            ($run.StdErr -join "`n") | Should -Not -BeLike '*TOP-SECRET-VALUE*'
        }

        It 'overwrites the badge with the bad news, and the report with a status' {
            # Neither artifact may keep asserting a verdict the run no longer
            # supports. The badge goes red; the report is REPLACED by a short
            # status note rather than either kept stale or filled with detail
            # read out of a file that did not reconcile.
            $badge   = Join-Path $script:WorkDir 'untrusted/tests.svg'
            $summary = Join-Path $script:WorkDir 'untrusted/summary.md'
            [void](New-Item -Path (Split-Path $badge -Parent) -ItemType Directory -Force)
            [System.IO.File]::WriteAllText($badge, '<svg>STALE 999 passed</svg>')

            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-ResultsFile', (Get-FixturePath 'truncated.xml'), '-Badge', $badge, '-Summary', $summary
            )
            $run.ExitCode | Should -Be 4
            $content = [System.IO.File]::ReadAllText($badge)
            $content | Should -Not -BeLike '*STALE*'
            $content | Should -BeLike '*error*'

            $report = [System.IO.File]::ReadAllText($summary)
            $report | Should -Match '(?m)^\*\*ERROR\*\*'
            $report | Should -Not -BeLike '*## Failures*'
            $report | Should -BeLike '*incomplete*' -Because 'the reason belongs in the report, not only on stderr'
        }

        It 'publishes "no results" rather than green when the file is absent' {
            $badge = Join-Path $script:WorkDir 'noresults/tests.json'
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-ResultsFile', (Join-Path $script:WorkDir 'gone.xml'), '-Badge', $badge
            )
            $run.ExitCode | Should -Be 4
            $endpoint = [System.IO.File]::ReadAllText($badge) | ConvertFrom-Json
            $endpoint.message | Should -Be 'no results'
            $endpoint.color   | Should -Be 'lightgrey'
        }
    }

    Context 'argument validation' {

        It 'exits 2 when neither -Execute nor -ResultsFile is given' {
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @('-OutputLevel', 'quiet')
            $run.ExitCode | Should -Be 2
            ($run.StdErr -join "`n") | Should -BeLike '*-Execute*'
        }

        It 'exits 3 when the test executable does not exist' {
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-Execute', (Join-Path $script:WorkDir 'no-such-tests.exe')
            )
            $run.ExitCode | Should -Be 3
            ($run.StdErr -join "`n") | Should -BeLike '*Test executable not found*'
        }

        It 'exits 2 on a badge extension it cannot write' {
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-ResultsFile', (Get-FixturePath 'all-passing.xml'), '-Badge', (Join-Path $script:WorkDir 'b.png')
            )
            $run.ExitCode | Should -Be 2
            ($run.StdErr -join "`n") | Should -BeLike '*.svg or .json*'
        }

        It 'rejects a -SummaryLevel outside the set' {
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-ResultsFile', (Get-FixturePath 'all-passing.xml'), '-SummaryLevel', 'verbose'
            )
            $run.ExitCode | Should -Not -Be 0
        }
    }

    Context '-SummaryLevel' {

        It 'writes <Level> content' -ForEach @(
            @{ Level = 'compact';  ExpectFailures = $false; ExpectFixtures = $false }
            @{ Level = 'summary';  ExpectFailures = $true;  ExpectFixtures = $false }
            @{ Level = 'detailed'; ExpectFailures = $true;  ExpectFixtures = $true }
        ) {
            $summary = Join-Path $script:WorkDir "level-$Level.md"
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-ResultsFile', (Get-FixturePath 'with-failures.xml')
                '-Summary', $summary
                '-SummaryLevel', $Level
                '-OutputLevel', 'quiet'
            )
            $run.ExitCode | Should -Be 5
            $markdown = [System.IO.File]::ReadAllText($summary)
            $markdown | Should -BeLike '*| Total | Passed |*'
            if ($ExpectFailures) { $markdown | Should -BeLike '*## Failures*' }
            else                 { $markdown | Should -Not -BeLike '*## Failures*' }
            if ($ExpectFixtures) { $markdown | Should -BeLike '*Per-fixture results*' }
            else                 { $markdown | Should -Not -BeLike '*Per-fixture results*' }
        }
    }

    Context '-Readme' {

        It 'repoints a Shields.io badge in a Markdown file' {
            $readme = Join-Path $script:WorkDir 'README-under-test.md'
            [System.IO.File]::WriteAllText($readme, "# Project`n`n![DUnitX](https://img.shields.io/badge/DUnitX-stale-red)`n")
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-ResultsFile', (Get-FixturePath 'all-passing.xml'), '-Readme', $readme, '-OutputLevel', 'quiet'
            )
            $run.ExitCode | Should -Be 0 -Because ($run.StdErr -join "`n")
            [System.IO.File]::ReadAllText($readme) | Should -Match ([regex]::Escape('![DUnitX](https://img.shields.io/badge/DUnitX-4%20passed-brightgreen)'))
        }

        It 'exits 7 when the badge is not in the README' {
            $readme = Join-Path $script:WorkDir 'README-no-badge.md'
            [System.IO.File]::WriteAllText($readme, "# Project with no badge`n")
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-ResultsFile', (Get-FixturePath 'all-passing.xml'), '-Readme', $readme, '-OutputLevel', 'quiet'
            )
            $run.ExitCode | Should -Be 7
            ($run.StdErr -join "`n") | Should -BeLike '*No badge with alt text*'
        }

        It 'keeps the test failure exit code ahead of a README problem' {
            # A broken README must not hide a red suite.
            $readme = Join-Path $script:WorkDir 'README-no-badge-2.md'
            [System.IO.File]::WriteAllText($readme, "# No badge`n")
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-ResultsFile', (Get-FixturePath 'with-failures.xml'), '-Readme', $readme, '-OutputLevel', 'quiet'
            )
            $run.ExitCode | Should -Be 5
        }
    }

    Context '-WhatIf' {

        BeforeAll {
            $script:WhatIfBadge = Join-Path $script:WorkDir 'whatif/tests.svg'
            $script:WhatIfRun = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-ResultsFile', (Get-FixturePath 'with-failures.xml')
                '-Badge',       $script:WhatIfBadge
                '-Json', '-WhatIf'
            )
        }

        It 'exits 0 without reading the results' {
            $script:WhatIfRun.ExitCode | Should -Be 0
        }

        It 'writes no artifacts' {
            Test-Path -LiteralPath $script:WhatIfBadge | Should -BeFalse
        }

        It 'reports the WhatIf mode in the result' {
            ($script:WhatIfRun.StdOut -join "`n" | ConvertFrom-Json).mode | Should -Be 'WhatIf (no changes)'
        }

        It 'keeps stdout parseable, with no "What if:" line in front of the JSON' {
            # ShouldProcess writes that line through the host, which in a
            # redirected child is the same handle as stdout.
            ($script:WhatIfRun.StdOut -join "`n") | Should -Not -BeLike '*What if*'
            { $script:WhatIfRun.StdOut -join "`n" | ConvertFrom-Json } | Should -Not -Throw
        }

        It 'still applies the config file, and prints no "Set variable" line' {
            # Set-Variable supports ShouldProcess, so under -WhatIf it used to
            # skip the assignment -- config vanished entirely and the preview
            # reported "Specify -Execute". The "What if: Set variable" line also
            # landed on stdout, defeating the JSON purity bypass further down.
            $dir = Join-Path $script:WorkDir 'whatifcfg'
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
            $probe = Join-Path $dir 'results.xml'
            Copy-Item -LiteralPath (Get-FixturePath 'all-passing.xml') -Destination $probe -Force
            [System.IO.File]::WriteAllText((Join-Path $dir 'delphi-test.json'), (@{ resultsFile = $probe } | ConvertTo-Json))

            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @('-RootPath', $dir, '-WhatIf')
            $run.ExitCode | Should -Be 0 -Because 'the config supplies the input, so there is something to preview'
            ($run.StdOut -join "`n") | Should -Not -BeLike '*Set variable*'
            ($run.StdOut -join "`n") | Should -BeLike '*Report on DUnitX results*'
        }

        It 'still describes the operation when not emitting JSON' {
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-ResultsFile', (Get-FixturePath 'all-passing.xml'), '-WhatIf'
            )
            $run.ExitCode | Should -Be 0
            ($run.StdOut -join "`n") | Should -BeLike '*What if*'
        }
    }

    Context 'output levels' {

        It 'prints the per-test failure detail only at the detailed level' {
            $detailed = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @('-ResultsFile', (Get-FixturePath 'with-failures.xml'), '-OutputLevel', 'detailed')
            $summary  = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @('-ResultsFile', (Get-FixturePath 'with-failures.xml'), '-OutputLevel', 'summary')
            $quiet    = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @('-ResultsFile', (Get-FixturePath 'with-failures.xml'), '-OutputLevel', 'quiet')

            ($detailed.StdOut -join "`n") | Should -BeLike '*Expected 4 but got 5*'
            ($summary.StdOut  -join "`n") | Should -BeLike '*TBetaTests.E_Fails*'
            ($summary.StdOut  -join "`n") | Should -Not -BeLike '*Expected 4 but got 5*'
            ($quiet.StdOut    -join "`n") | Should -BeNullOrEmpty
        }

        It 'still exits 5 at the quiet level' {
            # Silence must not be mistaken for success.
            $quiet = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @('-ResultsFile', (Get-FixturePath 'with-failures.xml'), '-OutputLevel', 'quiet')
            $quiet.ExitCode | Should -Be 5
        }
    }

    Context 'configuration' {

        It 'takes defaults from a project delphi-test.json and lets the CLI win' {
            $projectDir = Join-Path $script:WorkDir 'configured'
            New-Item -Path $projectDir -ItemType Directory -Force | Out-Null
            $configured = Join-Path $projectDir 'from-config.md'
            $overridden = Join-Path $projectDir 'from-cli.md'
            $config = @{
                resultsFile  = (Get-FixturePath 'all-passing.xml')
                summary      = $configured
                summaryLevel = 'compact'
            } | ConvertTo-Json
            [System.IO.File]::WriteAllText((Join-Path $projectDir 'delphi-test.json'), $config)

            $fromConfig = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @('-RootPath', $projectDir, '-OutputLevel', 'quiet')
            $fromCli    = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @('-RootPath', $projectDir, '-OutputLevel', 'quiet', '-Summary', $overridden)

            $fromConfig.ExitCode | Should -Be 0 -Because ($fromConfig.StdErr -join "`n")
            Test-Path -LiteralPath $configured | Should -BeTrue -Because 'the config supplied both the input and the summary path'
            [System.IO.File]::ReadAllText($configured) | Should -Not -BeLike '*Per-fixture results*' -Because 'the config asked for the compact level'

            $fromCli.ExitCode | Should -Be 0 -Because ($fromCli.StdErr -join "`n")
            Test-Path -LiteralPath $overridden | Should -BeTrue -Because '-Summary on the CLI outranks the config'
        }

        It 'shows the merged configuration and exits without reporting' {
            $projectDir = Join-Path $script:WorkDir 'showconfig'
            New-Item -Path $projectDir -ItemType Directory -Force | Out-Null
            [System.IO.File]::WriteAllText((Join-Path $projectDir 'delphi-test.json'), (@{ summaryLevel = 'summary' } | ConvertTo-Json))

            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @('-RootPath', $projectDir, '-ShowConfig', '-Json')
            $run.ExitCode | Should -Be 0
            ($run.StdOut -join "`n" | ConvertFrom-Json).summaryLevel | Should -Be 'summary'
        }
    }

    Context 'the config layer must not change WHICH run happens' {

        BeforeAll {
            $script:HijackDir = Join-Path $script:WorkDir 'hijack'
            New-Item -Path $script:HijackDir -ItemType Directory -Force | Out-Null
            # A stub that overwrites whatever results file it is pointed at.
            $script:HijackGood = Join-Path $script:HijackDir 'good.xml'
            Copy-Item -LiteralPath (Get-FixturePath 'all-passing.xml') -Destination $script:HijackGood
            # Targets saved.xml, so the hijack test can prove the file was not
            # touched rather than merely that the stub could not reach it.
            $script:HijackStub = Write-StubTestExecutable -Path (Join-Path $script:HijackDir 'overwriter') `
                -ResultsSource $script:HijackGood -ResultsTarget (Join-Path $script:HijackDir 'saved.xml')
            # Targets the default results name, for the cases that do let the
            # config supply the executable and then read what it wrote.
            $script:DefaultingStub = Write-StubTestExecutable -Path (Join-Path $script:HijackDir 'defaulting') `
                -ResultsSource $script:HijackGood -ResultsTarget (Join-Path $script:HijackDir 'dunitx-results.xml')
            [System.IO.File]::WriteAllText(
                (Join-Path $script:HijackDir 'delphi-test.json'),
                (@{ execute = $script:HijackStub } | ConvertTo-Json))
            $script:HijackDefaultDir = Join-Path $script:WorkDir 'hijack-default'
            New-Item -Path $script:HijackDefaultDir -ItemType Directory -Force | Out-Null
            [System.IO.File]::WriteAllText(
                (Join-Path $script:HijackDefaultDir 'delphi-test.json'),
                (@{ execute = $script:DefaultingStub } | ConvertTo-Json))
        }

        It 'does not run a config execute when the CLI named -ResultsFile' {
            # THE bug this guard exists for: `-ResultsFile saved.xml` is
            # documented as running nothing, but a config `execute` turned it
            # into a run that DELETED saved.xml and overwrote it with the new
            # results -- reporting "4 passed" for a file that held 3 failures.
            $saved = Join-Path $script:HijackDir 'saved.xml'
            Copy-Item -LiteralPath (Get-FixturePath 'with-failures.xml') -Destination $saved -Force

            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-RootPath', $script:HijackDir, '-ResultsFile', $saved, '-Json'
            )
            $result = $run.StdOut -join "`n" | ConvertFrom-Json

            $run.ExitCode   | Should -Be 5 -Because 'the file on disk records three failures'
            $result.mode    | Should -Be 'Report (no run)' -Because 'the CLI asked for a report, not a run'
            $result.failed  | Should -Be 3
            Test-Path -LiteralPath $saved | Should -BeTrue -Because 'a read-only command must not delete its input'
            [System.IO.File]::ReadAllText($saved) | Should -BeLike '*failures="3"*' -Because 'nor overwrite it'
        }

        It 'still uses a config execute when the CLI named no input at all' {
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-RootPath', $script:HijackDir, '-Json'
            )
            ($run.StdOut -join "`n" | ConvertFrom-Json).mode | Should -Be 'Execute'
        }

        It 'resolves a config path against -RootPath, not the current directory' {
            # The config is found via -RootPath, so the paths inside it describe
            # that project. Resolving them against the caller's directory made a
            # perfectly good config report "executable not found" -- and it is
            # the whole run that has to succeed here, not just the path lookup.
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-RootPath', $script:HijackDefaultDir, '-Json'
            )
            $run.ExitCode | Should -Be 0 -Because ($run.StdErr -join "`n")
            $result = $run.StdOut -join "`n" | ConvertFrom-Json
            $result.execute | Should -BeLike '*defaulting*'
            $result.total   | Should -Be 4
        }
    }

    Context 'an -xml: argument must not redirect a report-only read' {

        BeforeAll {
            $script:RedirectDir = Join-Path $script:WorkDir 'redirect'
            New-Item -Path $script:RedirectDir -ItemType Directory -Force | Out-Null
            $script:RedirectSaved = Join-Path $script:RedirectDir 'saved.xml'
            $script:RedirectDecoy = Join-Path $script:RedirectDir 'decoy.xml'
            Copy-Item -LiteralPath (Get-FixturePath 'with-failures.xml') -Destination $script:RedirectSaved -Force
            Copy-Item -LiteralPath (Get-FixturePath 'all-passing.xml')   -Destination $script:RedirectDecoy -Force
        }

        It 'reads -ResultsFile, not an -xml: from <Source>' -ForEach @(
            @{ Source = 'DELPHI_TEST_ARGS' }
            @{ Source = 'config arguments' }
        ) {
            # The decoy is GREEN and the real file is RED, so a wrong read shows
            # up as a wrong verdict rather than only a wrong path. Reported
            # status=passing / 4 passed / exit 0 for a file recording three
            # failures: the same door as the config `execute` case, different
            # handle.
            $cfg = Join-Path $script:RedirectDir 'delphi-test.json'
            Remove-Item -LiteralPath $cfg -Force -ErrorAction SilentlyContinue
            try {
                if ($Source -eq 'DELPHI_TEST_ARGS') {
                    $env:DELPHI_TEST_ARGS = "-xml:$script:RedirectDecoy"
                }
                else {
                    [System.IO.File]::WriteAllText($cfg, (@{ arguments = "-xml:$script:RedirectDecoy" } | ConvertTo-Json))
                }
                $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                    '-RootPath', $script:RedirectDir, '-ResultsFile', $script:RedirectSaved, '-Json'
                )
            }
            finally {
                $env:DELPHI_TEST_ARGS = $null
                Remove-Item -LiteralPath $cfg -Force -ErrorAction SilentlyContinue
            }

            $result = $run.StdOut -join "`n" | ConvertFrom-Json
            $run.ExitCode       | Should -Be 5 -Because 'the named file records three failures'
            $result.resultsFile | Should -Be $script:RedirectSaved
            $result.failed      | Should -Be 3
            ($run.StdErr -join "`n") | Should -BeLike '*Ignoring the -xml: argument*'
        }

        It 'still lets an -xml: argument win when a test IS being run' {
            # With -Execute there is a child process, so the argument has
            # something to act on and remains authoritative over -ResultsFile.
            $stub = Write-StubTestExecutable -Path (Join-Path $script:RedirectDir 'writer') `
                -ResultsSource (Get-FixturePath 'all-passing.xml') -ResultsTarget $script:RedirectDecoy
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-Execute', $stub, '-ResultsFile', $script:RedirectSaved,
                "-Arguments:-xml:$script:RedirectDecoy", '-Json'
            )
            $result = $run.StdOut -join "`n" | ConvertFrom-Json
            $result.resultsFile | Should -Be $script:RedirectDecoy
            ($run.StdErr -join "`n") | Should -BeLike '*-ResultsFile is ignored*'
        }
    }

    Context 'fixture names are disambiguated everywhere, not only in the table' {

        It 'qualifies an ambiguous fixture in the failure heading and the JSON' {
            # The per-fixture table already qualified these. A failure reported
            # as "TSharedTests.Two" did not say WHICH TSharedTests, which is the
            # one place the answer matters.
            $results = Join-Path $script:WorkDir 'ambiguous.xml'
            [System.IO.File]::WriteAllText($results, (Get-AmbiguousFixtureXml))
            $summary = Join-Path $script:WorkDir 'ambiguous.md'

            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-ResultsFile', $results, '-Summary', $summary, '-SummaryLevel', 'detailed', '-Json'
            )
            $run.ExitCode | Should -Be 5
            $result = $run.StdOut -join "`n" | ConvertFrom-Json

            @($result.failures).Count | Should -Be 1
            $result.failures[0].fixture    | Should -Be 'UnitB.TSharedTests' -Because 'the short name is ambiguous here'
            $result.failures[0].fixtureKey | Should -Be 'UnitB.TSharedTests'

            [System.IO.File]::ReadAllText($summary) | Should -BeLike '*### UnitB.TSharedTests.Two*'
        }

        It 'leaves an unambiguous fixture short' {
            # Qualifying unconditionally would make every ordinary report noisier.
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-ResultsFile', (Get-FixturePath 'with-failures.xml'), '-Json'
            )
            @($run.StdOut -join "`n" | ConvertFrom-Json).failures[0].fixture | Should -Be 'TAlphaTests'
        }
    }

    Context 'configuration errors are the caller problem they are' {

        BeforeAll {
            $script:BadCfgDir = Join-Path $script:WorkDir 'badcfg'
            New-Item -Path $script:BadCfgDir -ItemType Directory -Force | Out-Null
        }

        AfterEach {
            Remove-Item -LiteralPath (Join-Path $script:BadCfgDir 'delphi-test.json') -Force -ErrorAction SilentlyContinue
        }

        It 'exits 2 on a config file that exists but does not parse' {
            # It used to warn and carry on with the file's settings silently
            # dropped -- including a failOnIgnored gate, so one stray comma
            # could turn a red run green.
            # A trailing comma will not do: PowerShell 7's ConvertFrom-Json
            # accepts it, so the file has to be broken in a way both hosts reject.
            [System.IO.File]::WriteAllText((Join-Path $script:BadCfgDir 'delphi-test.json'), '{ "summaryLevel": ')
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-RootPath', $script:BadCfgDir, '-ResultsFile', (Get-FixturePath 'all-passing.xml')
            )
            $run.ExitCode | Should -Be 2
            ($run.StdErr -join "`n") | Should -BeLike '*could not be parsed*'
        }

        It 'exits 2 on an out-of-range <Key>, not 1' -ForEach @(
            @{ Key = 'timeoutSeconds'; Value = 0;        Expect = 'timeoutSeconds' }
            @{ Key = 'summaryLevel';   Value = 'full';   Expect = 'summaryLevel' }
            @{ Key = 'outputLevel';    Value = 'shouty'; Expect = 'outputLevel' }
        ) {
            # Bad input is the caller's to fix (2); an unexpected error is ours (1).
            [System.IO.File]::WriteAllText((Join-Path $script:BadCfgDir 'delphi-test.json'), (@{ $Key = $Value } | ConvertTo-Json))
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-RootPath', $script:BadCfgDir, '-ResultsFile', (Get-FixturePath 'all-passing.xml')
            )
            $run.ExitCode | Should -Be 2
            ($run.StdErr -join "`n") | Should -BeLike "*$Expect*"
        }

        It 'exits 2 on a non-boolean value for a boolean key' {
            # `"failOnIgnored": "yes"` compared unequal to $true and was dropped
            # in silence, leaving the gate OFF on a run its author believed was
            # gated -- the same failure an unparseable config already exits for.
            [System.IO.File]::WriteAllText((Join-Path $script:BadCfgDir 'delphi-test.json'), '{ "failOnIgnored": "yes" }')
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-RootPath', $script:BadCfgDir, '-ResultsFile', (Get-FixturePath 'all-passing.xml')
            )
            $run.ExitCode | Should -Be 2
            ($run.StdErr -join "`n") | Should -BeLike '*failOnIgnored*'
            ($run.StdErr -join "`n") | Should -BeLike '*true or false*'
        }

        It 'warns, but continues, on a key it does not recognise' {
            # A misspelling such as failOnIgnore is indistinguishable from an
            # absent gate. A warning rather than an error, so an older tool can
            # still read a newer config.
            [System.IO.File]::WriteAllText((Join-Path $script:BadCfgDir 'delphi-test.json'), '{ "failOnIgnore": true }')
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-RootPath', $script:BadCfgDir, '-ResultsFile', (Get-FixturePath 'all-passing.xml'), '-Json'
            )
            $run.ExitCode | Should -Be 0 -Because 'an unknown key must not stop the run'
            ($run.StdErr -join "`n") | Should -BeLike "*Unrecognised config key 'failOnIgnore'*"
            ($run.StdOut -join "`n") | Should -Not -BeLike '*Unrecognised*' -Because 'stdout stays machine-readable'
        }

        It 'does not warn about the keys it does document' {
            [System.IO.File]::WriteAllText((Join-Path $script:BadCfgDir 'delphi-test.json'),
                (@{ summaryLevel = 'compact'; includeTimes = $false; failOnIgnored = $false; badgeLabel = 'X' } | ConvertTo-Json))
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-RootPath', $script:BadCfgDir, '-ResultsFile', (Get-FixturePath 'all-passing.xml')
            )
            ($run.StdErr -join "`n") | Should -Not -BeLike '*Unrecognised*'
        }

        It 'exits 2 and still emits the document when -RootPath does not exist' {
            # Resolve-ToolRoot exited directly, bypassing the publish step, so
            # -Json printed nothing at all and a consumer had only an exit code.
            $outFile = Join-Path $script:WorkDir 'badroot.json'
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-RootPath', (Join-Path $script:WorkDir 'no-such-dir'),
                '-ResultsFile', (Get-FixturePath 'all-passing.xml'),
                '-OutputFile', $outFile, '-Json'
            )
            $run.ExitCode | Should -Be 2
            $result = $run.StdOut -join "`n" | ConvertFrom-Json
            $result.ok    | Should -BeFalse
            $result.error | Should -BeLike '*Root path does not exist*'
            Test-Path -LiteralPath $outFile | Should -BeTrue -Because 'the result file is written on this path too'
        }

        It 'exits 2 on a non-boolean searchParentFolders' {
            # Compared with -eq $true, "yes" silently disabled traversal and
            # dropped every setting the ancestors would have contributed --
            # including a gate the author believes is active. MEASURED against a
            # parent config carrying failOnIgnored: "yes" gave exit 0 where true
            # gave exit 5.
            [System.IO.File]::WriteAllText((Join-Path $script:BadCfgDir 'delphi-test.json'), '{ "searchParentFolders": "yes" }')
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-RootPath', $script:BadCfgDir, '-ResultsFile', (Get-FixturePath 'all-passing.xml')
            )
            $run.ExitCode | Should -Be 2
            ($run.StdErr -join "`n") | Should -BeLike '*searchParentFolders*'
            ($run.StdErr -join "`n") | Should -BeLike '*true or false*'
        }

        It 'exits 2 on a non-boolean stop flag in an ANCESTOR config' {
            # Validating only the nearest value leaves the setting half-checked:
            # a typo in an ancestor would silently fail to stop the walk.
            $parent = Join-Path $script:WorkDir 'spf-parent'
            $child  = Join-Path $parent 'child'
            New-Item -Path $child -ItemType Directory -Force | Out-Null
            [System.IO.File]::WriteAllText((Join-Path $parent 'delphi-test.json'), '{ "searchParentFolders": "nope" }')
            [System.IO.File]::WriteAllText((Join-Path $child  'delphi-test.json'), '{ "searchParentFolders": true }')

            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-RootPath', $child, '-ResultsFile', (Get-FixturePath 'all-passing.xml')
            )
            $run.ExitCode | Should -Be 2
            ($run.StdErr -join "`n") | Should -BeLike '*searchParentFolders*'
        }

        It 'still traverses when the flag is a real boolean' {
            # The control, and the one that proves the validation did not simply
            # break traversal: an ancestor gate must still change the verdict.
            $parent = Join-Path $script:WorkDir 'spf-works'
            $child  = Join-Path $parent 'child'
            New-Item -Path $child -ItemType Directory -Force | Out-Null
            [System.IO.File]::WriteAllText((Join-Path $parent 'delphi-test.json'), (@{ failOnIgnored = $true } | ConvertTo-Json))
            [System.IO.File]::WriteAllText((Join-Path $child  'delphi-test.json'), (@{ searchParentFolders = $true } | ConvertTo-Json))

            $ignoredOnly = Join-Path $child 'results.xml'
            [System.IO.File]::WriteAllText($ignoredOnly, (Get-IgnoredOnlyResultXml))

            $withTraversal = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-RootPath', $child, '-ResultsFile', $ignoredOnly, '-OutputLevel', 'quiet'
            )
            $withTraversal.ExitCode | Should -Be 5 -Because "the parent's failOnIgnored gate must reach the run"

            [System.IO.File]::WriteAllText((Join-Path $child 'delphi-test.json'), (@{ searchParentFolders = $false } | ConvertTo-Json))
            $withoutTraversal = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-RootPath', $child, '-ResultsFile', $ignoredOnly, '-OutputLevel', 'quiet'
            )
            $withoutTraversal.ExitCode | Should -Be 0 -Because 'opting out must still skip the parent layer'
        }

        It 'exits 2 when an explicit -ConfigFile does not exist' {
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-ConfigFile', (Join-Path $script:BadCfgDir 'absent.json'), '-ResultsFile', (Get-FixturePath 'all-passing.xml')
            )
            $run.ExitCode | Should -Be 2
        }

        It 'lets a project opt out of parent traversal against the home config' {
            # The nearest layer that states a preference wins, so a project
            # saying false is not overruled by a home config saying true.
            # NOT $home: that is a read-only automatic variable in PowerShell.
            $fakeHome = $env:DELPHI_TEST_HOME_OVERRIDE
            [System.IO.File]::WriteAllText((Join-Path $fakeHome 'delphi-test.json'), (@{ searchParentFolders = $true; badgeLabel = 'FromHome' } | ConvertTo-Json))
            try {
                $parent = Join-Path $script:WorkDir 'traverse'
                $child  = Join-Path $parent 'child'
                New-Item -Path $child -ItemType Directory -Force | Out-Null
                [System.IO.File]::WriteAllText((Join-Path $parent 'delphi-test.json'), (@{ badgeLabel = 'FromParent' } | ConvertTo-Json))
                [System.IO.File]::WriteAllText((Join-Path $child  'delphi-test.json'), (@{ searchParentFolders = $false } | ConvertTo-Json))

                $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @('-RootPath', $child, '-ShowConfig', '-Json')
                $run.ExitCode | Should -Be 0 -Because ($run.StdErr -join "`n")
                ($run.StdOut -join "`n" | ConvertFrom-Json).badgeLabel |
                    Should -Be 'FromHome' -Because 'the project said do not traverse, so the parent layer is skipped'
            }
            finally { Remove-Item -LiteralPath (Join-Path $fakeHome 'delphi-test.json') -Force -ErrorAction SilentlyContinue }
        }
    }

    Context 'reports for a run that produced nothing trustworthy' {

        It 'replaces a stale report instead of leaving its verdict standing' {
            # The badge going red while last week's report still says PASSED is
            # the stale-green problem in another costume.
            $summary = Join-Path $script:WorkDir 'stale/summary.md'
            [void](New-Item -Path (Split-Path $summary -Parent) -ItemType Directory -Force)
            [System.IO.File]::WriteAllText($summary, "# Test Results`n`n**PASSED** -- 999 of 999 executed tests passed.`n")

            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-ResultsFile', (Get-FixturePath 'truncated.xml'), '-Summary', $summary
            )
            $run.ExitCode | Should -Be 4
            $content = [System.IO.File]::ReadAllText($summary)
            $content | Should -Not -BeLike '*999*'
            $content | Should -Match '(?m)^\*\*ERROR\*\*'
            $content | Should -Not -BeLike '*## Failures*' -Because 'detail from a file that did not reconcile is worse than none'
        }
    }

    Context 'stdout stays machine-readable' {

        It 'keeps a warning off stdout under -Json' {
            # In a redirected child the host's warning output shares the stdout
            # handle, so a warning arrives stapled to the front of the document.
            $probe = Join-Path $script:WorkDir 'warn.xml'
            Copy-Item -LiteralPath (Get-FixturePath 'all-passing.xml') -Destination $probe -Force
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @(
                '-ResultsFile', $probe, "-Arguments:-xml:$probe", '-Execute', $script:HijackStub, '-Json'
            )
            ($run.StdOut -join "`n") | Should -Not -BeLike '*WARNING*'
            ($run.StdErr -join "`n") | Should -BeLike '*WARNING*' -Because 'the diagnostic is redirected, not dropped'
            { $run.StdOut -join "`n" | ConvertFrom-Json } | Should -Not -Throw
        }

        It 'emits the result document even for invalid arguments' {
            # Exit 2 used to print nothing at all under -Json, leaving a
            # consumer with only an exit code.
            $run = Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments @('-Json')
            $run.ExitCode | Should -Be 2
            $result = $run.StdOut -join "`n" | ConvertFrom-Json
            $result.ok    | Should -BeFalse
            $result.error | Should -BeLike '*-Execute*'
        }
    }

    Context 'idempotent artifacts' {

        It 'leaves an unchanged badge and report untouched on a repeat run' {
            # A committed badge that rewrites itself every CI run is noise.
            $badge   = Join-Path $script:WorkDir 'idem/tests.svg'
            $summary = Join-Path $script:WorkDir 'idem/summary.md'
            $stepArgs = @('-ResultsFile', (Get-FixturePath 'all-passing.xml'), '-Badge', $badge, '-Summary', $summary, '-OutputLevel', 'quiet')

            [void](Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments $stepArgs)
            $badgeStamp   = [System.IO.File]::GetLastWriteTimeUtc($badge)
            $summaryStamp = [System.IO.File]::GetLastWriteTimeUtc($summary)

            Start-Sleep -Milliseconds 50
            [void](Invoke-ToolProcess -ScriptPath $script:ToolPath -Arguments $stepArgs)

            [System.IO.File]::GetLastWriteTimeUtc($badge)   | Should -Be $badgeStamp
            [System.IO.File]::GetLastWriteTimeUtc($summary) | Should -Be $summaryStamp
        }
    }
}
