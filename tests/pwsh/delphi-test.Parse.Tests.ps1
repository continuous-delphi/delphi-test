# tests/pwsh/delphi-test.Parse.Tests.ps1
#
# Unit tests for Read-DUnitXResultFile and its helpers, exercised by
# dot-sourcing delphi-test.ps1 (its dot-source guard skips the main block).

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Describe 'Read-DUnitXResultFile' {

    BeforeAll {
        . "$PSScriptRoot/TestHelpers.ps1"
        . (Get-ScriptUnderTestPath)

        function Get-SharedNameResultXml {
            # Two fixtures with the SAME class name under different namespaces,
            # each with its own recorded suite time.
            return @'
<?xml version="1.0" encoding="UTF-8" standalone="yes" ?>
<test-results name="x" total="2" errors="0" failures="0" ignored="0" not-run="0" date="2026-12-27" time="10:00:00">
  <test-suite type="Assembly" name="x" time="10:00:00">
    <results>
      <test-suite type="Namespace" name="UnitA" time="0.001"><results>
        <test-suite type="Fixture" name="TSharedTests" time="0.001"><results>
          <test-case name="One" result="Success" time="0.000" />
        </results></test-suite>
      </results></test-suite>
      <test-suite type="Namespace" name="UnitB" time="0.002"><results>
        <test-suite type="Fixture" name="TSharedTests" time="0.002"><results>
          <test-case name="Two" result="Success" time="0.000" />
        </results></test-suite>
      </results></test-suite>
    </results>
  </test-suite>
</test-results>
'@
        }
    }

    Context 'a passing run' {

        BeforeAll {
            $script:Fixture = Get-FixturePath 'all-passing.xml'
            $script:Result  = Read-DUnitXResultFile -Path $script:Fixture
        }

        It 'reads the real DUnitX byte-order mark without choking' {
            # Every DUnitX result file starts with a UTF-8 BOM. If this fixture
            # ever loses it the encoding coverage disappears silently, so the
            # BOM itself is asserted rather than assumed.
            $bytes = [System.IO.File]::ReadAllBytes($script:Fixture)
            $bytes[0..2] | Should -Be @(239, 187, 191)
        }

        It 'counts every test case' {
            $script:Result.Total | Should -Be 4
        }

        It 'counts the passes' {
            $script:Result.Passed | Should -Be 4
        }

        It 'reports no failures, errors or ignores' {
            $script:Result.Failed  | Should -Be 0
            $script:Result.Errors  | Should -Be 0
            $script:Result.Ignored | Should -Be 0
        }

        It 'agrees with the file header' {
            $script:Result.HeaderMismatch | Should -BeFalse
            $script:Result.HeaderTotal    | Should -Be 4
        }

        It 'groups the tests by fixture' {
            $script:Result.Fixtures.Count | Should -Be 2
            @($script:Result.Fixtures | ForEach-Object { $_.Name }) | Should -Be @('TAlphaTests', 'TBetaTests')
        }

        It 'attributes each test to its fixture, not to the enclosing namespace' {
            # DUnitX puts the bare test name on <test-case> and the class name on
            # the enclosing <test-suite type="Fixture">, so the association is
            # rebuilt by walking up the tree.
            $alpha = @($script:Result.Tests | Where-Object { $_.Fixture -eq 'TAlphaTests' })
            $alpha.Count | Should -Be 3
            @($alpha | ForEach-Object { $_.Name }) | Should -Be @('A_One', 'A_Two', 'A_Three')
        }

        It 'takes fixture durations from the suite nodes rather than summing test cases' {
            # Per-test times are formatted to 3 decimals, so a suite of fast
            # tests is a column of 0.000 and sums to zero. The suite nodes carry
            # the real measurement (0.020 + 0.005).
            @($script:Result.Fixtures | ForEach-Object { $_.Seconds }) | Should -Be @(0.020, 0.005)
            $script:Result.DurationSeconds | Should -Be 0.025
        }

        It 'does not mistake the assembly time-of-day for a duration' {
            # The assembly <test-suite> records time="09:15:22". Parsed as a
            # number that is 0, and treated as seconds it would be nine hours.
            $script:Result.DurationSeconds | Should -BeLessThan 1
            $script:Result.DurationSeconds | Should -BeGreaterThan 0
        }
    }

    Context 'a run with failures, errors and ignored tests' {

        BeforeAll {
            $script:Result = Read-DUnitXResultFile -Path (Get-FixturePath 'with-failures.xml')
        }

        It 'counts each result type separately' {
            $script:Result.Total   | Should -Be 7
            $script:Result.Passed  | Should -Be 2
            $script:Result.Failed  | Should -Be 3
            $script:Result.Errors  | Should -Be 1
            $script:Result.Ignored | Should -Be 1
        }

        It 'excludes ignored tests from the executed count' {
            $script:Result.Executed | Should -Be 6
        }

        It 'reconciles with a header whose total excludes the ignored tests' {
            # DUnitX writes total as TestCount - IgnoredCount, so the node count
            # has to be checked against total + ignored, not against total.
            $script:Result.HeaderTotal   | Should -Be 6
            $script:Result.HeaderIgnored | Should -Be 1
            $script:Result.ExpectedNodes | Should -Be 7
            $script:Result.HeaderMismatch | Should -BeFalse
        }

        It 'captures the failure message and stack trace' {
            $failure = @($script:Result.Tests | Where-Object { $_.Name -eq 'B_Fails' })[0]
            $failure.Result     | Should -Be 'Failure'
            $failure.Message    | Should -Be 'Expected <begin x end> but got <begin x>'
            $failure.StackTrace | Should -Be 'Test.Fake.Alpha.pas:142'
        }

        It 'captures an Error result as an error, not a failure' {
            $errored = @($script:Result.Tests | Where-Object { $_.Name -eq 'C_Errors' })[0]
            $errored.Result  | Should -Be 'Error'
            $errored.Message | Should -BeLike 'EAccessViolation*'
        }

        It 'captures the reason an ignored test was skipped' {
            $ignored = @($script:Result.Tests | Where-Object { $_.Result -eq 'Ignored' })[0]
            $ignored.Name    | Should -Be 'F_Ignored'
            $ignored.Message | Should -Be 'Not implemented yet'
        }

        It 'rolls the counts up per fixture' {
            $beta = @($script:Result.Fixtures | Where-Object { $_.Name -eq 'TBetaTests' })[0]
            $beta.Total   | Should -Be 4
            $beta.Passed  | Should -Be 1
            $beta.Failed  | Should -Be 2
            $beta.Ignored | Should -Be 1
        }
    }

    Context 'a locale that writes a comma decimal separator' {

        It 'parses time="0,020" as twenty milliseconds' {
            # Delphi's Format('%.3f') honours the machine FormatSettings, so this
            # is ordinary output outside en-US -- not a corrupt file.
            $result = Read-DUnitXResultFile -Path (Get-FixturePath 'comma-decimal.xml')
            $result.Total           | Should -Be 4
            $result.DurationSeconds | Should -Be 0.025
        }
    }

    Context 'files that must not be read as a clean pass' {

        It 'returns zero tests for an empty suite rather than inventing them' {
            $result = Read-DUnitXResultFile -Path (Get-FixturePath 'empty-suite.xml')
            $result.Total  | Should -Be 0
            $result.Passed | Should -Be 0
        }

        It 'flags a truncated file whose header outruns its test cases' {
            $result = Read-DUnitXResultFile -Path (Get-FixturePath 'truncated.xml')
            $result.Total          | Should -Be 3
            $result.ExpectedNodes  | Should -Be 12
            $result.HeaderMismatch | Should -BeTrue
        }

        It 'throws on well-formed XML from a runner DUnitX is not' {
            # xUnit.net <assemblies>. DUnitX writes test-results, test-run and
            # testsuites, so this is the wrong runner's output, not an empty run.
            { Read-DUnitXResultFile -Path (Get-FixturePath 'unsupported-root.xml') } |
                Should -Throw -ExpectedMessage '*assemblies*'
        }

        It 'names every format it does accept when it rejects one' {
            # A bare "unexpected root element" leaves the caller guessing which
            # logger to switch on.
            $message = ''
            try { Read-DUnitXResultFile -Path (Get-FixturePath 'unsupported-root.xml') }
            catch { $message = $_.Exception.Message }
            foreach ($expected in 'test-results', 'test-run', 'testsuites') {
                $message | Should -BeLike "*$expected*"
            }
        }
    }

    Context 'the JUnit logger' {

        BeforeAll {
            $script:JUnit = Read-DUnitXResultFile -Path (Get-FixturePath 'junit-with-failures.xml')
            $script:NUnit = Read-DUnitXResultFile -Path (Get-FixturePath 'with-failures.xml')
        }

        It 'identifies the format it read' {
            $script:JUnit.Format | Should -Be 'JUnit'
            $script:NUnit.Format | Should -Be 'NUnit2'
        }

        It 'reaches the same counts as the NUnit logger for the same run' {
            foreach ($key in 'Total', 'Passed', 'Failed', 'Errors', 'Ignored', 'Executed') {
                $script:JUnit[$key] | Should -Be $script:NUnit[$key] -Because "the $key count must not depend on which logger wrote the file"
            }
        }

        It 'reconciles against a header total that INCLUDES ignored tests' {
            # The JUnit logger writes RunResults.TestCount directly, unlike the
            # NUnit logger which subtracts the ignored count first. Reconciling
            # JUnit the NUnit way would report every file with a skipped test
            # as incomplete.
            $script:JUnit.HeaderTotal   | Should -Be 7
            $script:JUnit.ExpectedNodes | Should -Be 7
            $script:JUnit.HeaderMismatch | Should -BeFalse
            $script:NUnit.HeaderTotal   | Should -Be 6 -Because 'the NUnit total excludes the ignored test'
            $script:NUnit.ExpectedNodes | Should -Be 7
        }

        It 'takes the duration from the root, which is a real duration here' {
            $script:JUnit.DurationSeconds | Should -Be 0.042
        }

        It 'takes the fixture from testcase/@classname, not the namespace suite' {
            # A JUnit <testsuite> is named for the namespace, so grouping by the
            # suite name alone would collapse every fixture into one row.
            @($script:JUnit.Fixtures | ForEach-Object { $_.Name }) | Should -Be @('TAlphaTests', 'TBetaTests')
        }

        It 'qualifies the grouping key with the namespace from the parent suite' {
            # classname alone is the bare class, so two fixtures sharing a class
            # name in different units merged into one row. The namespace lives
            # only on the parent <testsuite>, which is why it has to be read.
            @($script:JUnit.Fixtures | ForEach-Object { $_.Key }) |
                Should -Be @('Test.Fake.TAlphaTests', 'Test.Fake.TBetaTests')
        }

        It 'splits an error message from its stack trace' {
            # <failure> repeats its message in the CDATA, but <error> puts the
            # message on the attribute and the STACK TRACE in the CDATA.
            $errored = @($script:JUnit.Tests | Where-Object { $_.Result -eq 'Error' })[0]
            $errored.Name       | Should -Be 'C_Errors'
            $errored.Message    | Should -Be 'EAccessViolation: Access violation at address 00401234'
            $errored.StackTrace | Should -Be 'Test.Fake.Alpha.pas:200'
        }

        It 'reads a failure message from the attribute' {
            $failure = @($script:JUnit.Tests | Where-Object { $_.Name -eq 'B_Fails' })[0]
            $failure.Result  | Should -Be 'Failure'
            $failure.Message | Should -Be 'Expected <begin x end> but got <begin x>'
        }

        It 'records a skipped test with no reason, because JUnit carries none' {
            $ignored = @($script:JUnit.Tests | Where-Object { $_.Result -eq 'Ignored' })[0]
            $ignored.Name    | Should -Be 'F_Ignored'
            $ignored.Message | Should -BeNullOrEmpty
        }
    }

    Context 'the NUnit 3 logger' {

        BeforeAll {
            $script:NUnit3 = Read-DUnitXResultFile -Path (Get-FixturePath 'nunit3-with-failures.xml')
            $script:NUnit2 = Read-DUnitXResultFile -Path (Get-FixturePath 'with-failures.xml')
        }

        It 'identifies the format it read' {
            $script:NUnit3.Format | Should -Be 'NUnit3'
        }

        It 'reaches the same counts as the NUnit 2 logger for the same run' {
            foreach ($key in 'Total', 'Passed', 'Failed', 'Errors', 'Ignored', 'Executed') {
                $script:NUnit3[$key] | Should -Be $script:NUnit2[$key] -Because "the $key count must not depend on which logger wrote the file"
            }
        }

        It 'translates the NUnit 3 result vocabulary' {
            # Passed/Failed/Skipped rather than Success/Failure/Ignored.
            @($script:NUnit3.Tests | Where-Object { $_.Name -eq 'A_Passes'  })[0].Result | Should -Be 'Success'
            @($script:NUnit3.Tests | Where-Object { $_.Name -eq 'B_Fails'   })[0].Result | Should -Be 'Failure'
            @($script:NUnit3.Tests | Where-Object { $_.Name -eq 'F_Ignored' })[0].Result | Should -Be 'Ignored'
        }

        It 'counts a Warning as an error, as DUnitX does' {
            # NUnit3SuiteResult treats warnings as not-passed, and there is no
            # NUnit 2 equivalent, so a Warning must not silently pass.
            @($script:NUnit3.Tests | Where-Object { $_.Name -eq 'C_Errors' })[0].Result | Should -Be 'Error'
            $script:NUnit3.Errors | Should -Be 1
        }

        It 'reconciles against a total that INCLUDES skipped tests' {
            $script:NUnit3.HeaderTotal    | Should -Be 7
            $script:NUnit3.ExpectedNodes  | Should -Be 7
            $script:NUnit3.HeaderMismatch | Should -BeFalse
            $script:NUnit2.HeaderTotal    | Should -Be 6 -Because 'the NUnit 2 total excludes the ignored test'
        }

        It 'reads durations from the duration attribute, not time' {
            $script:NUnit3.DurationSeconds | Should -Be 0.042
        }

        It 'takes the fixture from the test-case classname' {
            @($script:NUnit3.Fixtures | ForEach-Object { $_.Name }) | Should -Be @('TAlphaTests', 'TBetaTests')
            @($script:NUnit3.Fixtures | ForEach-Object { $_.Key })  | Should -Be @('Test.Fake.TAlphaTests', 'Test.Fake.TBetaTests')
        }

        It 'captures a failure message and stack trace' {
            $failure = @($script:NUnit3.Tests | Where-Object { $_.Name -eq 'B_Fails' })[0]
            $failure.Message    | Should -Be 'Expected <begin x end> but got <begin x>'
            $failure.StackTrace | Should -Be 'Test.Fake.Alpha.pas:142'
        }

        It 'captures the reason a test was skipped' {
            @($script:NUnit3.Tests | Where-Object { $_.Result -eq 'Ignored' })[0].Message | Should -Be 'Not implemented yet'
        }

        It 'distinguishes an error from a failure by the label, not the result' {
            # DUnitX writes BOTH as result="Failed"; only label="Error" marks the
            # error. Reading the result alone buckets every error as a failure,
            # so the same run reports a different split per logger. The fixture
            # used to write its error as result="Warning", which the parser also
            # maps to an error -- so this passed by coincidence against a shape
            # DUnitX does not emit.
            $errored = @($script:NUnit3.Tests | Where-Object { $_.Name -eq 'C_Errors' })[0]
            $errored.Result | Should -Be 'Error'
            @($script:NUnit3.Tests | Where-Object { $_.Name -eq 'B_Fails' })[0].Result |
                Should -Be 'Failure' -Because 'an unlabelled result="Failed" is an assertion failure'
        }
    }

    Context 'the NUnit 3 result and label combinations' {

        BeforeAll {
            $script:Labels = Read-DUnitXResultFile -Path (Get-FixturePath 'nunit3-labels.xml')
        }

        It 'maps <Test> to <Expected>' -ForEach @(
            @{ Test = 'Passes'; Expected = 'Success' }   # result="Passed"
            @{ Test = 'Skips';  Expected = 'Ignored' }   # result="Skipped" label="Ignored"
            @{ Test = 'Warns';  Expected = 'Error' }     # result="Warning"
            @{ Test = 'Errors'; Expected = 'Error' }     # result="Failed"  label="Error"
            @{ Test = 'Fails';  Expected = 'Failure' }   # result="Failed"
            @{ Test = 'Leaks';  Expected = 'Failure' }   # result="Failed" (MemoryLeak)
        ) {
            @($script:Labels.Tests | Where-Object { $_.Name -eq $Test })[0].Result | Should -Be $Expected
        }

        It 'counts the two error kinds together and the two failure kinds together' {
            $script:Labels.Total   | Should -Be 6
            $script:Labels.Passed  | Should -Be 1
            $script:Labels.Failed  | Should -Be 2 -Because 'an assertion failure and a memory leak'
            $script:Labels.Errors  | Should -Be 2 -Because 'a labelled Error and a Warning'
            $script:Labels.Ignored | Should -Be 1
        }

        It 'keeps a generic fixture name intact' {
            # classname is fully qualified and a Delphi generic carries dots
            # inside its type arguments, so splitting on the last dot truncated
            # MyUnit.TListTest<System.Integer> to "Integer>". The short name has
            # to come from the enclosing TestFixture suite instead.
            $script:Labels.Fixtures.Count  | Should -Be 1
            $script:Labels.Fixtures[0].Name | Should -Be 'TListTest<System.Integer>'
            $script:Labels.Fixtures[0].Key  | Should -Be 'MyUnit.TListTest<System.Integer>'
        }
    }

    Context 'fixtures that share a class name' {

        It 'keeps two same-named fixtures in different units apart' {
            # NUnit 2 puts only the class name on the fixture suite, so grouping
            # on that alone merged them into one row and halved the fixture count.
            $path = Join-Path ([System.IO.Path]::GetTempPath()) "shared-$([guid]::NewGuid().ToString('N')).xml"
            try {
                [System.IO.File]::WriteAllText($path, (Get-SharedNameResultXml))
                $result = Read-DUnitXResultFile -Path $path
                $result.Fixtures.Count | Should -Be 2
                @($result.Fixtures | ForEach-Object { $_.Key }) | Should -Be @('UnitA.TSharedTests', 'UnitB.TSharedTests')
                # The short name is ambiguous here, so the qualified key is shown.
                @($result.Fixtures | ForEach-Object { $_.Name }) | Should -Be @('UnitA.TSharedTests', 'UnitB.TSharedTests')
                $result.DurationSeconds | Should -Be 0.003 -Because 'each fixture keeps its own recorded suite time'
            }
            finally { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }
        }
    }
}

