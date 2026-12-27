#requires -Version 5.1
# -----------------------------------------------------------------------------
# delphi-test
#
# Runs a DUnitX test executable, reports the counts from its XML results, and
# publishes them as a README badge and a Markdown report. Can also read a
# results file that already exists.
#
# Part of Continuous-Delphi: Focused on strengthening Delphi's continued success
# https://github.com/continuous-delphi
#
# Project repository:
# https://github.com/continuous-delphi/delphi-test
#
# Also included in the Continuous-Delphi PowerShell CI module:
# https://github.com/continuous-delphi/delphi-powershell-ci
#
# Copyright (c) 2026 Darian Miller
# Licensed under the MIT License.
# https://opensource.org/licenses/MIT
# SPDX-License-Identifier: MIT
# -----------------------------------------------------------------------------

<#
.SYNOPSIS
Runs DUnitX tests, counts the results, and publishes a badge and a report.

.DESCRIPTION
Reads DUnitX XML results (the NUnit 2 or JUnit logger), reports the counts, and
fails when any test failed.

Two input modes:
  -Execute      run the test executable, then read the results it wrote.
                Results default to dunitx-results.xml beside the executable;
                -ResultsFile overrides that location.
  -ResultsFile  read a results file that already exists, running nothing.

Outputs, all optional and combinable:
  -Badge        write a badge file: .svg (self-contained) or .json
                (Shields.io endpoint format)
  -Readme       update a Shields.io static badge in a Markdown file. The badge
                is found by its image alt text, which must equal -BadgeLabel:
                ![DUnitX](anything)
  -Summary      write a Markdown report at -SummaryLevel compact, summary, or
                detailed
  -OutputFile   write the structured JSON result for delphi-powershell-ci

The outcome is taken from the PARSED results, not from the process exit code. A
test executable that rejects its command line, or crashes before its logger
flushes, can exit 0 having run nothing -- which is byte-identical to a clean
pass if only the exit code is checked. The badge therefore never stays green on
a run that could not be confirmed: a crash, a timeout, a stale or unreadable
results file, a results file whose header does not reconcile with its contents,
or a non-zero exit code with no recorded failure all publish "error"; a missing
results file publishes "no results".

Exit codes:
  0  success (tests passed, or -AllowFailure was given)
  1  unexpected error
  2  invalid arguments
  3  test executable not found
  4  no usable test results
  5  one or more tests failed
  6  no tests were executed
  7  README badge not found, or found more than once

.EXAMPLE
./delphi-test.ps1 -Execute test\Win64\Release\MyApp.Tests.exe -Badge assets/tests-badge.svg

.EXAMPLE
pwsh -File delphi-test.ps1 -Execute MyApp.Tests.exe "-Arguments:--hidebanner --consolemode:Quiet"

Under -File, PowerShell reads a value that starts with '-' as a parameter name.
Join it to -Arguments with a colon, as shown, or pass it through the
DELPHI_TEST_ARGS environment variable.

.EXAMPLE
./delphi-test.ps1 -ResultsFile dunitx-results.xml -Readme README.md

.EXAMPLE
./delphi-test.ps1 -ResultsFile win64.xml -Summary docs/test-summary.md -SummaryLevel detailed

.EXAMPLE
./delphi-test.ps1 -Version -Format json
#>

[CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = 'Main')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '',
  Justification='Write-Host is intentional: standalone CLI tool streams status to the console host.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'OutputLevel',
  Justification='Consumed by Write-Detail/Write-Summary/Write-Section helper functions via script scope.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
  Justification='New-Badge*/New-TestSummaryMarkdown build strings; Update-ReadmeBadge and the file writes are gated by the script-level -WhatIf, which is where the user-facing decision belongs.')]
