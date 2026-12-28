# JSON Output

When `-Json` is active, `delphi-test` emits a single JSON object to standard
output and suppresses all other text. `-OutputFile <path>` writes the same
document to a file for CI integration; both can be used at once.

## Output Shape

```json
{
  "ok": false,
  "tool": { "name": "delphi-test", "version": "0.1.4" },
  "status": "failing",
  "mode": "Execute",
  "format": "NUnit2",
  "execute": "C:\\proj\\test\\Win64\\Release\\MyProject.Tests.exe",
  "resultsFile": "C:\\proj\\test\\Win64\\Release\\dunitx-results.xml",
  "exitCode": 1,
  "total": 293,
  "passed": 290,
  "failed": 2,
  "errors": 1,
  "ignored": 0,
  "executed": 293,
  "passRate": 98.98,
  "durationSeconds": 0.218,
  "elapsedSeconds": 1.412,
  "fixtureCount": 19,
  "failures": [
    {
      "fixture": "TAsmBodyTests",
      "fixtureKey": "Test.Delphi.Lexer.TAsmBodyTests",
      "name": "BodyText_IsExact",
      "result": "Failure",
      "message": "Expected <begin x end> but got <begin x>",
      "stackTrace": "Test.Delphi.Lexer.AsmBody.pas:142"
    }
  ],
  "badge": "C:\\proj\\docs\\tests.svg",
  "readme": "",
  "summary": "C:\\proj\\docs\\test-summary.md",
  "message": "2 failed, 1 errored, 290 passed",
  "error": "3 of 293 tests failed"
}
```

Every key is always present, including on the failure paths. The CI module runs
under `Set-StrictMode -Version Latest`, where a missing property throws at the
point it is read rather than where it was omitted, so the document is never
emitted partially populated.

## Fields

| Field | Type | Description |
|-------|------|-------------|
| `ok` | bool | `true` when the run exited 0. Honours `-FailOnIgnored` and `-AllowFailure`. |
| `tool` | object | `{ name, version }` |
| `status` | string | `passing`, `failing`, `notests`, `noresults`, `error`, or `whatif` |
| `mode` | string | `Execute`, `Report (no run)`, or `WhatIf (no changes)` |
| `format` | string | `NUnit2`, `NUnit3` or `JUnit`; `null` when nothing was read |
| `execute` | string | Absolute path of the test executable, or `""` in report mode |
| `resultsFile` | string | Absolute path of the results file |
| `exitCode` | int | Exit code the test executable reported. **Informational only.** |
| `total` | int | Test cases in the results file, including ignored |
| `passed` | int | Results of `Success` |
| `failed` | int | Results of `Failure` |
| `errors` | int | Errors, warnings, and anything DUnitX did not map to a known result string. Under NUnit 3 an error is `result="Failed" label="Error"`, so the label is what separates it from a plain failure. |
| `ignored` | int | Ignored / skipped tests |
| `executed` | int | `total - ignored` |
| `passRate` | double | `passed / executed * 100`, to 2 decimal places |
| `durationSeconds` | double | Test time: the fixture rollup for NUnit 2, the root duration for NUnit 3 and JUnit |
| `elapsedSeconds` | double | Wall-clock time of the process run; `0` in report mode |
| `fixtureCount` | int | Distinct fixtures in the results |
| `failures` | array | One entry per failed or errored test. Ignored tests are not listed. Each carries `fixture` (the displayed name, qualified when ambiguous), `fixtureKey` (always qualified), `name`, `result`, `message` and `stackTrace`. |
| `badge` | string | Absolute path of the badge, or `""` |
| `readme` | string | Absolute path of the README, or `""` |
| `summary` | string | Absolute path of the Markdown report, or `""` |
| `message` | string | The badge message, e.g. `293 passed` or `no results` |
| `error` | string | The diagnostic when something went wrong, otherwise `null` |

### `status` vs `ok`

`status` is the verdict on the run; `ok` is the verdict on the process. They
come apart under `-AllowFailure`, which exits 0 on a failing run:

```json
{ "ok": true, "status": "failing", "failed": 3 }
```

### Why `exitCode` is informational

A DUnitX executable that rejects its command line prints a usage error and exits
**0** without running anything, so a successful-looking exit code is not
evidence that any test ran. `ok` is therefore derived from the parsed results.
`exitCode` is reported so a disagreement is visible -- and a non-zero exit code
with no recorded failure is itself treated as an error (status `error`, exit
code 4).

## Error Cases

The result document is emitted for **every** outcome, because a consumer needs
the reason more than it needs a bare exit code. Measured behaviour per exit
code:

| Exit | `-Json` on stdout | `-OutputFile` written | `status` |
|-----:|-------------------|-----------------------|----------|
| 0 | yes | yes | `passing`, or `failing` under `-AllowFailure`, or `whatif` |
| 5 | yes | yes | `failing` |
| 6 | yes | yes | `notests` |
| 4 | yes | yes | `error`, or `noresults` when the file was simply absent |
| 3 | yes | yes | `error` |
| 2 | yes | yes | `error` |
| 1 | yes | yes | `error` |

Exit 2 covers bad arguments, an unparseable or invalid config, and a `-RootPath`
that does not exist. The diagnostic also goes to stderr in every failing case.
Under `-WhatIf` nothing is written to disk, including `-OutputFile`; the
document appears on stdout only.

Callers should branch on the exit code first, then read `status` for detail.

Nothing else is ever written to stdout under `-Json`. Warnings are redirected to
stderr rather than dropped, because in a redirected child process the host's
warning output shares the stdout handle and would otherwise arrive stapled to
the front of the document.

## `-Version -Format json`

The version shown in these examples is illustrative: the pre-commit hook bumps
the patch number on every commit, so the live value is whatever
`delphi-test.ps1 -Version` reports.

```json
{ "ok": true, "command": "version", "tool": { "name": "delphi-test", "version": "0.1.4" } }
```