Describe 'ConvertTo-InvariantNumber' {

    BeforeAll {
        . "$PSScriptRoot/TestHelpers.ps1"
        . (Get-ScriptUnderTestPath)
    }

    It 'parses [<Value>] as <Expected>' -ForEach @(
        @{ Value = '0.000';  Expected = 0.0 }
        @{ Value = '0.217';  Expected = 0.217 }
        @{ Value = '0,217';  Expected = 0.217 }
        @{ Value = '12.5';   Expected = 12.5 }
        @{ Value = '';       Expected = 0.0 }
        @{ Value = '09:15:22'; Expected = 0.0 }
    ) {
        ConvertTo-InvariantNumber $Value | Should -Be $Expected
    }
}

Describe 'Get-XmlArgumentPath' {

    BeforeAll {
        . "$PSScriptRoot/TestHelpers.ps1"
        . (Get-ScriptUnderTestPath)
    }

    # -Arguments is a raw command line, not an array: under `pwsh -File` an
    # array whose elements start with '-' is read as parameter names.
    It 'finds the path in [<CliArgs>]' -ForEach @(
        @{ CliArgs = '-b -xml:out/results.xml';            Expected = 'out/results.xml' }
        @{ CliArgs = '--xmlfile:out/results.xml';          Expected = 'out/results.xml' }
        @{ CliArgs = '-xml="out/with space.xml" -b';       Expected = 'out/with space.xml' }
        @{ CliArgs = '-xml:C:\out\results.xml';            Expected = 'C:\out\results.xml' }
        @{ CliArgs = '"-xml:out/with space.xml" -b';       Expected = 'out/with space.xml' }
        @{ CliArgs = '-b "--xmlfile:C:\a b\r.xml"';        Expected = 'C:\a b\r.xml' }
        @{ CliArgs = '-b -cm:Quiet';                       Expected = $null }
        @{ CliArgs = '';                                   Expected = $null }
        @{ CliArgs = '--noxml:nope.xml';                   Expected = $null }
    ) {
        Get-XmlArgumentPath $CliArgs | Should -Be $Expected
    }
}

Describe 'ConvertTo-MarkdownCell' {

    BeforeAll {
        . "$PSScriptRoot/TestHelpers.ps1"
        . (Get-ScriptUnderTestPath)
    }

    It 'escapes a pipe so it cannot split a table cell' {
        ConvertTo-MarkdownCell 'G_Case.a|b' | Should -Be 'G_Case.a\|b'
    }

    It 'flattens newlines so a message stays on one row' {
        ConvertTo-MarkdownCell "line one`r`nline two" | Should -Be 'line one line two'
    }
}
