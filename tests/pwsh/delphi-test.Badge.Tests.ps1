# tests/pwsh/delphi-test.Badge.Tests.ps1
#
# Unit tests for badge message/colour selection, the SVG and endpoint-JSON
# renderers, the Shields.io URL builder, and the README badge rewriter.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Describe 'Get-BadgeMessage' {

    BeforeAll {
        . "$PSScriptRoot/TestHelpers.ps1"
        . (Get-ScriptUnderTestPath)

        function Get-ResultCount {
            param([int]$Passed = 0, [int]$Failed = 0, [int]$Errors = 0, [int]$Ignored = 0)
            return @{ Passed = $Passed; Failed = $Failed; Errors = $Errors; Ignored = $Ignored }
        }
    }

    It 'names only the counts that are non-zero' {
        Get-BadgeMessage -Status 'passing' -TreatIgnoredAsFailure $false -Counts (Get-ResultCount -Passed 293) | Should -Be '293 passed'
        Get-BadgeMessage -Status 'passing' -TreatIgnoredAsFailure $false -Counts (Get-ResultCount -Passed 291 -Ignored 2) | Should -Be '291 passed, 2 ignored'
        Get-BadgeMessage -Status 'failing' -TreatIgnoredAsFailure $false -Counts (Get-ResultCount -Passed 291 -Failed 2) | Should -Be '2 failed, 291 passed'
    }

    It 'distinguishes errors from failures' {
        Get-BadgeMessage -Status 'failing' -TreatIgnoredAsFailure $false -Counts (Get-ResultCount -Passed 290 -Failed 2 -Errors 1) |
            Should -Be '2 failed, 1 errored, 290 passed'
    }

    It 'leads with the bad news' {
        $message = Get-BadgeMessage -Status 'failing' -TreatIgnoredAsFailure $false -Counts (Get-ResultCount -Passed 290 -Failed 2 -Errors 1 -Ignored 3)
        $message | Should -BeLike '2 failed*'
    }

    It 'reports <Status> as <Expected> rather than a count' -ForEach @(
        @{ Status = 'error';     Expected = 'error' }
        @{ Status = 'noresults'; Expected = 'no results' }
    ) {
        # A run that could not be confirmed must never publish a green count.
        Get-BadgeMessage -Status $Status -TreatIgnoredAsFailure $false -Counts (Get-ResultCount -Passed 293) | Should -Be $Expected
    }

    It 'says so when there were no tests at all' {
        Get-BadgeMessage -Status 'notests' -TreatIgnoredAsFailure $false -Counts (Get-ResultCount) | Should -Be 'no tests'
    }

    It 'marks the ignored count as the failure under -FailOnIgnored' {
        # A red badge reading "6 passed, 1 ignored" explains nothing: the colour
        # and the message have to agree about what went wrong.
        $counts = Get-ResultCount -Passed 6 -Ignored 1
        Get-BadgeMessage -Status 'failing' -Counts $counts -TreatIgnoredAsFailure $true  | Should -Be '6 passed, 1 ignored (failed)'
        Get-BadgeMessage -Status 'passing' -Counts $counts -TreatIgnoredAsFailure $false | Should -Be '6 passed, 1 ignored'
    }
}

Describe 'Get-BadgeColor' {

    BeforeAll {
        . "$PSScriptRoot/TestHelpers.ps1"
        . (Get-ScriptUnderTestPath)
    }

    It 'is bright green only when nothing needs looking at' {
        $color = Get-BadgeColor -Status 'passing' -Counts @{ Ignored = 0 }
        $color.Name | Should -Be 'brightgreen'
        $color.Hex  | Should -Be '#4c1'
    }

    It 'is yellow when tests passed but some were skipped' {
        $color = Get-BadgeColor -Status 'passing' -Counts @{ Ignored = 2 }
        $color.Name | Should -Be 'yellow'
        $color.Hex  | Should -Be '#dfb317'
    }

    It 'is red for <Status>' -ForEach @(
        @{ Status = 'failing' }
        @{ Status = 'error' }
    ) {
        (Get-BadgeColor -Status $Status -Counts @{ Ignored = 0 }).Name | Should -Be 'red'
    }

    It 'is grey for an unconfirmed or empty run' {
        (Get-BadgeColor -Status 'notests'   -Counts @{ Ignored = 0 }).Name | Should -Be 'lightgrey'
        (Get-BadgeColor -Status 'noresults' -Counts @{ Ignored = 0 }).Name | Should -Be 'lightgrey'
    }
}

