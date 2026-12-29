# From a local schema to a tested client (#375)

**The repetitive part of rebuilding aqsually was expressing two policies across
76 routes.** Path-based naming reproduced all 79 public endpoint names. With the
reviewed authentication policy in YAML, a fresh installation passed aqsually's
own offline smoke checks without editing a single R function.

These are scripted observations of package **authoring**. We have one qualitative
report that setup felt comparable to copying a generic function and adapting it.
We have no unaided first-time timings or equivalent manual build. Neither the
effort comparison nor the time to learn the policy follows from machine runtime.

## Work the author sees

| Stage | Four-route catalogue | AQS with 79 routes in 17 tags |
|---|---|---|
| Setup | 12 responses to prompts, or preview and initialize | Same, with a longer review of proposed names and security |
| Schema decisions | Four missing-tag notices, accepted the default group | One duplicate ID affects two routes. One failed plan and one YAML value changed on the default path |
| Optional naming | Keep the proposed names | Scripted `naming = 'path'` with snake case avoids the failed plan and edit |
| First correct request | GET item with ID and language | GET public service availability, no key |
| First persistent wrapper test | One fixture, one service YAML entry, one runner | Same three files, even for the public zero-argument wrapper |
| Matching an existing release | Outside the task | One credential mapping and two repeated operation patterns across 15 service files |

The prompt count includes schema and destination, six metadata answers, base
URL, probe selection, confirmation and lifecycle choice. Enter accepts no
probes. We declined lifecycle stubs. Scripted runs had zero prompts, with
the answers already supplied in code. None of the runs required edits to a
generated wrapper or request helper.

With the default naming strategy, both AQS paths deliberately attempted a
plan before fixing the collision reported in the preview. The two
`qaAnnualPerformanceEvaluations` routes by site and by PQAO share an ID.
We changed just the `byPQAO` name in the relevant service file. An author
acting on the preview can avoid that failed attempt. Path naming is a public
API decision and may be inappropriate when preserving an existing interface.

The baseline follows the [getting-started guide](../../../vignettes/specmill.Rmd)
through plan, apply and check. To check the real prepared URL as well as the
wrapper, it sources the client files with dry-run mode enabled. Two early AQS
trials failed here because the harness omitted `R/api_auth.R`. Even this public
wrapper passes an empty authentication list. Loading the auth helper fixed the
harness without changing the client. The guide's catalogue recorder replaces
the helper and does not encounter this problem.

The [testing guide](../../../vignettes/testing.Rmd) adds a second plan, apply
and check cycle. We wrote an RDS fixture with expected arguments including
request controls, server metadata and, for AQS, the empty authentication list.
We linked the fixture in the service YAML, wrote `tests/testthat.R` and ran
`testthat::test_local()`. Each passing test checks both the recorded helper call
and a synthetic return value. It covers **one** endpoint. It says nothing
about live acceptance or the correctness of scientific results.

Five documentation references informed this replay. Besides the two guides,
we used [troubleshooting](../../../vignettes/troubleshooting.Rmd) for collisions,
[configuration](../../../vignettes/configuration.Rmd) for path naming and
authentication, and the [README](../../../README.md) for dry-run controls.
These are references used to prepare the exercise. A first-time author's
lookup count, active time and retries are unknown.

## Machine timings

Elapsed seconds from the start of setup, cumulative. Each row is one successful
offline replay with prewritten answers. The "request" checkpoint follows the
first generation check. The last column includes writing the fixture and
runner, repeating generation and executing testthat.

| Input and setup | Initialized | Wrappers written | Request verified | Test passed |
|---|---:|---:|---:|---:|
| Catalogue, prompted | 2.1 | 7.8 | 10.2 | 17.0 |
| Catalogue, scripted | 1.4 | 5.0 | 7.2 | 19.0 |
| AQS, prompted | 6.8 | 48.1 | 60.6 | 120.4 |
| AQS, scripted | 6.5 | 52.9 | 66.8 | 111.8 |
| AQS, scripted with path names | 5.8 | 38.9 | 54.5 | 114.2 |

The isolated install of specmill 0.5.17 took 19.3 seconds with dependencies
already available. It is excluded from the rows above, as are schema retrieval,
starting the parent R process and checking input digests. Prompted runs include
starting the interactive child. Some AQS runs overlapped on a shared host.
The times illustrate waiting on this host. A separate
catalogue prompted run took 31.5 seconds, illustrating that variability.

Recorded on Debian 13 with R 4.6.1, testthat 3.3.2, httr2 1.3.0, roxygen2
8.1.1, pkgload 1.5.3, yaml 2.3.12 and jsonvalidate 1.5.0. Dependencies
were already installed, so first-time dependency installation is unmeasured.

