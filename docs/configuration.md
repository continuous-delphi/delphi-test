# Configuration

`delphi-test` reads JSON configuration from several locations and merges them.
Nothing is required: every setting has a usable default and can be given on the
command line instead.

## Layers

Later layers win over earlier ones.

| # | Location | Purpose |
|---|----------|---------|
| 1 | `$HOME/delphi-test.json` | User-level defaults across all projects |
| 2 | Parent directories (opt-in, see below) | Monorepo-wide defaults |
| 3 | `<RootPath>/delphi-test.json` | Project defaults, committed |
| 4 | `<RootPath>/delphi-test.local.json` | Machine-local overrides, gitignored |
| 5 | `-ConfigFile <path>` | Explicit file, typically from CI |
| 6 | CLI parameters | Always win |

`<RootPath>` is the current directory unless `-RootPath` says otherwise. Use
`-ShowConfig` (optionally with `-Json`) to print the merged result and exit
without running anything.

## Merge Semantics

- **Scalars** -- last writer wins. `arguments` is a scalar: it is a raw command
  line, so a project config replaces the user-level value rather than extending
  it. There is no way to append to it, which is deliberate -- concatenating two
  partial command lines produces something neither layer asked for.
- **Arrays** -- appended and de-duplicated case-insensitively. No key is an
  array today; the behaviour is kept for forward compatibility with the sibling
  tools, which share this merge implementation.

## Keys

| Key | Type | CLI equivalent |
|-----|------|----------------|
| `execute` | string | `-Execute` |
| `resultsFile` | string | `-ResultsFile` |
| `arguments` | string | `-Arguments` (a raw command line, not an array) |
| `timeoutSeconds` | int | `-TimeoutSeconds` |
| `badge` | string | `-Badge` |
| `badgeLabel` | string | `-BadgeLabel` |
| `readme` | string | `-Readme` |
| `summary` | string | `-Summary` |
| `summaryLevel` | string | `-SummaryLevel` |
| `summaryTitle` | string | `-SummaryTitle` |
| `failOnIgnored` | bool | `-FailOnIgnored` |
| `allowFailure` | bool | `-AllowFailure` |
| `outputLevel` | string | `-OutputLevel` |
| `searchParentFolders` | bool | (no CLI equivalent) |

Relative paths resolve against the current directory, not the config file's
directory, and are made absolute before being used or handed to the test
executable.

## Example

`delphi-test.json` in a project root:

```json
{
  "execute": "test/Win64/Release/MyProject.Tests.exe",
  "arguments": "--hidebanner --consolemode:Quiet",
  "badge": "docs/tests.svg",
  "readme": "README.md",
  "summary": "docs/test-summary.md",
  "summaryLevel": "detailed",
  "timeoutSeconds": 300,
  "failOnIgnored": false,
  "allowFailure": false
}
```

With that in place, the whole run is:

```powershell
pwsh -File source/delphi-test.ps1
```

## Parent-Directory Traversal

Set `"searchParentFolders": true` to walk up from `<RootPath>` collecting a
`delphi-test.json` from each ancestor directory, applying them outermost-first
so the nearest one wins. A `"searchParentFolders": false` in an ancestor stops
the walk there -- useful for marking a monorepo boundary.

## Test Isolation

The `$HOME` layer is read through `DELPHI_TEST_HOME_OVERRIDE` when that
environment variable is set. The test suite points it at a temporary directory
so a developer's own `delphi-test.json` cannot change the result of a test run.
