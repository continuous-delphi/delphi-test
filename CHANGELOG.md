# Changelog

All notable changes to this project will be documented in this file.

---

## [Unreleased]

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

<br />
<br />

### `delphi-test` - a developer tool from Continuous Delphi

![continuous-delphi logo](https://continuous-delphi.github.io/assets/logos/continuous-delphi-480x270.png)

https://github.com/continuous-delphi