Describe 'Get-TextWidth' {

    BeforeAll {
        . "$PSScriptRoot/TestHelpers.ps1"
        . (Get-ScriptUnderTestPath)
    }

    It 'widens with the text' {
        (Get-TextWidth '293 passed') | Should -BeGreaterThan (Get-TextWidth '3 passed')
    }

    It 'charges less for narrow glyphs than wide ones' {
        # A flat per-character estimate clips 'WWWW' and over-pads 'llll'.
        (Get-TextWidth 'llll') | Should -BeLessThan (Get-TextWidth 'WWWW')
    }

    It 'returns zero for empty text' {
        Get-TextWidth '' | Should -Be 0
    }
}

Describe 'New-BadgeSvg' {

    BeforeAll {
        . "$PSScriptRoot/TestHelpers.ps1"
        . (Get-ScriptUnderTestPath)
        $script:Svg = New-BadgeSvg -BadgeLabel 'DUnitX' -Message '293 passed' -Color '#4c1'
    }

    It 'is well-formed XML' {
        { [xml]$script:Svg } | Should -Not -Throw
    }

    It 'carries the label and the message' {
        $script:Svg | Should -BeLike '*>DUnitX<*'
        $script:Svg | Should -BeLike '*>293 passed<*'
    }

    It 'uses the given colour for the right-hand segment' {
        $script:Svg | Should -BeLike '*fill="#4c1"*'
    }

    It 'pins the rendered text length so it cannot overflow its box' {
        # Width is an approximation; textLength makes the renderer honour it.
        $script:Svg | Should -BeLike '*textLength=*'
    }

    It 'sizes the badge to the text rather than a fixed width' {
        [int]([xml]$script:Svg).svg.width | Should -BeGreaterThan 100
    }

    It 'uses LF endings and a trailing newline regardless of this file' {
        # A here-string inherits the SOURCE file's line endings, so without
        # normalisation the badge bytes change when the script is renormalised.
        $script:Svg | Should -Not -BeLike "*`r`n*"
        $script:Svg | Should -BeLike "*`n"
    }

    It 'escapes XML metacharacters in the label and the message' {
        $svg = New-BadgeSvg -BadgeLabel 'a<b&c' -Message '1 "failed" <x>' -Color '#e05d44'
        $svg | Should -BeLike '*a&lt;b&amp;c*'
        { [xml]$svg } | Should -Not -Throw
    }

    It 'writes a number a non-English renderer can read' {
        # ToString() on a non-invariant culture yields "61,5", which is not a
        # valid SVG coordinate.
        $svg = New-BadgeSvg -BadgeLabel 'odd' -Message 'x' -Color '#4c1'
        $svg | Should -Not -Match 'x="\d+,\d+"'
        $svg | Should -Match 'x="\d+(\.\d+)?"'
    }
}

Describe 'New-BadgeJson' {

    BeforeAll {
        . "$PSScriptRoot/TestHelpers.ps1"
        . (Get-ScriptUnderTestPath)
    }

    It 'emits the Shields.io endpoint schema' {
        $endpoint = New-BadgeJson -BadgeLabel 'DUnitX' -Message '2 failed, 291 passed' -ColorName 'red' | ConvertFrom-Json
        $endpoint.schemaVersion | Should -Be 1
        $endpoint.label         | Should -Be 'DUnitX'
        $endpoint.message       | Should -Be '2 failed, 291 passed'
        $endpoint.color         | Should -Be 'red'
    }
}