param(
    [Parameter(ParameterSetName = 'Version', Mandatory)]
    [switch]$Version,

    [Parameter(ParameterSetName = 'Version')]
    [ValidateSet('text', 'json')]
    [string]$Format = 'text',

    # Path to the DUnitX test executable. Omit it to report on an existing
    # -ResultsFile without running anything.
    [Parameter(ParameterSetName = 'Main', Position = 0)]
    [string]$Execute,

    # XML results file. With -Execute this is where DUnitX is told to write it
    # (default: dunitx-results.xml beside the executable, which is DUnitX's own
    # default). Without -Execute it is the existing file to read.
    [Parameter(ParameterSetName = 'Main')]
    [string]$ResultsFile,

    # Raw command line passed to the test executable, exactly as typed -- NOT an
    # array. Under `pwsh -File` an array value whose elements start with '-' is
    # read as parameter names, so this is a single string, matching the
    # DELPHI_COVERAGE_ARGS convention already used by delphi-powershell-ci. Can
    # also be supplied through the DELPHI_TEST_ARGS environment variable.
    [Parameter(ParameterSetName = 'Main')]
    [string]$Arguments = '',

    # Maximum seconds the test executable may run before it is killed.
    [Parameter(ParameterSetName = 'Main')]
    [ValidateRange(1, 2147483)]
    [int]$TimeoutSeconds = 300,

    # Badge output path. The extension selects the format: .svg writes a
    # self-contained badge, .json a Shields.io endpoint document.
    [Parameter(ParameterSetName = 'Main')]
    [string]$Badge,

    # Markdown file holding a Shields.io static badge to repoint. The badge is
    # located by image alt text equal to -BadgeLabel.
    [Parameter(ParameterSetName = 'Main')]
    [string]$Readme,

    [Parameter(ParameterSetName = 'Main')]
    [ValidateNotNullOrEmpty()]
    [string]$BadgeLabel = 'DUnitX',

    # Markdown report output path.
    [Parameter(ParameterSetName = 'Main')]
    [string]$Summary,

    # How much the Markdown report contains:
    #   compact   totals table only
    #   summary   totals table + failed tests
    #   detailed  totals table + failed tests + per-fixture rollup + ignored tests
    [Parameter(ParameterSetName = 'Main')]
    [ValidateSet('compact', 'summary', 'detailed')]
    [string]$SummaryLevel = 'detailed',

    # Heading for the Markdown report. Defaults to the executable or results file name.
    [Parameter(ParameterSetName = 'Main')]
    [string]$SummaryTitle,

    # Treat ignored tests as failures.
    [Parameter(ParameterSetName = 'Main')]
    [switch]$FailOnIgnored,

    # Exit 0 when tests failed, once the badge and report are published. Only
    # covers RECORDED test failures: a crash, a timeout, or missing results
    # still exits non-zero.
    [Parameter(ParameterSetName = 'Main')]
    [switch]$AllowFailure,

    [Parameter(ParameterSetName = 'Main')]
    [string]$RootPath,

    [Parameter(ParameterSetName = 'Main')]
    [ValidateSet('detailed', 'summary', 'quiet')]
    [string]$OutputLevel = 'detailed',

    [Parameter(ParameterSetName = 'Main')]
    [switch]$Json,

    [Parameter(ParameterSetName = 'Main')]
    [switch]$ShowConfig,

    [Parameter(ParameterSetName = 'Main')]
    [string]$ConfigFile,

    # Structured JSON result file for delphi-powershell-ci to read back.
    [Parameter(ParameterSetName = 'Main')]
    [string]$OutputFile
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Exit code constants
$ExitSuccess            = 0
$ExitUnexpectedError    = 1
$ExitInvalidArguments   = 2
$ExitExecutableNotFound = 3
$ExitNoUsableResults    = 4
$ExitTestsFailed        = 5
$ExitNoTestsExecuted    = 6
$ExitReadmeBadge        = 7

$script:ToolVersion = '0.1.0'
$script:ToolName    = 'delphi-test'

# DUnitX's own default when no -xml: argument is given (see
# TDUnitXXMLNUnitFileLogger.Create in DUnitX.Loggers.XML.NUnit.pas).
$script:DefaultResultsFileName = 'dunitx-results.xml'

# =============================================================================
# Version info
# =============================================================================

if ($Version) {
    $info = @{
        ok      = $true
        command = 'version'
        tool    = @{
            name    = $script:ToolName
            version = $script:ToolVersion
        }
    }
    if ($Format -eq 'json') {
        Write-Output ($info | ConvertTo-Json -Depth 5 -Compress)
    }
    else {
        Write-Output "$($script:ToolName) $($script:ToolVersion)"
    }
    exit $ExitSuccess
}

# =============================================================================
# Output helpers
# =============================================================================

$script:SuppressOutput = $Json.IsPresent

function Write-Detail([string]$Message) {
    if ($script:SuppressOutput) { return }
    if ($OutputLevel -eq 'detailed') {
        Write-Host $Message
    }
}

function Write-Summary([string]$Message) {
    if ($script:SuppressOutput) { return }
    if ($OutputLevel -in 'detailed', 'summary') {
        Write-Host $Message
    }
}

function Write-Section([string]$Message) {
    if ($script:SuppressOutput) { return }
    if ($OutputLevel -eq 'detailed') {
        Write-Host ""
        Write-Host $Message -ForegroundColor Cyan
    }
}

function Write-SummarySection([string]$Message) {
    if ($script:SuppressOutput) { return }
    if ($OutputLevel -in 'detailed', 'summary') {
        Write-Host ""
        Write-Host $Message -ForegroundColor Cyan
    }
}

# =============================================================================
# Utility helpers
# =============================================================================

function Format-Duration([double]$Milliseconds) {
    if ($Milliseconds -lt 1000) { return "$([math]::Round($Milliseconds, 0)) ms" }
    return "$([math]::Round($Milliseconds / 1000, 1)) s"
}

function Resolve-ToolRoot([string]$Path) {
    if ([string]::IsNullOrEmpty($Path)) {
        return (Get-Location -PSProvider FileSystem).ProviderPath
    }
    $resolved = Resolve-Path -LiteralPath $Path -ErrorAction SilentlyContinue
    if ($null -eq $resolved) {
        Write-Error "Root path does not exist: $Path" -ErrorAction Continue
        exit $ExitInvalidArguments
    }
    return $resolved.ProviderPath
}

function Resolve-FullPath([string]$Path) {
    <#
    .SYNOPSIS
        Resolves a path against the PowerShell location.

    .DESCRIPTION
        The .NET file APIs resolve a relative path against the PROCESS working
        directory, which PowerShell does not keep in step with the session's
        location. Every path that crosses into .NET, or onto the test
        executable's command line, goes through here first so a relative path
        means the same thing to all of them.
    #>
    if ([string]::IsNullOrEmpty($Path)) { return $Path }
    return $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
}

function Write-TextFile {
    <#
    .SYNOPSIS
        Writes UTF-8 text without a BOM, only when the content changed.
        Returns $true when the file was written.

    .DESCRIPTION
        Set-Content -Encoding UTF8 emits a BOM on Windows PowerShell 5.1 and
        none on PowerShell 7+, so the encoding is pinned here rather than left
        to the host. Skipping an unchanged write keeps a committed badge or
        report from showing up as a diff on every CI run.
    #>
    param([string]$Path, [string]$Content)

    $encoding = [System.Text.UTF8Encoding]::new($false)
    if ([System.IO.File]::Exists($Path) -and
        [System.IO.File]::ReadAllText($Path, $encoding) -ceq $Content) {
        return $false
    }
    $parentDir = [System.IO.Path]::GetDirectoryName($Path)
    if (-not [string]::IsNullOrEmpty($parentDir)) {
        [void][System.IO.Directory]::CreateDirectory($parentDir)
    }
    [System.IO.File]::WriteAllText($Path, $Content, $encoding)
    return $true
}

function ConvertTo-InvariantNumber([string]$Value) {
    <#
    .SYNOPSIS
        Parses a DUnitX time attribute into seconds.

    .DESCRIPTION
        DUnitX formats durations with Delphi's Format('%.3f'), which uses the
        machine's FormatSettings -- so a run on a locale with a comma decimal
        separator writes time="0,217". Invariant parsing is tried first, then
        the comma form, so the same XML reads the same wherever it is parsed.
    #>
    if ([string]::IsNullOrWhiteSpace($Value)) { return 0.0 }
    $parsed    = 0.0
    $styles    = [System.Globalization.NumberStyles]::Float
    $invariant = [System.Globalization.CultureInfo]::InvariantCulture
    if ([double]::TryParse($Value, $styles, $invariant, [ref]$parsed)) { return $parsed }
    if ([double]::TryParse(($Value -replace ',', '.'), $styles, $invariant, [ref]$parsed)) { return $parsed }
    return 0.0
}

function ConvertTo-MarkdownCell([string]$Value) {
    if ([string]::IsNullOrEmpty($Value)) { return '' }
    return ($Value -replace '\|', '\|') -replace '[\r\n]+', ' '
}

# =============================================================================
# Configuration
# =============================================================================

function Get-ConfigValue([object]$Config, [string]$Key) {
    if ($null -eq $Config) { return $null }
    $props = $Config.PSObject.Properties
    if ($null -eq $props) { return $null }
    $match = $props.Match($Key)
    if ($match.Count -gt 0) {
        return $match[0].Value
    }
    return $null
}

function Read-ConfigFile([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    try {
        $raw = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
        return ($raw | ConvertFrom-Json)
    }
    catch {
        Write-Warning "Failed to parse config file: $Path -- $_"
        return $null
    }
}

function Merge-ToolConfig([object]$Base, [object]$Layer) {
    if ($null -eq $Layer) { return $Base }
    if ($null -eq $Base)  { return $Layer }

    # Deep-copy base properties into a fresh object
    $merged = [PSCustomObject]@{}
    foreach ($p in $Base.PSObject.Properties) {
        $merged | Add-Member -MemberType NoteProperty -Name $p.Name -Value $p.Value
    }

    foreach ($prop in $Layer.PSObject.Properties) {
        $key   = $prop.Name
        $value = $prop.Value

        if ($value -is [System.Array]) {
            # Arrays: append + deduplicate
            $existing = Get-ConfigValue $merged $key
            if ($null -ne $existing -and $existing -is [System.Array]) {
                $combined = [System.Collections.Generic.List[string]]::new()
                $seen     = [System.Collections.Generic.HashSet[string]]::new(
                    [StringComparer]::OrdinalIgnoreCase)
                foreach ($item in $existing) {
                    if ($seen.Add($item)) { $combined.Add($item) }
                }
                foreach ($item in $value) {
                    if ($seen.Add($item)) { $combined.Add($item) }
                }
                $merged | Add-Member -MemberType NoteProperty -Name $key -Value $combined.ToArray() -Force
            }
            else {
                $merged | Add-Member -MemberType NoteProperty -Name $key -Value $value -Force
            }
        }
        else {
            # Scalars: last writer wins
            $merged | Add-Member -MemberType NoteProperty -Name $key -Value $value -Force
        }
    }

    return $merged
}

function Resolve-EffectiveConfig([string]$Root, [string]$ExplicitConfigFile) {
    # Start with empty config
    $config = [PSCustomObject]@{}

    # Layer 1: $HOME/delphi-test.json
    $homeDir = if ($env:DELPHI_TEST_HOME_OVERRIDE) {
        $env:DELPHI_TEST_HOME_OVERRIDE
    } else {
        $HOME
    }
    $homeConfig = Read-ConfigFile (Join-Path $homeDir 'delphi-test.json')
    $config = Merge-ToolConfig $config $homeConfig

    # Layer 2: upward traversal (if searchParentFolders enabled)
    $searchParents = Get-ConfigValue $config 'searchParentFolders'
    # Check project-level config first to see if traversal is enabled
    $projectConfig = Read-ConfigFile (Join-Path $Root 'delphi-test.json')
    $localConfig   = Read-ConfigFile (Join-Path $Root 'delphi-test.local.json')
    if ($null -eq $searchParents) {
        $searchParents = Get-ConfigValue $projectConfig 'searchParentFolders'
    }
    if ($null -eq $searchParents) {
        $searchParents = Get-ConfigValue $localConfig 'searchParentFolders'
    }

    if ($searchParents -eq $true) {
        $parentConfigs = [System.Collections.Generic.List[object]]::new()
        $current = [System.IO.Directory]::GetParent($Root)
        while ($null -ne $current) {
            $parentFile = Join-Path $current.FullName 'delphi-test.json'
            $parentCfg  = Read-ConfigFile $parentFile
            if ($null -ne $parentCfg) {
                $parentConfigs.Add($parentCfg)
                $stop = Get-ConfigValue $parentCfg 'searchParentFolders'
                if ($stop -eq $false) { break }
            }
            $current = $current.Parent
        }
        # Apply from outermost to innermost (innermost wins)
        $parentConfigs.Reverse()
        foreach ($pc in $parentConfigs) {
            $config = Merge-ToolConfig $config $pc
        }
    }

    # Layer 3: project-level config
    $config = Merge-ToolConfig $config $projectConfig

    # Layer 4: local override config
    $config = Merge-ToolConfig $config $localConfig

    # Layer 5: explicit -ConfigFile
    if (-not [string]::IsNullOrEmpty($ExplicitConfigFile)) {
        $explicitCfg = Read-ConfigFile $ExplicitConfigFile
        if ($null -eq $explicitCfg) {
            Write-Error "Config file not found or invalid: $ExplicitConfigFile" -ErrorAction Continue
            exit $ExitInvalidArguments
        }
        $config = Merge-ToolConfig $config $explicitCfg
    }

    return $config
}

# =============================================================================
# Test executable invocation
# =============================================================================

function Get-XmlArgumentPath([string]$ArgumentLine) {
    <#
    .SYNOPSIS
        Returns the path from an -xml:/-xmlfile: argument, or $null.

    .DESCRIPTION
        An existing pipeline may already pass DUnitX's own -xml: argument
        through -Arguments. Appending a second one would be ambiguous, so that
        argument wins and the results path is taken from it instead.
    #>
    if ([string]::IsNullOrWhiteSpace($ArgumentLine)) { return $null }
    if ($ArgumentLine -match '(?:^|\s)-{1,2}(?:xml|xmlfile)[:=](?:"(?<quoted>[^"]*)"|(?<bare>\S+))') {
        if ($Matches.ContainsKey('quoted')) { return $Matches['quoted'] }
        if ($Matches.ContainsKey('bare'))   { return $Matches['bare'] }
    }
    return $null
}

function Invoke-TestExecutable {
    <#
    .SYNOPSIS
        Runs the test executable. Returns ExitCode, TimedOut, StdErr, ElapsedSeconds.

    .DESCRIPTION
        Standard input is redirected and immediately closed. A DUnitX project
        built WITHOUT the CI define runs
        `System.Write('Done.. press <Enter> key to quit.'); System.Readln;`
        under -exit:Pause, which otherwise blocks until the timeout expires. An
        empty stdin lets that Readln return at once.

        Standard output is captured only when the caller needs stdout clean
        (JSON mode); otherwise the test console streams live, which is what you
        want to watch during a long run.
    #>
    param(
        [string]$Path,
        [string]$ArgumentLine,
        [int]$Timeout,
        [switch]$Capture
    )

    $startInfo = [System.Diagnostics.ProcessStartInfo]::new()
    $startInfo.FileName         = $Path
    $startInfo.Arguments        = $ArgumentLine
    $startInfo.UseShellExecute  = $false
    $startInfo.WorkingDirectory = (Get-Location -PSProvider FileSystem).ProviderPath
    $startInfo.RedirectStandardInput = $true
    if ($Capture) {
        $startInfo.RedirectStandardOutput = $true
        $startInfo.RedirectStandardError  = $true
    }

    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $process   = [System.Diagnostics.Process]::Start($startInfo)
    try {
        $process.StandardInput.Close()

        # Read both streams asynchronously when capturing: a child that fills
        # one pipe's buffer while the parent blocks on the other deadlocks until
        # the timeout, and a verbose DUnitX console run produces plenty.
        $stdoutTask = $null
        $stderrTask = $null
        if ($Capture) {
            $stdoutTask = $process.StandardOutput.ReadToEndAsync()
            $stderrTask = $process.StandardError.ReadToEndAsync()
        }

        if (-not $process.WaitForExit($Timeout * 1000)) {
            # The process can exit between the timeout and Kill; that is benign.
            try { $process.Kill() } catch { Write-Verbose "Could not kill the timed-out process: $($_.Exception.Message)" }
            [void]$process.WaitForExit(5000)
            $stopwatch.Stop()
            return @{ ExitCode = -1; TimedOut = $true; StdOut = ''; StdErr = ''; ElapsedSeconds = $stopwatch.Elapsed.TotalSeconds }
        }

        $stdout = if ($null -ne $stdoutTask) { $stdoutTask.GetAwaiter().GetResult() } else { '' }
        $stderr = if ($null -ne $stderrTask) { $stderrTask.GetAwaiter().GetResult() } else { '' }
        $stopwatch.Stop()

        return @{
            ExitCode       = $process.ExitCode
            TimedOut       = $false
            StdOut         = $stdout
            StdErr         = $stderr
            ElapsedSeconds = $stopwatch.Elapsed.TotalSeconds
        }
    }
    finally {
        $process.Dispose()
    }
}

function Get-FileStamp([string]$Path) {
    <#
    .SYNOPSIS
        Returns the last write time of a file, or $null when it does not exist.
        Compared before and after a run to detect a stale results file.
    #>
    if (-not [System.IO.File]::Exists($Path)) { return $null }
    return [System.IO.File]::GetLastWriteTimeUtc($Path)
}

# =============================================================================
# Results parsing
# =============================================================================

function Get-IntAttribute {
    param([System.Xml.XmlElement]$Element, [string]$Name)
    $value = 0
    [void][int]::TryParse($Element.GetAttribute($Name), [ref]$value)
    return $value
}

function Get-FixtureName {
    <#
    .SYNOPSIS
        Returns the fixture an NUnit 2 <test-case> belongs to.

    .DESCRIPTION
        DUnitX writes the bare test name on the <test-case> and keeps the class
        name on the enclosing <test-suite type="Fixture">, so a qualified name
        has to be rebuilt by walking up. The joined Namespace suites are the
        fallback for a test that is not inside a fixture suite.
    #>
    param([System.Xml.XmlNode]$TestCase)

    $namespaceParts = [System.Collections.Generic.List[string]]::new()
    $node = $TestCase.ParentNode
    while ($null -ne $node -and $node.NodeType -eq [System.Xml.XmlNodeType]::Element) {
        # LocalName, not Name -- a `name` attribute shadows .Name on an adapted
        # XML node, and every <test-suite> here has one.
        if ($node.LocalName -eq 'test-suite') {
            $type = $node.GetAttribute('type')
            $name = $node.GetAttribute('name')
            if ($type -eq 'Fixture') { return $name }
            if ($type -eq 'Namespace' -and -not [string]::IsNullOrEmpty($name)) {
                $namespaceParts.Insert(0, $name)
            }
        }
        $node = $node.ParentNode
    }
    if ($namespaceParts.Count -gt 0) { return ($namespaceParts -join '.') }
    return ''
}

function Get-NodeText {
    param(
        [System.Xml.XmlNode]$Node,
        [string]$XPath
    )
    if ($null -eq $Node) { return '' }
    $found = $Node.SelectSingleNode($XPath)
    if ($null -eq $found) { return '' }
    return $found.InnerText.Trim()
}

function Read-DUnitXResultFile {
    <#
    .SYNOPSIS
        Parses a DUnitX XML results file into counts, timings, and per-test detail.

    .DESCRIPTION
        Supports the DUnitX NUnit 2 (test-results) and JUnit (testsuites)
        loggers -- the two root elements DUnitX actually emits. Anything neither
        passed nor ignored counts as a failure or an error, which is how DUnitX
        itself computes AllPassed: errors, memory leaks, and warnings are all
        failures.

        Counts are derived from the test-case nodes themselves rather than read
        off the header, because a truncated or partially written file keeps a
        plausible-looking header. The header is then used as a CROSS-CHECK, and
        the two must reconcile exactly; the caller fails the run when they do
        not, rather than averaging over the disagreement. The reconciliation
        differs by format -- NUnit 2 reports a total that EXCLUDES ignored tests
        (TestCount - IgnoredCount) while JUnit reports one that includes them.

        The document is loaded with DTD processing prohibited and no resolver:
        these files come out of a build, and an external entity reference in one
        must not reach the filesystem or the network.

    .OUTPUTS
        Hashtable with the counts, timing, per-fixture rollup, and test list.
    #>
    param([string]$Path)

    $settings = [System.Xml.XmlReaderSettings]::new()
    $settings.DtdProcessing = [System.Xml.DtdProcessing]::Prohibit
    $settings.XmlResolver   = $null
    $document = [System.Xml.XmlDocument]::new()
    $document.XmlResolver = $null
    $reader = [System.Xml.XmlReader]::Create($Path, $settings)
    try { $document.Load($reader) } finally { $reader.Dispose() }

    # LocalName, not Name: PowerShell's XML adapter surfaces attributes as
    # properties, so a `name` attribute SHADOWS the element's own .Name. Every
    # element in these documents has one, which makes .Name return the test or
    # suite name and never the tag name.
    $root = $document.DocumentElement
    if ($null -eq $root) {
        throw "Not a DUnitX results file (the document has no root element): $Path"
    }

    $tests          = [System.Collections.Generic.List[hashtable]]::new()
    $fixtureSeconds = @{}

    switch ($root.LocalName) {

        'test-results' {
            $resultFormat = 'NUnit2'

            foreach ($node in $root.SelectNodes('//test-case')) {
                $testResult  = $node.GetAttribute('result')
                $failureNode = $node.SelectSingleNode('failure')

                $message   = ''
                $traceText = ''
                if ($null -ne $failureNode) {
                    $message   = Get-NodeText -Node $failureNode -XPath 'message'
                    $traceText = Get-NodeText -Node $failureNode -XPath 'stack-trace'
                }
                elseif ($testResult -eq 'Ignored') {
                    $message = Get-NodeText -Node $node -XPath 'reason/message'
                }

                $tests.Add(@{
                    Fixture    = Get-FixtureName -TestCase $node
                    Name       = $node.GetAttribute('name')
                    Result     = $testResult
                    Seconds    = ConvertTo-InvariantNumber $node.GetAttribute('time')
                    Message    = $message
                    StackTrace = $traceText
                })
            }

            # Fixture timings come from the <test-suite type="Fixture"> nodes
            # rather than from summing their test cases. Per-test times are
            # formatted to 3 decimal places, so a suite of fast tests reads as a
            # column of 0.000 and sums to almost nothing -- MEASURED on a real
            # 293-test run, the test-case sum came to 0.013s against the 0.211s
            # the fixture nodes recorded.
            foreach ($suite in $root.SelectNodes("//test-suite[@type='Fixture']")) {
                $suiteName    = $suite.GetAttribute('name')
                $suiteSeconds = ConvertTo-InvariantNumber $suite.GetAttribute('time')
                if ($fixtureSeconds.ContainsKey($suiteName)) { $fixtureSeconds[$suiteName] += $suiteSeconds }
                else { $fixtureSeconds[$suiteName] = $suiteSeconds }
            }

            $headerTotal   = Get-IntAttribute $root 'total'
            $headerIgnored = Get-IntAttribute $root 'ignored'
            # NUnit 2 total EXCLUDES the ignored tests, so the node count has to
            # be checked against total + ignored.
            $expectedNodes = $headerTotal + $headerIgnored
            # NOT the assembly-level <test-suite> time: that attribute holds a
            # TIME OF DAY, not a duration (FormatDateTime('hh:nn:ss')).
            $headerSeconds = $null
        }

        'testsuites' {
            $resultFormat = 'JUnit'

            foreach ($node in $root.SelectNodes('//testcase')) {
                $failureNode = $node.SelectSingleNode('failure')
                $errorNode   = $node.SelectSingleNode('error')
                $skippedNode = $node.SelectSingleNode('skipped')

                $testResult = 'Success'
                $message    = ''
                $traceText  = ''
                if ($null -ne $failureNode) {
                    $testResult = 'Failure'
                    # The message is on the attribute and repeated in the CDATA.
                    $message = $failureNode.GetAttribute('message')
                    if ([string]::IsNullOrWhiteSpace($message)) { $message = $failureNode.InnerText.Trim() }
                }
                elseif ($null -ne $errorNode) {
                    $testResult = 'Error'
                    # For an error DUnitX puts the message on the attribute and
                    # the STACK TRACE in the CDATA, unlike <failure>.
                    $message   = $errorNode.GetAttribute('message')
                    $traceText = $errorNode.InnerText.Trim()
                }
                elseif ($null -ne $skippedNode) {
                    # <skipped/> is empty: JUnit carries no reason text.
                    $testResult = 'Ignored'
                }

                $tests.Add(@{
                    Fixture    = $node.GetAttribute('classname')
                    Name       = $node.GetAttribute('name')
                    Result     = $testResult
                    Seconds    = ConvertTo-InvariantNumber $node.GetAttribute('time')
                    Message    = $message
                    StackTrace = $traceText
                })
            }

            # A JUnit <testsuite> is named for the NAMESPACE (FullName minus the
            # fixture name) while <testcase classname> holds the class, so the
            # suite nodes cannot be matched to the groups below. Per-fixture
            # time therefore falls back to summing test cases; the run total
            # comes from the root, which unlike NUnit 2 is a real duration.
            $headerTotal   = Get-IntAttribute $root 'tests'
            $headerIgnored = Get-IntAttribute $root 'disabled'
            # JUnit reports TestCount directly, which INCLUDES ignored tests.
            $expectedNodes = $headerTotal
            $headerSeconds = ConvertTo-InvariantNumber $root.GetAttribute('time')
        }

        default {
            throw "Not a DUnitX results file: unexpected root element <$($root.LocalName)>. Expected <test-results> (NUnit 2) or <testsuites> (JUnit)."
        }
    }

    $passed  = @($tests | Where-Object { $_.Result -eq 'Success' }).Count
    $failed  = @($tests | Where-Object { $_.Result -eq 'Failure' }).Count
    $ignored = @($tests | Where-Object { $_.Result -eq 'Ignored' }).Count
    # Anything DUnitX did not map to one of the three strings above is counted
    # as an error rather than quietly dropped: an unrecognised result must not
    # be able to turn a red run green.
    $errors  = @($tests | Where-Object { $_.Result -notin 'Success', 'Failure', 'Ignored' }).Count

    $fixtures = [System.Collections.Generic.List[hashtable]]::new()
    foreach ($group in ($tests | Group-Object -Property { $_.Fixture } | Sort-Object -Property Name)) {
        $items = @($group.Group)
        # A test outside any fixture suite, or a JUnit run, has no matching
        # recorded suite time, so its group falls back to its test-case sum.
        $groupSeconds = if ($fixtureSeconds.ContainsKey($group.Name)) {
            $fixtureSeconds[$group.Name]
        }
        else {
            [double](($items | Measure-Object -Property Seconds -Sum).Sum)
        }
        $fixtures.Add(@{
            Name    = $group.Name
            Total   = $items.Count
            Passed  = @($items | Where-Object { $_.Result -eq 'Success' }).Count
            Failed  = @($items | Where-Object { $_.Result -eq 'Failure' }).Count
            Errors  = @($items | Where-Object { $_.Result -notin 'Success', 'Failure', 'Ignored' }).Count
            Ignored = @($items | Where-Object { $_.Result -eq 'Ignored' }).Count
            Seconds = [math]::Round($groupSeconds, 3)
        })
    }

    $durationSeconds = 0.0
    if ($null -ne $headerSeconds) {
        $durationSeconds = [math]::Round($headerSeconds, 3)
    }
    elseif ($fixtures.Count -gt 0) {
        $durationSeconds = [math]::Round(([double](($fixtures | Measure-Object -Property Seconds -Sum).Sum)), 3)
    }

    return @{
        Format          = $resultFormat
        SuiteName       = $root.GetAttribute('name')
        Total           = $tests.Count
        Passed          = $passed
        Failed          = $failed
        Errors          = $errors
        Ignored         = $ignored
        Executed        = $tests.Count - $ignored
        DurationSeconds = $durationSeconds
        Tests           = $tests
        Fixtures        = $fixtures
        HeaderTotal     = $headerTotal
        HeaderIgnored   = $headerIgnored
        ExpectedNodes   = $expectedNodes
        HeaderMismatch  = ($tests.Count -ne $expectedNodes)
    }
}

# =============================================================================
# Badge generation
# =============================================================================

function Get-BadgeMessage {
    <#
    .SYNOPSIS
        Builds the right-hand badge text for a status and its counts.
    #>
    param([string]$Status, [hashtable]$Counts)

    switch ($Status) {
        'error'     { return 'error' }
        'noresults' { return 'no results' }
    }
    $parts = @()
    if ($Counts.Failed -gt 0)  { $parts += "$($Counts.Failed) failed" }
    if ($Counts.Errors -gt 0)  { $parts += "$($Counts.Errors) errored" }
    if ($Counts.Passed -gt 0)  { $parts += "$($Counts.Passed) passed" }
    if ($Counts.Ignored -gt 0) { $parts += "$($Counts.Ignored) ignored" }
    if ($parts.Count -eq 0) { return 'no tests' }
    return $parts -join ', '
}

function Get-BadgeColor {
    param([string]$Status, [hashtable]$Counts)

    switch ($Status) {
        'passing' {
            # Green means "nothing to look at". A skipped test is something to
            # look at, so it is called out rather than hidden behind green.
            if ($Counts.Ignored -gt 0) { return @{ Name = 'yellow'; Hex = '#dfb317' } }
            return @{ Name = 'brightgreen'; Hex = '#4c1' }
        }
        'failing' { return @{ Name = 'red';       Hex = '#e05d44' } }
        'error'   { return @{ Name = 'red';       Hex = '#e05d44' } }
        default   { return @{ Name = 'lightgrey'; Hex = '#9f9f9f' } }
    }
}

function Get-TextWidth {
    <#
    .SYNOPSIS
        Approximates the width in pixels of 11px Verdana text. The SVG also sets
        textLength, so the text always fits the box this sizes.
    #>
    param([string]$Text)

    $width = 0.0
    foreach ($char in $Text.ToCharArray()) {
        if     ("ijl|!'".IndexOf($char) -ge 0)            { $width += 3.2 }
        elseif (" ,.:;frtI()[]-/".IndexOf($char) -ge 0)   { $width += 4.4 }
        elseif ('mwMW%@'.IndexOf($char) -ge 0)            { $width += 10.2 }
        elseif ([char]::IsUpper($char))                   { $width += 7.9 }
        elseif ([int]$char -gt 0x2E7F)                    { $width += 11.0 }
        else                                              { $width += 6.5 }
    }
    return [int][math]::Ceiling($width)
}

function New-BadgeSvg {
    <#
    .SYNOPSIS
        Returns a self-contained SVG badge, matching the delphi-coverage style.
    #>
    param([string]$BadgeLabel, [string]$Message, [string]$Color)

    $labelText    = Get-TextWidth $BadgeLabel
    $messageText  = Get-TextWidth $Message
    $labelWidth   = $labelText + 10
    $messageWidth = $messageText + 10
    $totalWidth   = $labelWidth + $messageWidth
    $invariant    = [System.Globalization.CultureInfo]::InvariantCulture
    $labelX       = ($labelWidth / 2).ToString($invariant)
    $messageX     = ($labelWidth + $messageWidth / 2).ToString($invariant)
    $safeLabel    = [System.Security.SecurityElement]::Escape($BadgeLabel)
    $safeMessage  = [System.Security.SecurityElement]::Escape($Message)

    $svg = @"
<svg xmlns="http://www.w3.org/2000/svg" width="$totalWidth" height="20" role="img" aria-label="${safeLabel}: $safeMessage">
  <title>${safeLabel}: $safeMessage</title>
  <linearGradient id="b" x2="0" y2="100%">
    <stop offset="0" stop-color="#bbb" stop-opacity=".1"/>
    <stop offset="1" stop-opacity=".1"/>
  </linearGradient>
  <clipPath id="a">
    <rect width="$totalWidth" height="20" rx="3" fill="#fff"/>
  </clipPath>
  <g clip-path="url(#a)">
    <rect width="$labelWidth" height="20" fill="#555"/>
    <rect x="$labelWidth" width="$messageWidth" height="20" fill="$Color"/>
    <rect width="$totalWidth" height="20" fill="url(#b)"/>
  </g>
  <g fill="#fff" text-anchor="middle" font-family="DejaVu Sans,Verdana,Geneva,sans-serif" font-size="11">
    <text x="$labelX" y="15" fill="#010101" fill-opacity=".3" textLength="$labelText">$safeLabel</text>
    <text x="$labelX" y="14" textLength="$labelText">$safeLabel</text>
    <text x="$messageX" y="15" fill="#010101" fill-opacity=".3" textLength="$messageText">$safeMessage</text>
    <text x="$messageX" y="14" textLength="$messageText">$safeMessage</text>
  </g>
</svg>
"@
    # The here-string carries this script's own line endings; badges use LF.
    return ($svg -replace "`r`n", "`n") + "`n"
}

function New-BadgeJson {
    <#
    .SYNOPSIS
        Returns a badge in Shields.io endpoint format.
    #>
    param([string]$BadgeLabel, [string]$Message, [string]$ColorName)

    $endpoint = [ordered]@{
        schemaVersion = 1
        label         = $BadgeLabel
        message       = $Message
        color         = $ColorName
    }
    return ($endpoint | ConvertTo-Json -Compress) + "`n"
}

function New-BadgeUrl {
    <#
    .SYNOPSIS
        Returns a Shields.io static badge URL.
    #>
    param([string]$BadgeLabel, [string]$Message, [string]$ColorName)

    $segments = foreach ($text in @($BadgeLabel, $Message)) {
        # Shields.io uses - and _ as separators, so literal ones are doubled.
        $escaped = [uri]::EscapeDataString($text.Replace('-', '--').Replace('_', '__'))
        # Windows PowerShell can leave parentheses, which would end a Markdown link.
        $escaped.Replace('(', '%28').Replace(')', '%29')
    }
    return "https://img.shields.io/badge/$($segments[0])-$($segments[1])-$ColorName"
}

function Update-ReadmeBadge {
    <#
    .SYNOPSIS
        Points the one image whose alt text is the label at a new URL. Returns
        'updated', 'unchanged', or an error message.

    .DESCRIPTION
        Only the URL is replaced, so an enclosing link, an image title, the BOM,
        and the line endings are all preserved.
    #>
    param([string]$Path, [string]$BadgeLabel, [string]$Url)

    if (-not [System.IO.File]::Exists($Path)) { return "README file not found: $Path" }

    $bytes   = [System.IO.File]::ReadAllBytes($Path)
    $hasBom  = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
    $offset  = if ($hasBom) { 3 } else { 0 }
    # Strict decoding: throw on a file that is not UTF-8 rather than corrupt it.
    $strict  = [System.Text.UTF8Encoding]::new($false, $true)
    $content = $strict.GetString($bytes, $offset, $bytes.Length - $offset)

    $pattern = '(?<=!\[' + [regex]::Escape($BadgeLabel).Replace(']', '\]') + '\]\()[^\s)]*'
    $found   = [regex]::Matches($content, $pattern)
    if ($found.Count -eq 0) {
        return "No badge with alt text '$BadgeLabel' in $Path. Add this line once, then re-run: ![$BadgeLabel]($Url)"
    }
    if ($found.Count -gt 1) {
        return "Found $($found.Count) badges with alt text '$BadgeLabel' in $Path; expected exactly one."
    }
    if ($found[0].Value -ceq $Url) { return 'unchanged' }

    $content = $content.Remove($found[0].Index, $found[0].Length).Insert($found[0].Index, $Url)
    [System.IO.File]::WriteAllText($Path, $content, [System.Text.UTF8Encoding]::new($hasBom))
    return 'updated'
}

# =============================================================================
# Markdown report
# =============================================================================

function New-TestSummaryMarkdown {
    <#
    .SYNOPSIS
        Builds the Markdown report body at the requested detail level.

    .DESCRIPTION
        compact   totals table only
        summary   totals table + failed tests
        detailed  totals table + failed tests (with stack traces) + per-fixture
                  rollup + ignored tests

        The footer deliberately carries no timestamp. The report is meant to be
        committed, and a generation time would make every CI run a diff.
    #>
    param(
        [string]$Title,
        [hashtable]$Results,
        [string]$Level
    )

    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add("# $Title")
    $lines.Add('')

    $status = if (($Results.Failed + $Results.Errors) -gt 0) { 'FAILED' } else { 'PASSED' }
    $lines.Add("**$status** -- $($Results.Passed) of $($Results.Executed) executed tests passed.")
    $lines.Add('')
    $lines.Add('| Total | Passed | Failed | Errors | Ignored | Duration |')
    $lines.Add('|------:|-------:|-------:|-------:|--------:|---------:|')
    $lines.Add("| $($Results.Total) | $($Results.Passed) | $($Results.Failed) | $($Results.Errors) | $($Results.Ignored) | $($Results.DurationSeconds) s |")
    $lines.Add('')

    if ($Level -in 'summary', 'detailed') {
        $failing = @($Results.Tests | Where-Object { $_.Result -notin 'Success', 'Ignored' })
        if ($failing.Count -gt 0) {
            $lines.Add("## Failures ($($failing.Count))")
            $lines.Add('')
            foreach ($test in $failing) {
                $qualified = if ([string]::IsNullOrEmpty($test.Fixture)) { $test.Name } else { "$($test.Fixture).$($test.Name)" }
                $lines.Add("### $qualified")
                $lines.Add('')
                $lines.Add("Result: ``$($test.Result)``")
                $lines.Add('')
                if (-not [string]::IsNullOrWhiteSpace($test.Message)) {
                    $lines.Add('```text')
                    $lines.Add($test.Message)
                    $lines.Add('```')
                    $lines.Add('')
                }
                if ($Level -eq 'detailed' -and -not [string]::IsNullOrWhiteSpace($test.StackTrace)) {
                    $lines.Add('<details><summary>Stack trace</summary>')
                    $lines.Add('')
                    $lines.Add('```text')
                    $lines.Add($test.StackTrace)
                    $lines.Add('```')
                    $lines.Add('')
                    $lines.Add('</details>')
                    $lines.Add('')
                }
            }
        }
    }

    if ($Level -eq 'detailed') {
        if ($Results.Fixtures.Count -gt 0) {
            $lines.Add("<details><summary>Per-fixture results ($($Results.Fixtures.Count))</summary>")
            $lines.Add('')
            $lines.Add('| Fixture | Tests | Passed | Failed | Errors | Ignored | Time (s) |')
            $lines.Add('|---------|------:|-------:|-------:|-------:|--------:|---------:|')
            foreach ($fixture in $Results.Fixtures) {
                $lines.Add("| $(ConvertTo-MarkdownCell $fixture.Name) | $($fixture.Total) | $($fixture.Passed) | $($fixture.Failed) | $($fixture.Errors) | $($fixture.Ignored) | $($fixture.Seconds) |")
            }
            $lines.Add('')
            $lines.Add('</details>')
            $lines.Add('')
        }

        $ignoredTests = @($Results.Tests | Where-Object { $_.Result -eq 'Ignored' })
        if ($ignoredTests.Count -gt 0) {
            $lines.Add("<details><summary>Ignored tests ($($ignoredTests.Count))</summary>")
            $lines.Add('')
            $lines.Add('| Test | Reason |')
            $lines.Add('|------|--------|')
            foreach ($test in $ignoredTests) {
                $qualified = if ([string]::IsNullOrEmpty($test.Fixture)) { $test.Name } else { "$($test.Fixture).$($test.Name)" }
                $lines.Add("| $(ConvertTo-MarkdownCell $qualified) | $(ConvertTo-MarkdownCell $test.Message) |")
            }
            $lines.Add('')
            $lines.Add('</details>')
            $lines.Add('')
        }
    }

    $lines.Add('---')
    $lines.Add('')
    $lines.Add("Generated from $($Results.Format) results by ``$($script:ToolName) $($script:ToolVersion)``.")
    $lines.Add('')

    return (($lines -join "`n") + "`n")
}

# =============================================================================
# Main execution
# =============================================================================

# Dot-source guard: when the script is dot-sourced (. ./script.ps1), load
# functions into the caller's scope but skip the main execution block.
# This allows Pester tests to unit-test individual functions directly.
if ($MyInvocation.InvocationName -eq '.') { return }

$result = [ordered]@{
    ok              = $false
    tool            = [ordered]@{ name = $script:ToolName; version = $script:ToolVersion }
    status          = 'error'
    mode            = 'Execute'
    format          = $null
    execute         = ''
    resultsFile     = ''
    exitCode        = 0
    total           = 0
    passed          = 0
    failed          = 0
    errors          = 0
    ignored         = 0
    executed        = 0
    passRate        = 0.0
    durationSeconds = 0.0
    elapsedSeconds  = 0.0
    fixtureCount    = 0
    failures        = @()
    badge           = ''
    readme          = ''
    summary         = ''
    message         = ''
    error           = $null
}

function Write-ResultFile {
    param([System.Collections.Specialized.OrderedDictionary]$Payload, [string]$Path)
    if (-not [string]::IsNullOrEmpty($Path)) {
        [void](Write-TextFile -Path $Path -Content (($Payload | ConvertTo-Json -Depth 6) + "`n"))
    }
}

try {

    $root = Resolve-ToolRoot $RootPath
    $effectiveConfig = Resolve-EffectiveConfig -Root $root -ExplicitConfigFile $ConfigFile

    # CLI wins over every config layer: anything the caller did not bind falls
    # back to the merged config, and then to the parameter default.
    foreach ($mapping in @(
            @{ Param = 'Execute';      Key = 'execute' }
            @{ Param = 'ResultsFile';  Key = 'resultsFile' }
            @{ Param = 'Arguments';    Key = 'arguments' }
            @{ Param = 'Badge';        Key = 'badge' }
            @{ Param = 'BadgeLabel';   Key = 'badgeLabel' }
            @{ Param = 'Readme';       Key = 'readme' }
            @{ Param = 'Summary';      Key = 'summary' }
            @{ Param = 'SummaryLevel'; Key = 'summaryLevel' }
            @{ Param = 'SummaryTitle'; Key = 'summaryTitle' }
            @{ Param = 'OutputLevel';  Key = 'outputLevel' }
        )) {
        if (-not $PSBoundParameters.ContainsKey($mapping.Param)) {
            $configured = Get-ConfigValue $effectiveConfig $mapping.Key
            if ($null -ne $configured -and -not [string]::IsNullOrEmpty([string]$configured)) {
                Set-Variable -Name $mapping.Param -Value ([string]$configured)
            }
        }
    }
    if (-not $PSBoundParameters.ContainsKey('TimeoutSeconds')) {
        $configuredTimeout = Get-ConfigValue $effectiveConfig 'timeoutSeconds'
        if ($null -ne $configuredTimeout) { $TimeoutSeconds = [int]$configuredTimeout }
    }
    if (-not $PSBoundParameters.ContainsKey('FailOnIgnored')) {
        if ((Get-ConfigValue $effectiveConfig 'failOnIgnored') -eq $true) { $FailOnIgnored = [switch]$true }
    }
    if (-not $PSBoundParameters.ContainsKey('AllowFailure')) {
        if ((Get-ConfigValue $effectiveConfig 'allowFailure') -eq $true) { $AllowFailure = [switch]$true }
    }

    # -ShowConfig: display merged config and exit
    if ($ShowConfig) {
        if ($Json) {
            Write-Output ($effectiveConfig | ConvertTo-Json -Depth 5)
        }
        else {
            Write-Host "Effective configuration for: $root"
            Write-Host ($effectiveConfig | ConvertTo-Json -Depth 5)
        }
        exit $ExitSuccess
    }

    # -------------------------------------------------------------------------
    # Validate the inputs
    # -------------------------------------------------------------------------

    $runTests   = -not [string]::IsNullOrWhiteSpace($Execute)
    $hasResults = -not [string]::IsNullOrWhiteSpace($ResultsFile)
    if (-not $runTests -and -not $hasResults) {
        $result.error = 'Specify -Execute <test.exe> to run a test executable, or -ResultsFile <results.xml> to report on an existing results file.'
        Write-Error $result.error -ErrorAction Continue
        Write-ResultFile $result (Resolve-FullPath $OutputFile)
        exit $ExitInvalidArguments
    }

    $badgeExtension = ''
    if (-not [string]::IsNullOrWhiteSpace($Badge)) {
        $badgeExtension = [System.IO.Path]::GetExtension($Badge).ToLowerInvariant()
        if ($badgeExtension -notin @('.svg', '.json')) {
            $result.error = "Badge file must end in .svg or .json: $Badge"
            Write-Error $result.error -ErrorAction Continue
            Write-ResultFile $result (Resolve-FullPath $OutputFile)
            exit $ExitInvalidArguments
        }
    }

    # -------------------------------------------------------------------------
    # Work out where the results live
    # -------------------------------------------------------------------------

    $executePath  = if ($runTests) { Resolve-FullPath $Execute } else { '' }
    $argumentLine = $Arguments
    if ([string]::IsNullOrEmpty($argumentLine) -and -not [string]::IsNullOrEmpty($env:DELPHI_TEST_ARGS)) {
        $argumentLine = $env:DELPHI_TEST_ARGS
    }
    $xmlFromArgument = Get-XmlArgumentPath $argumentLine

    if ($null -ne $xmlFromArgument) {
        # An -xml: in -Arguments is authoritative; appending a second one would
        # be ambiguous, so -ResultsFile is reported as ignored rather than merged.
        if ($hasResults) {
            Write-Warning "-ResultsFile is ignored because -Arguments already supplies an -xml: argument ($xmlFromArgument)."
        }
        $resultsPath = Resolve-FullPath $xmlFromArgument
    }
    elseif ($hasResults) {
        $resultsPath = Resolve-FullPath $ResultsFile
        if ($runTests) { $argumentLine = "$argumentLine -xml:`"$resultsPath`"".Trim() }
    }
    else {
        # DUnitX's own default: beside the executable.
        $resultsPath  = Join-Path ([System.IO.Path]::GetDirectoryName($executePath)) $script:DefaultResultsFileName
        $argumentLine = "$argumentLine -xml:`"$resultsPath`"".Trim()
    }

    $badgePath   = Resolve-FullPath $Badge
    $readmePath  = Resolve-FullPath $Readme
    $summaryPath = Resolve-FullPath $Summary
    $outputPath  = Resolve-FullPath $OutputFile

    $result.mode        = if ($runTests) { 'Execute' } else { 'Report (no run)' }
    $result.execute     = $executePath
    $result.resultsFile = $resultsPath
    $result.badge       = $badgePath
    $result.readme      = $readmePath
    $result.summary     = $summaryPath

    # -------------------------------------------------------------------------
    # -WhatIf: describe the work and stop before anything runs or is written
    # -------------------------------------------------------------------------

    $shouldProcessTarget = if ($runTests) { $executePath } else { $resultsPath }
    $shouldProcessAction = if ($runTests) { 'Run DUnitX tests' } else { 'Report on DUnitX results' }

    # ShouldProcess writes its own "What if:" line through the host, which lands
    # on stdout in a redirected child process and leaves -Json emitting a
    # document with a prose line stapled to the front. Under -Json the
    # preference variable is read directly instead, so the JSON stays the only
    # thing on stdout. -Confirm does not apply there: -Json is a non-interactive
    # mode by definition.
    $skipWork = if ($script:SuppressOutput) {
        [bool]$WhatIfPreference
    }
    else {
        -not $PSCmdlet.ShouldProcess($shouldProcessTarget, $shouldProcessAction)
    }

    if ($skipWork) {
        $result.ok      = $true
        $result.status  = 'whatif'
        $result.mode    = 'WhatIf (no changes)'
        $result.message = 'WhatIf: no tests were run and no files were written.'
        if ($Json) { Write-Output ($result | ConvertTo-Json -Depth 6) }
        exit $ExitSuccess
    }

    # -------------------------------------------------------------------------
    # Run
    # -------------------------------------------------------------------------

    $status    = $null
    $exitCode  = $ExitSuccess
    $problem   = $null
    $counts    = @{ Format = $null; Total = 0; Passed = 0; Failed = 0; Errors = 0; Ignored = 0
                    Executed = 0; DurationSeconds = 0.0; Tests = @(); Fixtures = @()
                    HeaderTotal = 0; HeaderIgnored = 0; ExpectedNodes = 0; HeaderMismatch = $false
                    SuiteName = '' }
    $runResult = $null
    $stale     = $false

    if ($runTests) {
        if (-not [System.IO.File]::Exists($executePath)) {
            $status   = 'error'
            $exitCode = $ExitExecutableNotFound
            $problem  = "Test executable not found: $Execute"
        }
        else {
            # Remove the previous results FIRST. A run that dies before writing
            # results otherwise reports the last run's numbers, and a stale pass
            # is indistinguishable from a fresh one. Deletion can fail on a
            # locked or read-only file, so the pre-run timestamp is kept as a
            # fallback and compared after the run.
            $before = Get-FileStamp $resultsPath
            try { Remove-Item -LiteralPath $resultsPath -Force -ErrorAction Stop }
            catch { Write-Verbose "Could not remove the previous results file: $($_.Exception.Message)" }

            Write-Section "Running tests: $Execute"
            Write-Detail  "Arguments: $argumentLine"

            try {
                $runResult = Invoke-TestExecutable -Path $executePath -ArgumentLine $argumentLine `
                    -Timeout $TimeoutSeconds -Capture:$script:SuppressOutput
            }
            catch {
                $status   = 'error'
                $exitCode = $ExitNoUsableResults
                $problem  = "Could not run ${Execute}: $($_.Exception.GetBaseException().Message)"
            }

            if ($null -ne $runResult) {
                $result.exitCode       = $runResult.ExitCode
                $result.elapsedSeconds = [math]::Round($runResult.ElapsedSeconds, 3)
                $after = Get-FileStamp $resultsPath
                $stale = $null -ne $before -and $before -eq $after

                if ($runResult.TimedOut) {
                    $status   = 'error'
                    $exitCode = $ExitNoUsableResults
                    $problem  = "Test executable timed out after ${TimeoutSeconds}s"
                }
            }
        }
    }

    # -------------------------------------------------------------------------
    # Read the results -- the file, not the exit code, decides the outcome
    # -------------------------------------------------------------------------

    if ($null -eq $status) {
        if (-not [System.IO.File]::Exists($resultsPath)) {
            $status   = if ($runTests) { 'error' } else { 'noresults' }
            $exitCode = $ExitNoUsableResults
            $problem  = "Results file not found: $resultsPath"
        }
        elseif ($stale) {
            $status   = 'error'
            $exitCode = $ExitNoUsableResults
            $problem  = "Results file was not updated by this run: $resultsPath"
        }
        else {
            try {
                $counts = Read-DUnitXResultFile -Path $resultsPath
            }
            catch {
                $status   = 'error'
                $exitCode = $ExitNoUsableResults
                $problem  = "Could not read ${resultsPath}: $($_.Exception.GetBaseException().Message)"
            }
        }

        # The header and the test-case nodes must reconcile exactly. A file that
        # records fewer tests than its own header accounts for did not finish
        # being written, and its counts are not a record of the run.
        if ($null -eq $status -and $counts.HeaderMismatch) {
            $status   = 'error'
            $exitCode = $ExitNoUsableResults
            $problem  = "Results file is incomplete: it holds $($counts.Total) test cases but its header accounts for $($counts.ExpectedNodes) (total=$($counts.HeaderTotal), ignored=$($counts.HeaderIgnored)). The run most likely did not finish writing it."
        }

        if ($runTests -and $null -ne $problem -and $null -ne $runResult) {
            # An executable that rejects its command line writes a usage error
            # and exits 0 without running anything, so the exit code is reported
            # beside the real diagnostic rather than in place of it.
            $problem += " (test executable exit code $($runResult.ExitCode))"
            if (-not [string]::IsNullOrWhiteSpace($runResult.StdErr)) {
                $problem += "`nstderr: $($runResult.StdErr.TrimEnd())"
            }
        }
    }

    # -------------------------------------------------------------------------
    # Classify
    # -------------------------------------------------------------------------

    $failingCount = $counts.Failed + $counts.Errors
    if ($FailOnIgnored) { $failingCount += $counts.Ignored }

    if ($null -eq $status) {
        if ($failingCount -gt 0) {
            $status  = 'failing'
            $problem = "$failingCount of $($counts.Total) tests failed"
            if (-not $AllowFailure) { $exitCode = $ExitTestsFailed }
        }
        elseif ($runTests -and $runResult.ExitCode -ne 0) {
            $status   = 'error'
            $exitCode = $ExitNoUsableResults
            $problem  = "Test executable exited with code $($runResult.ExitCode), but its results record no failure"
        }
        elseif ($counts.Executed -eq 0) {
            # A suite that ran nothing is not a pass. An empty result set is
            # exactly as green as a clean one if it is only checked for failures.
            $status   = 'notests'
            $exitCode = $ExitNoTestsExecuted
            $problem  = 'No tests were executed'
        }
        else {
            $status = 'passing'
        }
    }

    # -------------------------------------------------------------------------
    # Publish
    # -------------------------------------------------------------------------

    $message = Get-BadgeMessage -Status $status -Counts $counts
    $color   = Get-BadgeColor   -Status $status -Counts $counts
    $url     = New-BadgeUrl -BadgeLabel $BadgeLabel -Message $message -ColorName $color.Name

    Write-Summary "${BadgeLabel}: $message"

    if ($badgeExtension -ne '') {
        $content = if ($badgeExtension -eq '.svg') {
            New-BadgeSvg -BadgeLabel $BadgeLabel -Message $message -Color $color.Hex
        }
        else {
            New-BadgeJson -BadgeLabel $BadgeLabel -Message $message -ColorName $color.Name
        }
        $written = Write-TextFile -Path $badgePath -Content $content
        Write-Detail "Badge $(if ($written) { 'written' } else { 'unchanged' }): $Badge"
    }

    if (-not [string]::IsNullOrWhiteSpace($Readme)) {
        $readmeResult = Update-ReadmeBadge -Path $readmePath -BadgeLabel $BadgeLabel -Url $url
        if ($readmeResult -in @('updated', 'unchanged')) {
            Write-Detail "README ${readmeResult}: $Readme"
        }
        else {
            Write-Error $readmeResult -ErrorAction Continue
            # A test problem is the more important exit code; keep it if set.
            if ($exitCode -eq $ExitSuccess) {
                $exitCode = $ExitReadmeBadge
                $problem  = $readmeResult
            }
        }
    }

    # The badge is published for EVERY outcome, including the bad ones, so that
    # a previous green badge cannot survive a run that failed to confirm itself.
    # The report is different: it is per-test detail, and detail read out of a
    # file that did not reconcile is worse than no report at all. It is written
    # only when the results were read AND reconciled -- note that a truncated
    # file still populates $counts, so this cannot be a count test.
    $resultsTrusted = $status -in 'passing', 'failing'
    if (-not [string]::IsNullOrWhiteSpace($Summary) -and $resultsTrusted -and $counts.Total -gt 0) {
        $summaryHeading = if (-not [string]::IsNullOrWhiteSpace($SummaryTitle)) {
            $SummaryTitle
        }
        elseif ($runTests) {
            "Test Results -- $([System.IO.Path]::GetFileName($executePath))"
        }
        else {
            "Test Results -- $([System.IO.Path]::GetFileName($resultsPath))"
        }
        $markdown = New-TestSummaryMarkdown -Title $summaryHeading -Results $counts -Level $SummaryLevel
        $written  = Write-TextFile -Path $summaryPath -Content $markdown
        Write-Detail "Summary $(if ($written) { 'written' } else { 'unchanged' }): $Summary"
    }

    if ($badgeExtension -eq '' -and [string]::IsNullOrWhiteSpace($Readme) -and -not $script:SuppressOutput) {
        Write-Detail "![$BadgeLabel]($url)"
    }

    # -------------------------------------------------------------------------
    # Report
    # -------------------------------------------------------------------------

    $failures = @(
        $counts.Tests |
            Where-Object { $_.Result -notin 'Success', 'Ignored' } |
            ForEach-Object {
                [ordered]@{
                    fixture    = $_.Fixture
                    name       = $_.Name
                    result     = $_.Result
                    message    = $_.Message
                    stackTrace = $_.StackTrace
                }
            }
    )

    $result.ok              = ($exitCode -eq $ExitSuccess)
    $result.status          = $status
    $result.format          = $counts.Format
    $result.total           = $counts.Total
    $result.passed          = $counts.Passed
    $result.failed          = $counts.Failed
    $result.errors          = $counts.Errors
    $result.ignored         = $counts.Ignored
    $result.executed        = $counts.Executed
    $result.passRate        = if ($counts.Executed -gt 0) { [math]::Round(($counts.Passed / $counts.Executed) * 100, 2) } else { 0.0 }
    $result.durationSeconds = $counts.DurationSeconds
    $result.fixtureCount    = @($counts.Fixtures).Count
    $result.failures        = $failures
    $result.message         = $message
    $result.error           = $problem

    Write-ResultFile $result $outputPath

    if ($Json) {
        Write-Output ($result | ConvertTo-Json -Depth 6)
    }
    elseif ($counts.Total -gt 0) {
        Write-SummarySection "Test results -- $($counts.Total) tests in $(@($counts.Fixtures).Count) fixtures ($($counts.Format))"
        Write-Summary "  Passed   : $($counts.Passed)"
        Write-Summary "  Failed   : $($counts.Failed)"
        Write-Summary "  Errors   : $($counts.Errors)"
        Write-Summary "  Ignored  : $($counts.Ignored)"
        Write-Summary "  Pass rate: $($result.passRate)%"
        Write-Summary "  Duration : $(Format-Duration ($counts.DurationSeconds * 1000))"

        if ($failures.Count -gt 0) {
            Write-SummarySection "Failures ($($failures.Count))"
            foreach ($failure in $failures) {
                $qualified = if ([string]::IsNullOrEmpty($failure.fixture)) { $failure.name } else { "$($failure.fixture).$($failure.name)" }
                Write-Summary "  [$($failure.result)] $qualified"
                if (-not [string]::IsNullOrWhiteSpace($failure.message)) {
                    Write-Detail "      $($failure.message)"
                }
            }
        }
    }

    if ($null -ne $problem -and $exitCode -ne $ExitReadmeBadge) {
        if ($exitCode -eq $ExitSuccess) { Write-Summary "$problem (allowed)" }
        else { Write-Error $problem -ErrorAction Continue }
    }
    exit $exitCode

}
catch {
    Write-Error $_.Exception.Message -ErrorAction Continue
    $result.ok    = $false
    $result.error = $_.Exception.Message
    Write-ResultFile $result (Resolve-FullPath $OutputFile)
    exit $ExitUnexpectedError
}
