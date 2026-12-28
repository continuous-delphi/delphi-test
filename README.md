# delphi-test

![delphi-test logo](https://continuous-delphi.github.io/assets/logos/delphi-test-480x270.png)

<!-- Badges -->
[![Delphi](https://img.shields.io/badge/delphi-red)](https://www.embarcadero.com/products/delphi)
[![CI](https://github.com/continuous-delphi/delphi-test/actions/workflows/ci.yml/badge.svg)](https://github.com/continuous-delphi/delphi-test/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)
[![Continuous Delphi](https://img.shields.io/badge/org-continuous--delphi-red)](https://github.com/continuous-delphi)


A PowerShell utility that runs a DUnitX test executable, reads the XML results
it produces, and turns the run into CI artifacts: a console summary, a README
badge, a Markdown report, and a structured JSON result.

Designed for use as a standalone command or as a bundled tool inside
[delphi-powershell-ci](https://github.com/continuous-delphi/delphi-powershell-ci).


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
| `-IncludeTimes` | switch | | Put measured durations in the Markdown report. Off by default so a committed report does not diff on every run. |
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

Precedence is **`-Arguments` > `DELPHI_TEST_ARGS` > config `arguments`**. The
environment variable outranks the config deliberately: it is how a CI wrapper
hands pipeline arguments to the tool, and a `delphi-test.json` in the repo must
not silently replace them.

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

DUnitX has two XML logger classes that write anything, and between them they
emit three formats. All three are supported. The format is detected from the
root element and reported as `format` in the JSON result.

| Logger | Root element | Notes |
|--------|--------------|-------|
| `TDUnitXXMLNUnitFileLogger` | `<test-results>` | NUnit 2, the DUnitX default. `total` **excludes** ignored tests. |
| `TDUnitXXMLNUnitFileLogger` with `TDUnitXNUnitFormat.NUnit3` | `<test-run>` | Opt-in, added upstream 2026-12-11. Different result words (`Passed`/`Failed`/`Warning`/`Skipped`), `duration` rather than `time`, and `total` **includes** skipped. A `Warning` counts as an error, matching DUnitX's own `NUnit3SuiteResult`. |
| `TDUnitXXMLJUnitFileLogger` | `<testsuites>` | `tests` **includes** ignored tests; the root `time` is a real duration. |

(`DUnitX.Loggers.XML.xUnit` is a stub in DUnitX and emits nothing.)

---

## Badge

The badge state comes from the parsed counts:

| State | Colour | Message |
|-------|--------|---------|
| Everything passed | brightgreen | `293 passed` |
| Passed, some skipped | yellow | `291 passed, 2 ignored` |
| Any failure or error | red | `2 failed, 1 errored, 290 passed` |
| Passed, some skipped, under `-FailOnIgnored` | red | `291 passed, 2 ignored (failed)` |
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
Actions step summary. The footer carries no timestamp and, unless you pass
`-IncludeTimes`, no durations either -- anything that differs between two
identical runs makes every CI run a diff, and a duration near a rounding
boundary does exactly that. Together with the unchanged-file check, that keeps a
committed report stable.

The verdict line comes from the run's real status, so `-FailOnIgnored` produces
a report headed **FAILED** rather than one headed PASSED beside a red badge.

When the results could **not** be read and reconciled, the report is replaced
by a short status note carrying the verdict and the reason, and no per-test
detail. Leaving the previous report in place would keep asserting a verdict the
run no longer supports; filling it from a file that did not reconcile would be
worse still.

Generic fixture names are escaped: `TListTest<System.Integer>` survives
rendering instead of losing `<System.Integer>` to GitHub's HTML sanitiser, and
an assertion message containing its own code fence does not end the report's
fence early.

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
  "includeTimes": false,
  "timeoutSeconds": 300,
  "failOnIgnored": false,
  "allowFailure": false
}
```

Paths in a config file resolve against `-RootPath` (the project the config
describes), while paths on the command line resolve against the current
directory. A config that exists but cannot be parsed, or that carries an
out-of-range value, exits 2 rather than being silently ignored.

`execute` and `resultsFile` decide *which* run happens, so they are only taken
from config when the command line named no input at all. Otherwise a config
`execute` could turn `-ResultsFile saved.xml` -- documented as running nothing
-- into a run that overwrites `saved.xml`.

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

An `-xml:` supplied in `-Arguments` wins over `-ResultsFile` **when a test
executable is being run**, since appending a second one would be ambiguous. In
report-only mode there is no child process for it to act on, so `-ResultsFile`
decides which file is read and the stray `-xml:` is reported as ignored --
otherwise a config `arguments` could silently redirect a read to a file that
happens to be green.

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
against the fixtures in `tests/pwsh/fixtures/`, which mirror real DUnitX output:
a BOM, a time of day on the assembly node, a `total` that excludes ignored tests,
a comma decimal separator, a truncated file, the JUnit and NUnit 3 variants, every
NUnit 3 result/label combination, and one foreign runner's output that must be
rejected. The `-Execute` path is covered with generated stub executables, which is
what proves the stale-results deletion, the stdin close, and the exit-code
cross-check.

Windows PowerShell 5.1 is a supported host but cannot run the suite, which needs
Pester 5.7. CI covers it with a separate `windows-latest` job that runs every
fixture under `powershell.exe` and compares the exit code, status and counts --
added after 5.1 was found to be broken for every NUnit 2 file while the pwsh-only
suite stayed green.

---

<br />

## Continuous-Delphi

This tool is part of the [Continuous-Delphi](https://github.com/continuous-delphi)
ecosystem, focused on strengthening Delphi's continued success.

![continuous-delphi logo](https://continuous-delphi.github.io/assets/logos/continuous-delphi-480x270.png)