Describe 'New-BadgeUrl' {

    BeforeAll {
        . "$PSScriptRoot/TestHelpers.ps1"
        . (Get-ScriptUnderTestPath)
    }

    It 'builds a Shields.io static badge URL' {
        New-BadgeUrl -BadgeLabel 'DUnitX' -Message '293 passed' -ColorName 'brightgreen' |
            Should -Be 'https://img.shields.io/badge/DUnitX-293%20passed-brightgreen'
    }

    It 'doubles a literal hyphen, which Shields.io reads as a separator' {
        $url = New-BadgeUrl -BadgeLabel 'DUnitX' -Message 'pre-release' -ColorName 'yellow'
        $url | Should -BeLike '*pre--release*'
    }

    It 'doubles a literal underscore for the same reason' {
        (New-BadgeUrl -BadgeLabel 'a_b' -Message 'x' -ColorName 'red') | Should -BeLike '*a__b*'
    }

    It 'encodes parentheses so they cannot end the Markdown link' {
        $url = New-BadgeUrl -BadgeLabel 'DUnitX' -Message '1 failed (flaky)' -ColorName 'red'
        $url | Should -Not -BeLike '*(*'
        $url | Should -Not -BeLike '*)*'
    }
}

Describe 'Update-ReadmeBadge' {

    BeforeAll {
        . "$PSScriptRoot/TestHelpers.ps1"
        . (Get-ScriptUnderTestPath)
        $script:WorkDir = Initialize-TestWorkDir

        function Write-ReadmeFixture {
            param([string]$Body, [switch]$WithBom)
            $path = Join-Path $script:WorkDir "readme-$([guid]::NewGuid().ToString('N')).md"
            [System.IO.File]::WriteAllText($path, $Body, [System.Text.UTF8Encoding]::new($WithBom.IsPresent))
            return $path
        }
    }

    AfterAll {
        if ($script:WorkDir) { Remove-Item -LiteralPath $script:WorkDir -Recurse -Force -ErrorAction SilentlyContinue }
        $env:DELPHI_TEST_HOME_OVERRIDE = $null
    }

    It 'repoints the badge whose alt text matches the label' {
        $path = Write-ReadmeFixture "# Title`n`n![DUnitX](https://img.shields.io/badge/DUnitX-old-red)`n"
        Update-ReadmeBadge -Path $path -BadgeLabel 'DUnitX' -Url 'https://example.test/new' | Should -Be 'updated'
        [System.IO.File]::ReadAllText($path) | Should -Match ([regex]::Escape('![DUnitX](https://example.test/new)'))
    }

    It 'leaves every other badge alone' {
        $path = Write-ReadmeFixture "![CI](https://ci.test/a)`n![DUnitX](https://old.test/b)`n![coverage](https://cov.test/c)`n"
        [void](Update-ReadmeBadge -Path $path -BadgeLabel 'DUnitX' -Url 'https://new.test/b')
        $content = [System.IO.File]::ReadAllText($path)
        $content | Should -Match ([regex]::Escape('![CI](https://ci.test/a)'))
        $content | Should -Match ([regex]::Escape('![coverage](https://cov.test/c)'))
        $content | Should -Match ([regex]::Escape('![DUnitX](https://new.test/b)'))
    }

    It 'reports unchanged when the URL already matches' {
        $path = Write-ReadmeFixture "![DUnitX](https://same.test/x)`n"
        Update-ReadmeBadge -Path $path -BadgeLabel 'DUnitX' -Url 'https://same.test/x' | Should -Be 'unchanged'
    }

    It 'preserves an enclosing link and the image title' {
        $path = Write-ReadmeFixture "[![DUnitX](https://old.test/b ""Tests"")](https://github.test/repo)`n"
        [void](Update-ReadmeBadge -Path $path -BadgeLabel 'DUnitX' -Url 'https://new.test/b')
        $content = [System.IO.File]::ReadAllText($path)
        $content | Should -Match ([regex]::Escape('[![DUnitX](https://new.test/b "Tests")](https://github.test/repo)'))
    }

    It 'preserves CRLF line endings' {
        $path = Write-ReadmeFixture "# T`r`n`r`n![DUnitX](https://old.test/b)`r`n"
        [void](Update-ReadmeBadge -Path $path -BadgeLabel 'DUnitX' -Url 'https://new.test/b')
        $bytes = [System.IO.File]::ReadAllBytes($path)
        $text  = [System.Text.Encoding]::UTF8.GetString($bytes)
        ($text -split "`r`n").Count | Should -BeGreaterThan 1
        $text | Should -Not -Match "(?<!`r)`n"
    }

    It 'preserves a byte-order mark, and adds none when there was none' {
        $withBom    = Write-ReadmeFixture "![DUnitX](https://old.test/b)`n" -WithBom
        $withoutBom = Write-ReadmeFixture "![DUnitX](https://old.test/b)`n"
        [void](Update-ReadmeBadge -Path $withBom    -BadgeLabel 'DUnitX' -Url 'https://new.test/b')
        [void](Update-ReadmeBadge -Path $withoutBom -BadgeLabel 'DUnitX' -Url 'https://new.test/b')
        [System.IO.File]::ReadAllBytes($withBom)[0..2]    | Should -Be @(239, 187, 191)
        [System.IO.File]::ReadAllBytes($withoutBom)[0..2] | Should -Not -Be @(239, 187, 191)
    }

    It 'refuses to guess when the badge appears more than once' {
        $path = Write-ReadmeFixture "![DUnitX](https://a.test/1)`n![DUnitX](https://b.test/2)`n"
        $message = Update-ReadmeBadge -Path $path -BadgeLabel 'DUnitX' -Url 'https://new.test/b'
        $message | Should -BeLike '*Found 2 badges*'
        [System.IO.File]::ReadAllText($path) | Should -Match ([regex]::Escape('https://a.test/1')) -Because 'nothing should be rewritten when the target is ambiguous'
    }

    It 'explains how to add the badge when it is absent' {
        $path = Write-ReadmeFixture "# No badge here`n"
        $message = Update-ReadmeBadge -Path $path -BadgeLabel 'DUnitX' -Url 'https://new.test/b'
        $message | Should -Match ([regex]::Escape('![DUnitX](https://new.test/b)'))
    }

    It 'reports a missing README rather than creating one' {
        $path = Join-Path $script:WorkDir 'absent.md'
        Update-ReadmeBadge -Path $path -BadgeLabel 'DUnitX' -Url 'https://new.test/b' | Should -BeLike '*not found*'
        Test-Path -LiteralPath $path | Should -BeFalse
    }
}