## Reproduce the baseline

Start in a specmill clone containing this audit. Use Bash on Linux with the
package dependencies and testthat, pkgload, httr2, curl and withr installed.
Set `AQS_REPO` to a local clone of
[aqsually at the frozen revision](https://github.com/seanthimons/aqsually/tree/9b8b68f774c5a3f1077fdb8e571fa342afe58300).
The replay reads only a committed schema. No environment files, client code,
tests or existing configuration enter the timed task. The script checks both
schema hashes and the installed version.

```bash
set -eu
work=$(mktemp -d)
mkdir "$work/tools" "$work/lib"
git archive 0a0b01025a826f6f68199e9c9fdc92880ac22abd | tar -x -C "$work/tools"
ref=9b8b68f774c5a3f1077fdb8e571fa342afe58300
export AQS_SCHEMA="$work/aqs.json"
git -C "$AQS_REPO" show "$ref:schema/openapi.json" > "$AQS_SCHEMA"
export PATH="$HOME/.cargo/bin:$PATH"
export R_LIBS="$work/lib${R_LIBS:+:$R_LIBS}"
time R CMD INSTALL --library="$work/lib" "$work/tools"
for dataset in catalogue aqs; do
  for route in prompted scripted; do
    Rscript --vanilla dev/audits/issue-375/benchmark.R "$dataset" "$route"
  done
done
Rscript --vanilla dev/audits/issue-375/benchmark.R aqs path
```

Each invocation uses an unused temporary destination and removes it on exit.
The prompted run feeds fixed answers to a real interactive R process. The
scripted run previews configuration and initializes with snake case. Both use
local validation for AQS and the guide's explicit validation bypass only for
the catalogue. The final run varies the naming policy. An unexpected collision,
route count, generation error, different URL, skipped test or failed assertion
stops the replay. Retain the `elapsed` lines. Remove the temporary working
directory when done.

## Separate check against aqsually

The [released client's policy](https://github.com/seanthimons/aqsually/tree/9b8b68f774c5a3f1077fdb8e571fa342afe58300/apis)
was an input only for this comparison. To repeat it, initialize a fresh
package named `aqsually` with the same schema, `naming = 'path'` and
`name_case = 'snake_case'`. Compare the `names` maps by method and path with
the pinned service files. Keep the fresh scaffolding. Set
`authentication.aqs_api_auth` to the environment variable name `AQS_KEY`
in `specmill.yml` and transfer only the nonempty `operations` maps from the
pinned service YAML. Apply generation with validation enabled. Install into
a temporary library and run the pinned
[offline smoke test](https://github.com/seanthimons/aqsually/blob/9b8b68f774c5a3f1077fdb8e571fa342afe58300/tests/smoke.R)
with that library first. It supplies synthetic values and does not register
an account or contact AQS.

| Reviewed operation policy | Routes |
|---|---:|
| Exclude the duplicate query `key` argument | 64 |
| Same exclusion plus a missing security requirement | 12 |
| No operation override | 3 |

For example, with a dummy credential in the configured environment variable,
calling the default `listStates(email = 'offline@example.org')` failed because
the explicit `key` argument was missing. The rebuilt `list_states()` prepared
a request with only the email supplied and the dummy key supplied by the
helper. The naming choice and the credential policy are independent.

We confirmed 79 matching names and 76 passing credential-bearing wrapper
checks, including key rotation and missing-key failures. The schema warning
about 13 operations without security shrank to the public availability route
after the corrections. These are 76 applications of two patterns. They do
not imply 76 independent decisions, keystrokes or observed manual edits.
The agreement of the older client's smoke test does not certify every wrapper
or justify guessing security requirements from a parameter's spelling.

## What to compare at #385

- Repeat the same tasks with these frozen inputs and [observation sheet](walkthrough.md).
  Preserve the old script as the baseline. Use the new default workflow for
  the comparison, including its generated tests. Count zero manual fixture,
  runner and test declaration edits as success for the ordinary catalogue.
- Measure active author work and machine waiting separately. Record the first
  correct request and executed test, the number of routes actually exercised,
  failed attempts, prompts, documentation lookups and distinct files changed.
  A green generation check alone cannot finish the task.
- Prioritize generating the runner and ordinary request cases, previewing
  path-derived names at a collision, and showing the affected routes for each
  repeated policy before applying it. Keep public naming, credential sources,
  missing security requirements and domain expectations under author review.
  The overlapping credential question is tracked in #264.
- For a fair copy-and-paste comparison, time a single wrapper separately from
  delivering all routes with help, validation, tests and a repeatable update.
  Compare equivalent outputs and require the same offline checks in each path.
