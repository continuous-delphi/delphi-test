# Changelog

All notable changes to this project will be documented in this file.

---

## [Unreleased]

---

## [0.1.5]

### Fixed

- Documentation corrections found by reviewing the docs against the code.
  `-Arguments` containing an `-xml:` was documented as winning over
  `-ResultsFile` unconditionally; that is true only when a test executable is
  being run, and the unqualified claim described behaviour the tool had
  deliberately stopped having. The result-format section still said "two
  loggers ... both are supported" above a three-row table, the test-fixture
  list predated the NUnit 3 fixtures, the badge table omitted the
  `-FailOnIgnored` state, and `docs/json-output.md` showed a stale version in
  two examples.

### Added

- Tests that compare the documentation against the code: every parameter in the
  README table, every exit-code constant, every key of a real JSON result
  (including `failures[]`), every recognised config key, and every supported
  root element. The docs had gone stale three times and each time it was found
  by reading rather than by anything failing.

---

## [0.1.4]

### Fixed

- The pre-commit hook exited 0 when the version bump failed, so an unbumped
  commit landed with `IncVer failed` printed above it. A shell script exits with
  the status of its last command, and the hook ended with `git add`. [#11](https://github.com/continuous-delphi/delphi-test/issues/11)
- A non-boolean `searchParentFolders` was ignored without a message, silently
  disabling parent-directory traversal and dropping every setting the ancestor
  configs would have contributed -- including a gate the author believes is
  active. It exits 2 now, as the documentation already claimed, and so does a
  non-boolean stop flag in an ancestor config. [#12](https://github.com/continuous-delphi/delphi-test/issues/12)
- `release.yml` shared a concurrency group with `ci.yml` on the default branch,
  both cancelling in progress. Tagging mid-CI cancelled the Windows PowerShell
  5.1 smoke step -- the only 5.1 check there is, and one the release job does not
  run -- and a push to `main` during a release cancelled the release. The release
  now has its own tag-keyed group and is never cancelled. [#13](https://github.com/continuous-delphi/delphi-test/issues/13)

---

## [0.1.3]

### Fixed

- The Windows PowerShell 5.1 CI gate failed whenever it passed. It deliberately
  runs fixtures that exit 4, 5 and 6, so `$LASTEXITCODE` was left non-zero and
  the Actions `pwsh` shell -- which appends `exit $LASTEXITCODE` -- turned that
  into the step's exit code. Every fixture reported `[ok]` and the step still
  went red. [#10](https://github.com/continuous-delphi/delphi-test/issues/10)

---

## [0.1.2]

Second review pass. Every finding was reproduced before its fix, and each fix
re-broken afterwards to confirm a named test fails.

### Fixed

- `$script:Version` collided with the `-Version` switch parameter, so every
  invocation threw before the body ran and 105 of 218 tests failed. The
  variable is `$script:ToolVersion` again and the pre-commit hook targets that
  name. [#1](https://github.com/continuous-delphi/delphi-test/issues/1)
- An `-xml:` argument from `DELPHI_TEST_ARGS` or a config `arguments` could
  redirect a report-only read, reporting a red run as green. It is now
  consulted only when a test executable is actually being run. [#2](https://github.com/continuous-delphi/delphi-test/issues/2)
- The NUnit 3 fixture was never committed, so a clean clone could not run the
  suite. Both new fixtures are tracked, and the suite now asserts every fixture
  on disk is committed and every referenced fixture exists. [#3](https://github.com/continuous-delphi/delphi-test/issues/3)
- NUnit 3 errors were counted as failures: DUnitX marks an error with
  `label="Error"` on a `result="Failed"`. The fixture also misrepresented this,
  so the cross-logger count test had been passing by coincidence.
  [#4](https://github.com/continuous-delphi/delphi-test/issues/4)
- NUnit 3 generic fixture names were truncated after the last dot, reporting
  `MyUnit.TListTest<System.Integer>` as `Integer>`. [#5](https://github.com/continuous-delphi/delphi-test/issues/5)
- Fixture names are disambiguated in the failure headings, the console summary
  and the JSON, not only in the per-fixture table; JUnit grouping is
  namespace-qualified and `failures[]` gains `fixtureKey`. [#6](https://github.com/continuous-delphi/delphi-test/issues/6)
- A non-boolean config value such as `"failOnIgnored": "yes"` was dropped in
  silence, leaving the gate off. It exits 2 now, and an unrecognised key warns
  by name. [#7](https://github.com/continuous-delphi/delphi-test/issues/7)
- A `-RootPath` that does not exist emits the result document like every other
  exit path, instead of printing nothing under `-Json`. [#8](https://github.com/continuous-delphi/delphi-test/issues/8)
- The comment-based help described two result formats after NUnit 3 was added.
  [#9](https://github.com/continuous-delphi/delphi-test/issues/9)

### Added

- `-IncludeTimes` puts measured durations back into the Markdown report. They
  are omitted by default so a committed report does not diff on every CI run.
- A `windows-latest` CI job running the suite under pwsh and smoke-testing
  every fixture under Windows PowerShell 5.1, which the pwsh-only Pester suite
  could not cover.
- NUnit 3 (`<test-run>`) result files, DUnitX's opt-in third XML format.

---

## [0.1.1]

- Added the pre-commit incver hook and `tools/configure-hooks.bat`.

---

## [0.1.0] - Unreleased

Initial release of `delphi-test`.

### Added

- Runs a DUnitX test executable under a timeout, with the child's standard input
  redirected and then closed. The close is required precisely because the
  redirect is: a `System.Readln` "press <Enter> to quit" prompt -- what a project
  built without the `CI` define emits under `--exitbehavior:Pause` -- would
  otherwise block on a pipe with no writer for the whole timeout.
- Parses both XML formats DUnitX emits: the NUnit 2 logger (`<test-results>`)
  and the JUnit logger (`<testsuites>`). Handles the quirks of each: a UTF-8
  BOM; an NUnit `total` that EXCLUDES ignored tests against a JUnit `tests` that
  includes them; a time of day rather than a duration on the NUnit assembly
  node; fixture names held on the enclosing `<test-suite>` for NUnit but on
  `testcase/@classname` for JUnit; a JUnit `<error>` whose CDATA is the stack
  trace while `<failure>`'s is the message; and `%.3f` times written with the
  machine's decimal separator.
- Decides the outcome from the parsed results rather than the process exit code.
  The previous results file is deleted before the run (with a last-write-time
  check as a fallback for a file that cannot be removed), the header is
  reconciled against the test-case nodes, a run that executed nothing fails, and
  a non-zero exit code with no recorded failure is itself an error.
- Loads results with DTD processing prohibited and no resolver. Measured: a bare
  `XmlDocument.Load` of a results file carrying an external entity in element
  text exfiltrated the referenced file's contents under Windows PowerShell 5.1,
  which this tool supports.
- `-Badge` writes an SVG badge sized per character and pinned with `textLength`,
  or a Shields.io endpoint JSON document, coloured from the parsed counts. It is
  published on every outcome, including `error` and `no results`, so a previous
  green badge cannot survive an unconfirmed run.
- `-Readme` repoints the Shields.io badge whose image alt text equals
  `-BadgeLabel`, preserving an enclosing link, the image title, the BOM, the
  line endings, and every other badge in the file.
- `-Summary` writes a Markdown report at `-SummaryLevel compact`, `summary`, or
  `detailed`, only when the results were read and reconciled.
- `-OutputFile` writes a structured JSON result for `delphi-powershell-ci` to
  read back; `-Json` emits the same document on stdout.
- `-FailOnIgnored` promotes ignored tests to failures; `-AllowFailure` exits 0
  on recorded test failures once everything has been published.
- Unchanged badges and reports are not rewritten, and the report footer carries
  no timestamp, so a committed artifact is not a diff on every CI run.
- Configuration hierarchy (`$HOME`, project, local, explicit `-ConfigFile`) with
  CLI parameters taking precedence, and `-ShowConfig`.
- Supplying `-ResultsFile` without `-Execute` reports on an existing results
  file without running anything.

### Notes

- `-Arguments` is a single raw command-line string, not an array. Under
  `pwsh -File` an array element that starts with `-` is read as a parameter
  name, and the resulting binding failure exits 0 -- which looks like a pass.
  `DELPHI_TEST_ARGS` carries the same value through the environment, matching
  the `DELPHI_COVERAGE_ARGS` convention already used by `delphi-powershell-ci`.

### Fixed

Findings from an external review of 0.1.0, each reproduced before being fixed
and each re-broken afterwards to confirm a test fails.

- **A config `execute` no longer hijacks a report-only run.** With
  `{"execute": ...}` in `delphi-test.json`, `-ResultsFile saved.xml` -- which is
  documented as running nothing -- ran the executable, DELETED `saved.xml` and
  overwrote it, reporting "4 passed" for a file that recorded 3 failures. Inputs
  are now taken from config only when the command line names none.
- **Windows PowerShell 5.1 works at all.** Hashtable input to
  `Measure-Object -Property` requires PowerShell 6, so reading any NUnit 2
  results file failed with "the value of argument Property is not valid" and
  every 5.1 run reported no usable results. Sums are now explicit loops, and CI
  gained a `windows-latest` job that exercises every fixture under
  `powershell.exe` -- the gap that let this through, since the Pester suite
  requires pwsh.
- **`-WhatIf` no longer discards the config file.** `Set-Variable` supports
  ShouldProcess, so under `-WhatIf` config values were not applied and a
  "What if: Set variable" line was printed -- onto stdout, ahead of the JSON
  document, defeating the ShouldProcess bypass that exists to prevent exactly
  that.
- **`DELPHI_TEST_ARGS` now outranks a config `arguments`.** The environment
  variable was only read when `-Arguments` was still empty, by which point the
  config had filled it, so a repo config silently replaced the arguments a CI
  wrapper passed in.
- **NUnit 3 results are parsed, not rejected.** DUnitX gained an opt-in
  `<test-run>` format upstream on 2026-12-11 (0b19b50); the parser rejected it
  and the documentation asserted it did not exist.
- **The report verdict matches the run.** Under `-FailOnIgnored` the run exited
  5 with a red badge while the report said PASSED. The badge message no longer
  reads "6 passed, 1 ignored" in red either.
- **An untrusted run replaces its report** with a short status note instead of
  leaving the previous verdict standing beside a red badge.
- **Durations are opt-in** (`-IncludeTimes`). They changed between identical
  runs, so a committed report diffed on every CI run -- the thing dropping the
  timestamp was meant to prevent. Times now render to a fixed 3 decimals, so a
  fast fixture reads `0.000 s` rather than a bare `0`.
- **Config paths resolve against `-RootPath`**, not the caller's directory, so
  `-RootPath other/project` no longer reports "executable not found" for a valid
  config.
- **A config file that exists but cannot be parsed exits 2** instead of warning
  and continuing with its settings silently dropped -- which could remove a
  `failOnIgnored` gate and turn a red run green. Out-of-range config values exit
  2 rather than 1.
- **Markdown escaping.** A generic fixture name such as
  `TListTest<System.Integer>` reached headings and table cells unescaped, so
  GitHub dropped `<System.Integer>` as an unknown tag; an assertion message
  containing a code fence ended the report's own fence early.
- `-Json` now emits the result document on every path, including invalid
  arguments, and warnings are redirected to stderr so they cannot precede it.
- `searchParentFolders` is read from the nearest layer that states a
  preference, so a project opting out is not overruled by the home config.
- Two fixtures sharing a class name in different units no longer merge into one
  row; grouping is namespace-qualified and the qualified name is displayed when
  the short one is ambiguous.
- `"-xml:C:\a b\r.xml"` quoted as a whole argument is recognised instead of
  having a second `-xml:` appended beside it.
- A README that is not valid UTF-8 reports as a README problem (exit 7) rather
  than an unexpected error (exit 1).
- The "stale file cannot be removed" test is skipped off Windows: it relies on a
  mandatory file lock, and on Linux -- especially as root -- the delete succeeds
  and the fallback never engages.

---

<br />
<br />

### `delphi-test` - a developer tool from Continuous Delphi

![continuous-delphi logo](https://continuous-delphi.github.io/assets/logos/continuous-delphi-480x270.png)

https://github.com/continuous-delphi