Describe 'Write-TextFile' {

    BeforeAll {
        . "$PSScriptRoot/TestHelpers.ps1"
        . (Get-ScriptUnderTestPath)
        $script:WorkDir = Initialize-TestWorkDir
    }

    AfterAll {
        if ($script:WorkDir) { Remove-Item -LiteralPath $script:WorkDir -Recurse -Force -ErrorAction SilentlyContinue }
        $env:DELPHI_TEST_HOME_OVERRIDE = $null
    }

    It 'creates missing parent directories' {
        $path = Join-Path $script:WorkDir 'a/b/c/badge.svg'
        Write-TextFile -Path $path -Content 'x' | Should -BeTrue
        Test-Path -LiteralPath $path -PathType Leaf | Should -BeTrue
    }

    It 'writes UTF-8 with no byte-order mark' {
        # A BOM ahead of <svg> breaks strict consumers, and Set-Content
        # -Encoding UTF8 emits one on Windows PowerShell 5.1.
        $path = Join-Path $script:WorkDir 'nobom.svg'
        [void](Write-TextFile -Path $path -Content '<svg/>')
        [System.IO.File]::ReadAllBytes($path)[0..2] | Should -Not -Be @(239, 187, 191)
    }

    It 'skips an unchanged write so a committed artifact is not churned' {
        $path = Join-Path $script:WorkDir 'idempotent.svg'
        Write-TextFile -Path $path -Content 'same' | Should -BeTrue
        $firstWrite = [System.IO.File]::GetLastWriteTimeUtc($path)
        Write-TextFile -Path $path -Content 'same'  | Should -BeFalse
        [System.IO.File]::GetLastWriteTimeUtc($path) | Should -Be $firstWrite
        Write-TextFile -Path $path -Content 'other' | Should -BeTrue
    }

    It 'treats a case difference as a change' {
        $path = Join-Path $script:WorkDir 'case.svg'
        [void](Write-TextFile -Path $path -Content 'Passed')
        Write-TextFile -Path $path -Content 'passed' | Should -BeTrue
    }
}
