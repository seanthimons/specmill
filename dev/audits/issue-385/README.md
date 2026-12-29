# Offline client certification and setup replay (#385)

The ordinary catalogue now gets executable tests for all four public wrappers
without writing a test, fixture, runner or service-policy entry. The frozen
AQS client gets the same two direct checks for **all 79 wrappers across 17
services**. Each public function runs against a recording helper and then
through its real transport against localhost. The [endpoint results](endpoints.csv)
list both outcomes and count every required case once.

## Work a maintainer still does

We repeated the [#375 walkthrough](../issue-375/walkthrough.md) with the
same schemas and verified the same offline GET method and full URL. The
catalogue uses an explicit example origin. AQS uses the schema's server.
After supplying package identity, authors review the origin, public names
and authentication policy. A new catalogue can accept the default grouping.
The first AQS blocker is a duplicate operation ID. Setup now points to
`apis/qa_annual_performance_evaluations.yml`, the `names` entry for
`GET /qaAnnualPerformanceEvaluations/byPQAO` and an available name.
An author has to decide which name to publish.

| Step | [v0.5.17 baseline](../issue-375/README.md) | Automatic tests |
|---|---|---|
| Prompted setup or scripted setup | 12 answers or none | Same, including declining live probes and lifecycle stubs |
| Catalogue edits after setup | Three files for one test | None |
| AQS default naming | One failed plan, one YAML value, three test-related files | Same YAML value changed at preview, zero failed plans, no test edits |
| AQS path naming | No collision, three test-related files | No collision or edits |
| Successful plan, apply and check cycles to the first passing suite | Two | One |
| Test evidence authored for the timed task | One fixed request expectation, its link and a runner | None |
| Direct wrapper coverage in that suite | One per client | 4/4 and 79/79 |

The earlier replay deliberately attempted a plan after preview. Acting on
the suggestion earlier avoided the retry. No run edited a generated R
function. Each new run also checked all results and then applied the same
policy again. The second apply changed no files. The explicit dry-run
comparison lives in the benchmark, separate from the generated tests.

**There were no unaided first-time observations.** The report that setup
felt like as much work as adapting a copied function remains an open
usability question. These scripts supply the answers, choose the public
names and use preinstalled tools. There were zero interactive documentation
lookups or retries during the five successful replays. Active human time,
learning, installation and manual scaffolding time are unmeasured. The
[quick start](../../../README.md), [getting started](../../../vignettes/specmill.Rmd)
and [testing guide](../../../vignettes/testing.Rmd) informed the scripts.

## Time spent waiting

Seconds elapsed from setup, rounded to one decimal. Each cell with an arrow
shows the baseline followed by the new workflow. The first request follows
generation and a check. The earlier suite ran one reviewed test. The new
suite ran every automatic case. The last two columns show the additional
verification checkpoints in the new workflow, also cumulative.

| Replay | Initialized | Wrappers written | First correct GET | Suite passed | Coverage verified | Stable reapply |
|---|---:|---:|---:|---:|---:|---:|
| Catalogue, prompted | 2.1 → 3.1 | 7.8 → 11.7 | 10.2 → 13.9 | 17.0 → 18.5 | 21.7 | 25.6 |
| Catalogue, scripted | 1.4 → 1.7 | 5.0 → 8.9 | 7.2 → 11.3 | 19.0 → 14.8 | 16.6 | 18.1 |
| AQS, prompted | 6.8 → 8.0 | 48.1 → 51.9 | 60.6 → 66.8 | 120.4 → 116.8 | 145.1 | 160.5 |
| AQS, scripted | 6.5 → 5.1 | 52.9 → 48.3 | 66.8 → 74.7 | 111.8 → 122.0 | 147.3 | 163.2 |
| AQS, scripted path names | 5.8 → 4.4 | 38.9 → 43.5 | 54.5 → 60.2 | 114.2 → 101.9 | 124.5 | 139.8 |

The first request took longer in all five initial replays. Time to a passing
suite moved in both directions. A second run of the reproduction commands
with a fresh installation after #392 reproduced the endpoint table byte
for byte. These were its cumulative times in seconds.

| Replay | First correct GET | Suite passed |
|---|---:|---:|
| Catalogue, prompted | 15.1 | 23.3 |
| Catalogue, scripted | 16.5 | 22.7 |
| AQS, prompted | 52.7 | 96.4 |
| AQS, scripted | 75.7 | 129.2 |
| AQS, scripted path names | 60.4 | 101.4 |

For prompted AQS, even the direction of the first-request comparison
changed. These few observations on a shared host with overlapping checks
cannot establish a speedup. The new runs include local validation for the
catalogue, previously bypassed, and start a separate R process for the
suite. Both versions exclude dependency setup, schema retrieval and hashing,
and starting the parent R process. Prompted runs include starting the
interactive child. Timing ends before package builds.

## What passed

| Client | Direct wrapper and HTTP pairs | Automatic cases | Shared references | Files under tests | Suite seconds | Installed assertions | Installed seconds | R CMD check |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| Catalogue, OpenAPI 3.0.3 | 4 | 25 | 2 | 3 (27,127 B) | 3.1 | 147 | 2.4 | OK |
| AQS, Swagger 2.0, path names | 79 | 1,802 | 143 | 19 (1,170,781 B) | 39.3 | 5,622 | 29.5 | OK |
| Catalogue after adopting the feature | 4 | 25 | 2 | 6 including reviewed files | 8.0 | 150 | 2.4 | OK |

Both sets of fresh runs had zero automatic review gaps, no authored
contracts, hook cases or cassettes, and no failed, skipped or warning
results. In the initial runs, the AQS test directory ranged from 1,156,349
to 1,170,781 bytes and the suite took 39.3 to 47.3 seconds.
References to shared behavior contribute no extra passes. Installed tests
and package checks ran with specmill absent from the client libraries,
using synthetic data and loopback HTTP.

### Existing client and maintenance

The disposable v0.5.17 client started with a manual page-three assertion,
a reviewed YAML request contract and its own runner. Generation with the old
policy preserved both tests. After adding test dependencies and setting
`automatic_tests: true`, one new HTTP test exposed the old helper's handling
of a literal percent escape (#391). An explicit, reviewed upgrade to the
current template retained its HTTP tests (#392). The runner, manual test,
reviewed YAML, generated contract and original provenance remained
byte-identical. All 27 cases passed, including both authored tests.

Deleting only `get_item wrapper vary language` caused the coverage gate to
name the missing case despite passing sibling tests and a complete earlier
result set. Restoring the original bytes cleared the generation check.
Another copy gained `GET /search` and a query filter on `GET /items`.
Explicitly pruning `POST /refresh` retired its wrapper, help, export and
automatic cases. The 26 automatic cases and both authored tests passed.
Adding an invalid response without a description then produced a read-only
plan pointing to `apis/default.yml`, `GET /invalid` and the missing property.
The report kept all five selected routes visible, with four eligible.

### What the schema cannot tell us

AQS still warns about 13 operations with no security declaration. A passing
request check verifies the chosen declaration. It cannot infer whether the
service actually requires a credential. The separate aqsually comparison
uses the [pinned client's policy](https://github.com/seanthimons/aqsually/tree/9b8b68f774c5a3f1077fdb8e571fa342afe58300/apis)
and its own dry-run smoke script. These inputs never enter the timed runs.

Path naming reproduced all 79 existing public names. We mapped the credential
source once, excluded the duplicate key argument on 76 routes and applied
12 reviewed corrections across the 15 affected service files. The sole
remaining warning was for the public availability route. All 1,802 cases
and 5,622 installed assertions passed again. The package check was OK and
also ran the pinned client's independent smoke test, including key rotation
and missing credentials on 76 wrappers. No registration or upstream traffic
was involved.

Two more local schemas make the limits visible. Petstore passed 87 cases,
including 19 direct wrapper checks and 11 direct HTTP checks. Eight additional
HTTP checks require reviewed authentication. The OpenAPI 3.1 stress fixture
passed 373 cases, including 43 wrapper and 43 HTTP checks, with eight input
variations left for review. It uses the same three reviewed defaults and
validation bypass as [the schema stress test](../../../tests/testthat/test-schema-stress.R).
Neither trial contributes to the timed comparison.

### Fault detection and follow-up

The [twelve seeded changes](../issue-382.md) each failed their designated
assertion. No seeded change survived. The unchanged and whitespace-only
controls passed. A deliberately wrong method introduced before rendering
left the generated tests byte-identical to the clean suite. The earlier
[#262 offline certification](../offline-tests-certification/README.md)
also passed with automatic cases alongside the reviewed Swagger YAML
fixtures, hooks and explicit localhost replay workflow. That separate
certification prepares its own recordings. None of the setup trials record.

- Keep path-derived names an explicit choice. Show authors the proposed
  public interface before asking them to accept it.
- Address [#264](https://github.com/seanthimons/specmill/issues/264) by
  previewing repeated credential and parameter conflicts together. Show
  affected routes before applying a reviewed change. A parameter name alone
  cannot establish that a route requires authentication.
- Time a fresh participant on one wrapper and then on all endpoints with
  equivalent checks. Track active decisions separately from waiting.
  Profile plan and report time on grouped clients before promising faster
  setup.

## Reproduce the checks

Use a Linux checkout with Bash, Git, R, the package dependencies and test
dependencies installed. Set `AQS_REPO` to a local clone of
[aqsually](https://github.com/seanthimons/aqsually). The commands read
committed inputs without touching that checkout or copying credentials.
The scripts require new output directories and leave logs in the temporary
workspace. Run from the specmill root.

```bash
set -euo pipefail
audit=dev/audits/issue-385
work=$(mktemp -d)
mkdir "$work"/{old,legacy,source,tools,pinned}
export PATH="$HOME/.cargo/bin:$PATH"
git archive 0a0b01025a826f6f68199e9c9fdc92880ac22abd | tar -x -C "$work/old"
git archive f92cbc1fb17d7b1347567e45adaae8059dec8662 | tar -x -C "$work/source"
R CMD INSTALL --library="$work/legacy" "$work/old"
R CMD INSTALL --library="$work/tools" "$work/source"
ref=9b8b68f774c5a3f1077fdb8e571fa342afe58300
git -C "$AQS_REPO" archive "$ref" apis schema/openapi.json tests/smoke.R |
  tar -x -C "$work/pinned"
export AQS_SCHEMA="$work/pinned/schema/openapi.json"
export R_LIBS="$work/tools"
for dataset in catalogue aqs; do
  for route in scripted prompted; do
    Rscript --vanilla "$audit/benchmark.R" "$dataset" "$route" "$work/$dataset-$route"
  done
done
Rscript --vanilla "$audit/benchmark.R" aqs path "$work/aqs-path"
bash "$audit/check-client.sh" "$work/catalogue-scripted" cataloguetrial
bash "$audit/check-client.sh" "$work/aqs-path" aqstrial
cat "$work/catalogue-scripted/endpoints.csv" > "$work/endpoints.csv"
tail -n +2 "$work/aqs-path/endpoints.csv" >> "$work/endpoints.csv"
diff -u "$audit/endpoints.csv" "$work/endpoints.csv"

R_LIBS="$work/legacy" Rscript --vanilla "$audit/legacy.R" "$work/upgrade"
Rscript --vanilla "$audit/adopt.R" "$work/upgrade" "$work/adopted"
bash "$audit/check-client.sh" "$work/adopted" adopttrial
Rscript --vanilla "$audit/lifecycle.R" "$work/adopted" "$work/changes"
Rscript --vanilla "$audit/parity.R" "$work/pinned" "$work/parity"
bash "$audit/check-client.sh" "$work/parity" aqsually
grep '^Offline auth checks passed' "$work/parity/aqsually.Rcheck/tests/smoke.Rout"
Rscript --vanilla "$audit/limits.R" "$work/limits"
Rscript --vanilla -e 'testthat::test_local(filter = "^automatic-(defects|http|sequence|variants|wrapper)$", stop_on_failure = TRUE)'
Rscript --vanilla -e 'testthat::test_local(filter = "^offline-certification$", stop_on_failure = TRUE)'
```

The initial timings used c148076. The subsequent helper-provenance change
in f92cbc1 affects upgrades. It leaves fresh clients' original templates
eligible. Both revisions still report 0.5.17 in DESCRIPTION before release.
The environment was Debian 13, R 4.6.1, testthat 3.3.2, callr 3.8.0,
httpuv 1.6.17, httr2 1.3.0, curl 8.2.0, withr 3.0.3, jsonlite 2.0.0,
vcr 2.1.0, pkgload 1.5.3, roxygen2 8.1.1, jsonvalidate 1.5.0, yaml
2.3.12 and yaml12 0.2.0.
