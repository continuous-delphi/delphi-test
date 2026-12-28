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
| `includeTimes` | bool | `-IncludeTimes` |
| `failOnIgnored` | bool | `-FailOnIgnored` |
| `allowFailure` | bool | `-AllowFailure` |
| `outputLevel` | string | `-OutputLevel` |
| `searchParentFolders` | bool | (no CLI equivalent) |

Relative paths in a config file resolve against `<RootPath>` -- the project the
config describes -- and are made absolute before being used or handed to the
test executable. Relative paths on the COMMAND LINE resolve against the current
directory, because that is where the caller is standing. Treating the two alike
meant `-RootPath other/project` found the config and then looked for its
`execute` under the caller's directory, reporting "executable not found" for a
perfectly good config.

## Inputs Are Not Taken From Config Once The CLI Names One

`execute` and `resultsFile` do not merely configure a run, they decide WHICH run
happens. So once `-Execute` or `-ResultsFile` appears on the command line,
NEITHER is taken from config. Without that rule a config `execute` turned

```powershell
delphi-test.ps1 -ResultsFile saved.xml    # documented as running nothing
```

into a run that deleted `saved.xml` and overwrote it, reporting a pass for a
file that recorded failures.

Everything else -- badge, report, label, levels, timeout, gates -- still layers
normally under the CLI.

## Errors

A config file that is absent is fine. A config file that EXISTS but cannot be
parsed exits **2**. It used to warn and continue with the file's settings
silently dropped, which meant one stray comma could remove a `failOnIgnored`
gate and turn a red run green.

Values are validated too, with the same reasoning -- a setting that is present
but unusable must not be quietly discarded:

| Problem | Result |
|---------|--------|
| A value outside an allowed set (`summaryLevel`, `outputLevel`) | exit 2, naming the key and the allowed values |
| `timeoutSeconds` that is not a whole number in 1..2147483 | exit 2 |
| A non-boolean for a boolean key, e.g. `"failOnIgnored": "yes"` | exit 2 |
| A key the tool does not recognise, e.g. `failOnIgnore` | **warning** on stderr, run continues |

The unknown-key case is a warning rather than an error so that an older tool can
still read a config written for a newer one. But it is reported, because a
misspelled `failOnIgnore` is otherwise indistinguishable from an absent gate.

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

A non-boolean value exits 2, like every other boolean key -- including a
`searchParentFolders` in an ANCESTOR config, since a typo there would otherwise
silently fail to stop the walk.

The setting itself is read from the NEAREST layer that states a preference:
local, then project, then home. A project opting out is therefore not overruled
by a user's home config opting in, which is the way round every other setting
already worked.

## Test Isolation

The `$HOME` layer is read through `DELPHI_TEST_HOME_OVERRIDE` when that
environment variable is set. The test suite points it at a temporary directory
so a developer's own `delphi-test.json` cannot change the result of a test run.
