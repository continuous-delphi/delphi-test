# delphi-test

<!-- Badges -->
[![CI](https://github.com/continuous-delphi/delphi-test/actions/workflows/ci.yml/badge.svg)](https://github.com/continuous-delphi/delphi-test/actions/workflows/ci.yml)

A PowerShell utility that runs a DUnitX test executable, reads the XML results
it produces, and turns the run into CI artifacts: a console summary, a README
badge, a Markdown report, and a structured JSON result.

Part of [Continuous-Delphi](https://github.com/continuous-delphi):
Focused on strengthening Delphi's continued success.

---

## Quick Start

```powershell
# Run a test executable and report on it
pwsh -File source/delphi-test.ps1 -Execute test/Win64/Release/MyProject.Tests.exe

# The usual CI shape: quiet test console, badge and report for the README
pwsh -File source/delphi-test.ps1 `
  -Execute test/Win64/Release/MyProject.Tests.exe `
  "-Arguments:--hidebanner --consolemode:Quiet" `
  -Badge docs/tests.svg `
  -Summary docs/test-summary.md

# Report on a results file from an earlier run, without running anything
pwsh -File source/delphi-test.ps1 -ResultsFile test/Win64/Release/dunitx-results.xml -Badge docs/tests.svg

# Keep a Shields.io badge in the README up to date
pwsh -File source/delphi-test.ps1 -Execute test/Win64/Release/MyProject.Tests.exe -Readme README.md

# Windows PowerShell 5.1
powershell.exe -File source\delphi-test.ps1 -Execute test\Win64\Release\MyProject.Tests.exe
```

---

## Why not just run the .exe?

A DUnitX test executable sets `System.ExitCode` when a test fails, so a plain
"run it and check the exit code" step looks sufficient. It is not:

- An executable that **rejects its command line** prints a usage error and exits
  **0** without running a single test.
- An executable that **crashes before the logger flushes** leaves the previous
  run's results file in place, so the next reader sees the last green run.
- A suite whose fixtures were all filtered out **runs zero tests** and reports
  zero failures, which is indistinguishable from a clean pass.
- A results file can be **truncated** mid-write and still parse, with a header
  that looks entirely plausible.

So the outcome comes from the **parsed results**, not the exit code. The
previous results file is deleted before the run (with a last-write-time check as
a fallback for a file that cannot be removed), the header is reconciled against
the test-case nodes, and a disagreement between the exit code and the recorded
results is itself an error.

The badge is published on **every** outcome, including the bad ones, so a
previous green badge can never survive a run that failed to confirm itself.

---

## Parameters

| Name | Type | Default | Description |
|------|------|---------|-------------|
| `-Execute` | string | | DUnitX test executable to run. Omit to report on an existing `-ResultsFile`. |
| `-ResultsFile` | string | `dunitx-results.xml` beside the exe | XML results: where DUnitX is told to write it, or the file to read. |
| `-Arguments` | string | | Raw command line for the test executable -- **not an array**. See below. |
| `-TimeoutSeconds` | int | `300` | Seconds the test executable may run before it is killed. |
| `-Badge` | string | | Badge output path. `.svg` writes a self-contained badge, `.json` a Shields.io endpoint document. |
| `-BadgeLabel` | string | `DUnitX` | Left-hand badge text, and the README image alt text `-Readme` looks for. |
| `-Readme` | string | | Markdown file whose Shields.io badge should be repointed. |
| `-Summary` | string | | Markdown report output path. |
| `-SummaryLevel` | string | `detailed` | Report detail: `compact`, `summary`, `detailed`. |
| `-SummaryTitle` | string | exe / results file name | Heading for the Markdown report. |
| `-FailOnIgnored` | switch | | Treat ignored tests as failures. |
| `-AllowFailure` | switch | | Exit 0 on recorded test failures, once everything is published. |
| `-OutputFile` | string | | Structured JSON result file for CI integration. |
| `-RootPath` | string | current directory | Root used to discover configuration files. |
| `-OutputLevel` | string | `detailed` | Console verbosity: `detailed`, `summary`, `quiet`. |
| `-Json` | switch | | Emit the JSON result to stdout and suppress all other output. |
| `-ShowConfig` | switch | | Display merged configuration and exit. |
| `-ConfigFile` | string | | Explicit JSON configuration file path. |
| `-WhatIf` | switch | | Preview: run nothing and write nothing. |
| `-Confirm` | switch | | Prompt before running (not applied under `-Json`). |
| `-Version` | switch | | Display tool version and exit. |
| `-Format` | string | `text` | Output format for `-Version`: `text` or `json`. |

### `-Arguments` is a single string

Under `pwsh -File`, PowerShell reads an argument that starts with `-` as a
parameter name. Since every DUnitX option starts with `-`, an array parameter is
unusable there -- and a parameter binding failure **exits 0**, so it looks like
a pass. Pass the whole command line as one value instead:

```powershell
# Join the value to the parameter with a colon
pwsh -File source/delphi-test.ps1 -Execute MyApp.Tests.exe "-Arguments:--hidebanner --consolemode:Quiet"

# Or use the environment variable (what delphi-powershell-ci does)
$env:DELPHI_TEST_ARGS = '--hidebanner --consolemode:Quiet'
pwsh -File source/delphi-test.ps1 -Execute MyApp.Tests.exe
```

Dot-sourcing or `&`-invoking the script has no such restriction.

---

## Exit Codes

| Code | Meaning |
|------|---------|
| 0 | Success -- tests passed, or `-AllowFailure` was given |
| 1 | Unexpected error |
| 2 | Invalid arguments |
| 3 | Test executable not found |
| 4 | No usable test results -- missing, stale, unreadable, or incomplete results, or a timeout |
| 5 | One or more tests failed |
| 6 | No tests were executed |
| 7 | README badge not found, or found more than once |

`-AllowFailure` only converts code 5. A crash, a timeout, or missing results
still exit non-zero.

---

## Supported Result Formats

DUnitX ships two XML loggers that write anything, and both are supported. The
format is detected from the root element and reported as `format` in the JSON
result.

| Logger | Root element | Notes |
|--------|--------------|-------|
| `TDUnitXXMLNUnitFileLogger` | `<test-results>` | NUnit 2. `total` **excludes** ignored tests. |
| `TDUnitXXMLJUnitFileLogger` | `<testsuites>` | `tests` **includes** ignored tests; the root `time` is a real duration. |

(`DUnitX.Loggers.XML.xUnit` is an empty stub in DUnitX and emits nothing.)

---

## Badge

The badge state comes from the parsed counts:

| State | Colour | Message |
|-------|--------|---------|
| Everything passed | brightgreen | `293 passed` |
| Passed, some skipped | yellow | `291 passed, 2 ignored` |
| Any failure or error | red | `2 failed, 1 errored, 290 passed` |
| Results could not be confirmed | red | `error` |
| Results file absent | lightgrey | `no results` |
| Nothing ran | lightgrey | `no tests` |

Segment widths are measured per character and pinned with `textLength`, so a
long message is neither clipped nor over-padded.

```markdown
![DUnitX](docs/tests.svg)
```

With `-Badge docs/tests.json` the tool writes a
[Shields.io endpoint](https://shields.io/badges/endpoint-badge) document
instead, for a badge served dynamically from the repository:

```markdown
![DUnitX](https://img.shields.io/endpoint?url=https://raw.githubusercontent.com/OWNER/REPO/main/docs/tests.json)
```

### `-Readme`

`-Readme README.md` rewrites the URL of the one image whose alt text equals
`-BadgeLabel`, leaving everything else -- an enclosing link, the image title,
the BOM, the line endings, and every other badge -- untouched. Add the line once
by hand:

```markdown
![DUnitX](https://img.shields.io/badge/DUnitX-no%20results-lightgrey)
```

If the alt text is missing, or appears more than once, nothing is rewritten and
the tool exits 7 rather than guessing.

---

## Markdown Report

`-SummaryLevel` selects how much the report contains. Every level opens with the
verdict line and the totals table.

| Level | Contents |
|-------|----------|
| `compact` | Totals table only |
| `summary` | Totals table + each failed/errored test with its assertion message |
| `detailed` | The above, plus stack traces, a per-fixture rollup, and the ignored tests with their reasons |

The failure detail and the rollups are wrapped in `<details>` blocks, so the
report reads well both committed in a repository and pasted into a GitHub
Actions step summary. The footer carries no timestamp, and an unchanged badge or
report is not rewritten, so a committed artifact is not a diff on every run.

The report is written only when the results were read **and** reconciled: it is
per-test detail, and detail taken from a file that did not reconcile is worse
than no report at all.

---

## Configuration

Configuration files are loaded from multiple locations with increasing
priority. See [docs/configuration.md](docs/configuration.md) for details.

```
$HOME/delphi-test.json              (user-level defaults)
<RootPath>/delphi-test.json         (project-level, committed)
<RootPath>/delphi-test.local.json   (local overrides, gitignored)
-ConfigFile <path>                   (explicit CI override)
CLI parameters                       (highest priority)
```

```json
{
  "execute": "test/Win64/Release/MyProject.Tests.exe",
  "arguments": "--hidebanner --consolemode:Quiet",
  "badge": "docs/tests.svg",
  "summary": "docs/test-summary.md",
  "summaryLevel": "detailed",
  "timeoutSeconds": 300,
  "failOnIgnored": false,
  "allowFailure": false
}
```

---

## DUnitX Arguments Worth Knowing

`-Arguments` is forwarded verbatim to the test executable. The DUnitX console
runner options most relevant to CI:

| Argument | Effect |
|----------|--------|
| `--hidebanner` / `-b` | Hide the licence banner |
| `--consolemode:Off\|Quiet\|Verbose` / `-cm:` | Console mode |
| `--loglevel:Information\|Warning\|Error` / `-l:` | Log level |
| `--include:<categories>` / `--exclude:<categories>` | Category filters |
| `--run:<tests>` / `--runlist:<file>` | Run only the named tests |
| `--xmlfile:<path>` / `-xml:` | XML output path (prefer `-ResultsFile`, which is made absolute first) |

An `-xml:` supplied in `-Arguments` wins over `-ResultsFile`, since appending a
second one would be ambiguous.

Two things to know about the test project itself:

- It must register an XML logger (`TDUnitXXMLNUnitFileLogger` or the JUnit one).
  The standard DUnitX project template registers the NUnit one.
- A project built **without** the `CI` define calls `System.Readln` under
  `--exitbehavior:Pause`. Because `delphi-test` redirects the child's standard
  input, it also closes it, so that prompt returns immediately rather than
  blocking on a pipe that will never be written to.

---

## JSON Output

See [docs/json-output.md](docs/json-output.md) for the full result shape.

---

## Examples

```powershell
# Fail the build if anything is skipped as well as failed
pwsh -File source/delphi-test.ps1 -Execute test/Win64/Release/MyProject.Tests.exe -FailOnIgnored

# Publish the red badge but keep the pipeline going
pwsh -File source/delphi-test.ps1 -Execute test/Win64/Release/MyProject.Tests.exe -Badge docs/tests.svg -AllowFailure

# Machine-readable, nothing else on stdout
pwsh -File source/delphi-test.ps1 -ResultsFile test/Win64/Release/dunitx-results.xml -Json

# Structured result file for a CI wrapper to read back
pwsh -File source/delphi-test.ps1 -Execute test/Win64/Release/MyProject.Tests.exe -OutputFile result.json

# Preview without running or writing anything
pwsh -File source/delphi-test.ps1 -Execute test/Win64/Release/MyProject.Tests.exe -WhatIf

# Show merged configuration
pwsh -File source/delphi-test.ps1 -ShowConfig -Json

# Version info
pwsh -File source/delphi-test.ps1 -Version -Format json
```

---

## Running Tests

```powershell
# Requires: PowerShell 7+, Pester 5.7+, PSScriptAnalyzer
Install-Module Pester -MinimumVersion 5.7.0 -Force -Scope CurrentUser
Install-Module PSScriptAnalyzer -Force -Scope CurrentUser

pwsh tests/run-tests.ps1
```

The suite needs no Delphi toolchain. Parsing, badge, and report logic run
against the fixtures in `tests/pwsh/fixtures/`, which mirror real DUnitX output
(a BOM, a time of day on the assembly node, a `total` that excludes ignored
tests, a comma decimal separator, a truncated file, and the JUnit variant). The
`-Execute` path is covered with generated stub executables, which is what proves
the stale-results deletion, the stdin close, and the exit-code cross-check.

---

## Also Included In

The [Continuous-Delphi PowerShell CI module](https://github.com/continuous-delphi/delphi-powershell-ci)
bundles `delphi-test` as the `Test` pipeline action.

---

<br />

### `delphi-test` - a developer tool from Continuous Delphi

![continuous-delphi logo](https://continuous-delphi.github.io/assets/logos/continuous-delphi-480x270.png)

https://github.com/continuous-delphi
