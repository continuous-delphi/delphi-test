# tests/pwsh/delphi-test.Summary.Tests.ps1
#
# Unit tests for the Markdown report at each -SummaryLevel.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Describe 'New-TestSummaryMarkdown' {

    BeforeAll {
        . "$PSScriptRoot/TestHelpers.ps1"
        . (Get-ScriptUnderTestPath)

        $script:Failing = Read-DUnitXResultFile -Path (Get-FixturePath 'with-failures.xml')
        $script:Passing = Read-DUnitXResultFile -Path (Get-FixturePath 'all-passing.xml')
    }

    Context 'the totals table, present at every level' {

        It 'appears at level <Level>' -ForEach @(
            @{ Level = 'compact' }
            @{ Level = 'summary' }
            @{ Level = 'detailed' }
        ) {
            $markdown = New-TestSummaryMarkdown -Title 'Test Results' -Results $script:Failing -Level $Level
            $markdown | Should -BeLike '*# Test Results*'
            $markdown | Should -BeLike '*| Total | Passed | Failed | Errors | Ignored |*'
            # 7 cases, 2 passed, 3 failed, 1 error, 1 ignored
            $markdown | Should -BeLike '*| 7 | 2 | 3 | 1 | 1 |*'
            $markdown | Should -Not -BeLike '*Duration*' -Because 'times are opt-in, so the report does not diff on every run'
        }

        It 'states the overall verdict' {
            $failed = New-TestSummaryMarkdown -Title 'T' -Results $script:Failing -Level 'compact'
            $passed = New-TestSummaryMarkdown -Title 'T' -Results $script:Passing -Level 'compact'
            $failed | Should -BeLike '***FAILED***'
            $passed | Should -BeLike '***PASSED***'
        }

        It 'credits the generating tool, version, and source format' {
            $markdown = New-TestSummaryMarkdown -Title 'T' -Results $script:Passing -Level 'compact'
            $markdown | Should -BeLike '*delphi-test*'
            $markdown | Should -BeLike '*NUnit2*'
        }

        It 'carries no timestamp, so a committed report is not a diff every run' {
            $first  = New-TestSummaryMarkdown -Title 'T' -Results $script:Passing -Level 'detailed'
            $second = New-TestSummaryMarkdown -Title 'T' -Results $script:Passing -Level 'detailed'
            $first | Should -Be $second
            $first | Should -Not -Match '\d{4}-\d{2}-\d{2}'
        }

        It 'renders a <Fmt> run the same way as the NUnit 2 one' -ForEach @(
            @{ Fixture = 'junit-with-failures.xml';  Fmt = 'JUnit' }
            @{ Fixture = 'nunit3-with-failures.xml'; Fmt = 'NUnit3' }
        ) {
            $rendered = New-TestSummaryMarkdown -Title 'T' -Results (Read-DUnitXResultFile -Path (Get-FixturePath $Fixture)) -Level 'summary'
            $rendered | Should -BeLike '*| 7 | 2 | 3 | 1 | 1 |*'
            $rendered | Should -BeLike '*## Failures (4)*'
            $rendered | Should -BeLike "*$Fmt*"
        }

        It 'takes the verdict from the caller rather than recomputing it' {
            # -FailOnIgnored makes a run with zero failures a FAILING run. A
            # report headed PASSED beside a red badge and exit code 5 is worse
            # than no report, so the status is passed in, not re-derived.
            # Matched as the verdict LINE, not a substring: -BeLike is
            # case-insensitive, so '*PASSED*' also matches "tests passed." in
            # the sentence that follows it.
            $markdown = New-TestSummaryMarkdown -Title 'T' -Results $script:Passing -Level 'compact' -Status 'failing'
            $markdown | Should -Match '(?m)^\*\*FAILED\*\* --'
            $markdown | Should -Not -Match '(?m)^\*\*PASSED\*\* --'
        }

        It 'reports a no-tests run as such, not as passed' {
            New-TestSummaryMarkdown -Title 'T' -Results $script:Passing -Level 'compact' -Status 'notests' |
                Should -BeLike '***NO TESTS***'
        }

        It 'adds durations only when asked, with a stable 3-decimal format' {
            $without = New-TestSummaryMarkdown -Title 'T' -Results $script:Failing -Level 'detailed'
            $with    = New-TestSummaryMarkdown -Title 'T' -Results $script:Failing -Level 'detailed' -IncludeTimes
            $without | Should -Not -BeLike '*Duration*'
            $with    | Should -BeLike '*| Total | Passed | Failed | Errors | Ignored | Duration |*'
            $with    | Should -BeLike '*0.042 s*'
            # Every time cell is fixed to 3 decimals, so a zero renders 0.000
            # rather than a bare 0 that reads as missing data.
            $zeroed = @{
                Format = 'NUnit2'; Total = 1; Passed = 1; Failed = 0; Errors = 0; Ignored = 0; Executed = 1; DurationSeconds = 0.0
                Fixtures = @(@{ Name = 'TFast'; Total = 1; Passed = 1; Failed = 0; Errors = 0; Ignored = 0; Seconds = 0.0 })
                Tests    = @(@{ Fixture = 'TFast'; Name = 'Quick'; Result = 'Success'; Seconds = 0.0; Message = ''; StackTrace = '' })
            }
            $rendered = New-TestSummaryMarkdown -Title 'T' -Results $zeroed -Level 'detailed' -IncludeTimes
            $rendered | Should -BeLike '*0.000 s*'
            $rendered | Should -Not -Match '\|\s*0\s*s\s*\|'
        }

        It 'escapes angle brackets so a generic fixture name survives GitHub' {
            # TListTest<System.Integer> is an ordinary Delphi generic fixture.
            # Unescaped, GitHub reads <System.Integer> as an unknown HTML tag
            # and drops it, so the name silently loses half of itself.
            $generic = @{
                Format = 'NUnit2'; Total = 1; Passed = 0; Failed = 1; Errors = 0; Ignored = 0; Executed = 1; DurationSeconds = 0.0
                Fixtures = @(@{ Name = 'TListTest<System.Integer>'; Total = 1; Passed = 0; Failed = 1; Errors = 0; Ignored = 0; Seconds = 0.0 })
                Tests    = @(@{ Fixture = 'TListTest<System.Integer>'; Name = 'Add'; Result = 'Failure'; Seconds = 0.0; Message = 'expected <1> got <2>'; StackTrace = '' })
            }
            $markdown = New-TestSummaryMarkdown -Title 'T' -Results $generic -Level 'detailed'
            $markdown | Should -BeLike '*TListTest&lt;System.Integer&gt;*'
            $markdown | Should -Not -BeLike '*TListTest<System.Integer>*'
        }

        It 'grows the code fence past any backticks in the message' {
            # A message containing its own fence closes the report's fence early
            # and everything after it renders as prose.
            $fenced = @{
                Format = 'NUnit2'; Total = 1; Passed = 0; Failed = 1; Errors = 0; Ignored = 0; Executed = 1; DurationSeconds = 0.0
                Fixtures = @()
                Tests    = @(@{ Fixture = 'TF'; Name = 'Fenced'; Result = 'Failure'; Seconds = 0.0
                                Message = "expected:`n``````pascal`nbegin end;`n``````"; StackTrace = '' })
            }
            $markdown = New-TestSummaryMarkdown -Title 'T' -Results $fenced -Level 'summary'
            $markdown | Should -BeLike '*````text*'
        }
    }

    Context 'the status-only report, for a run that produced nothing trustworthy' {

        It 'states <Status> as <Verdict> and carries the reason' -ForEach @(
            @{ Status = 'error';     Verdict = 'ERROR' }
            @{ Status = 'noresults'; Verdict = 'NO RESULTS' }
            @{ Status = 'notests';   Verdict = 'NO TESTS' }
        ) {
            $markdown = New-StatusOnlyMarkdown -Title 'Test Results' -Status $Status -Reason 'the reason it failed'
            $markdown | Should -BeLike "***$Verdict***"
            $markdown | Should -BeLike '*the reason it failed*'
            $markdown | Should -BeLike '*# Test Results*'
        }

        It 'carries no per-test detail' {
            $markdown = New-StatusOnlyMarkdown -Title 'T' -Status 'error' -Reason 'broken'
            $markdown | Should -Not -BeLike '*## Failures*'
            $markdown | Should -Not -BeLike '*Per-fixture*'
        }
    }

    Context 'compact' {

        BeforeAll {
            $script:Markdown = New-TestSummaryMarkdown -Title 'T' -Results $script:Failing -Level 'compact'
        }

        It 'omits the failure detail' {
            $script:Markdown | Should -Not -BeLike '*## Failures*'
            $script:Markdown | Should -Not -BeLike '*B_Fails*'
        }

        It 'omits the per-fixture rollup' {
            $script:Markdown | Should -Not -BeLike '*Per-fixture results*'
        }
    }

    Context 'summary' {

        BeforeAll {
            $script:Markdown = New-TestSummaryMarkdown -Title 'T' -Results $script:Failing -Level 'summary'
        }

        It 'lists every failed and errored test, and no passing one' {
            $script:Markdown | Should -BeLike '*## Failures (4)*'
            $script:Markdown | Should -BeLike '*### TAlphaTests.B_Fails*'
            $script:Markdown | Should -BeLike '*### TAlphaTests.C_Errors*'
            $script:Markdown | Should -BeLike '*### TBetaTests.E_Fails*'
            $script:Markdown | Should -Not -BeLike '*### TAlphaTests.A_Passes*'
        }

        It 'does not list an ignored test as a failure' {
            $script:Markdown | Should -Not -BeLike '*### TBetaTests.F_Ignored*'
        }

        It 'includes the assertion message' {
            $script:Markdown | Should -BeLike '*Expected <begin x end> but got <begin x>*'
        }

        It 'withholds the stack trace until the detailed level' {
            $script:Markdown | Should -Not -BeLike '*Test.Fake.Alpha.pas:142*'
        }

        It 'omits the per-fixture rollup' {
            $script:Markdown | Should -Not -BeLike '*Per-fixture results*'
        }
    }

    Context 'detailed' {

        BeforeAll {
            $script:Markdown = New-TestSummaryMarkdown -Title 'T' -Results $script:Failing -Level 'detailed'
        }

        It 'includes the stack trace in a collapsed block' {
            $script:Markdown | Should -BeLike '*<details><summary>Stack trace</summary>*'
            $script:Markdown | Should -BeLike '*Test.Fake.Alpha.pas:142*'
        }

        It 'includes the per-fixture rollup' {
            $script:Markdown | Should -BeLike '*<details><summary>Per-fixture results (2)</summary>*'
            $script:Markdown | Should -BeLike '*| TAlphaTests | 3 | 1 | 1 | 1 | 0 |*'
        }

        It 'lists the ignored tests with their reason' {
            $script:Markdown | Should -BeLike '*<details><summary>Ignored tests (1)</summary>*'
            $script:Markdown | Should -BeLike '*Not implemented yet*'
        }

        It 'carries a pipe in a test name through to the failure heading' {
            # A parameterised DUnitX case name can contain anything, including the
            # one character a Markdown TABLE cannot hold unescaped. A failure is
            # reported as a heading, where a pipe is ordinary text, so it has to
            # survive verbatim rather than arrive escaped.
            $script:Markdown | Should -BeLike '*### TBetaTests.G_Case.a|b*'
        }

        It 'escapes a pipe when the same name reaches a table cell' {
            # The per-fixture and ignored-test rollups are tables, so any name
            # placed in them goes through ConvertTo-MarkdownCell first.
            $piped = @{
                Format = 'NUnit2'
                Total = 1; Passed = 0; Failed = 0; Errors = 0; Ignored = 1; Executed = 0; DurationSeconds = 0.0
                Fixtures = @(@{ Name = 'TPipe|Fixture'; Total = 1; Passed = 0; Failed = 0; Errors = 0; Ignored = 1; Seconds = 0.0 })
                Tests    = @(@{ Fixture = 'TPipe|Fixture'; Name = 'A|B'; Result = 'Ignored'; Seconds = 0.0; Message = 'why|not'; StackTrace = '' })
            }
            $markdown = New-TestSummaryMarkdown -Title 'T' -Results $piped -Level 'detailed'
            $markdown | Should -BeLike '*| TPipe\|Fixture | 1 |*'
            $markdown | Should -BeLike '*| TPipe\|Fixture.A\|B | why\|not |*'
        }

        It 'omits the ignored and fixture blocks when there is nothing to report' {
            $markdown = New-TestSummaryMarkdown -Title 'T' -Results $script:Passing -Level 'detailed'
            $markdown | Should -Not -BeLike '*Ignored tests*'
            $markdown | Should -BeLike '*Per-fixture results (2)*'
        }
    }
}
