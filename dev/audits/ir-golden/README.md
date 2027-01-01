# OpenAPI importer golden baseline

The original reference for [#229](https://github.com/seanthimons/specmill/issues/229)
used the #228 IR contract on `v0.2.5`. The current reference is the reviewed
generator at `bcdfb18` for [#400](https://github.com/seanthimons/specmill/issues/400).

`manifest.csv` records 485 SHA-256 hashes across seven fixture variants,
all four API documents shipped under `inst/`, a synthetic Swagger 2 YAML
fixture, its JSON equivalent, and a YAML equivalent of the catalogue fixture.
Origin metadata, validation metaschemas and IR examples are not API documents.
The harness checks coverage of shipped documents and verifies that conversion
preserves both equivalent documents, including booleans and singleton arrays.

The baseline includes operation records, unsupported-operation and transport
metadata, validation reports, schema/operation comparisons, unfiltered generation
diagnostics and inventory, and generated client files. Client files include
wrappers, help, exports, configuration, helpers, schemas, ownership metadata
and automatic offline tests.
Each fixture uses a fresh client; generation sends no HTTP requests. No request
contracts are configured, so this baseline does not certify generated contract
tests. A separate referenced-contract provenance baseline protects the raw
reference digests retained for [#279](https://github.com/seanthimons/specmill/issues/279).

## Reproduce

Put Air 0.12.0 on `PATH` and run these checks from an interactive R session at the
repository root. Air formats the generated client files before hashing.

```r
source('dev/check_golden_output.R')
check_golden_output()
source('dev/check_registry_output.R')
check_registry_output()
```

`pkgload::load_all()` loads this checkout, so an older installed package cannot
silently supply the reference behavior. Each check takes two fresh snapshots
and compares them with each other and the baseline. The golden check also
exercises changed, removed, added and duplicate artifact detection. The registry
check verifies the importer provenance described below.

Source `dev/golden_output.R` and use `golden_snapshot(keep = 'artifacts/golden-current')`
to retain normalized artifacts for inspection. Use a fresh output directory
since retained artifacts are not automatically cleaned. `golden_compare()` returns
the differing keys and their expected and actual hashes.

Only regenerate the baseline on an explicitly reviewed reference revision.

```r
source('dev/golden_output.R')
golden_write_baseline()
```

The reference used Linux, R 4.6.2, Air 0.12.0, jsonlite 2.1.0, yaml12 0.2.0,
roxygen2 8.1.0, jsonvalidate 1.5.0 and pkgload 1.5.3. Inspect differences after
dependency updates before accepting a new baseline.

## Existing blockers

Raw parsing and generation plans are captured without filtering. Applying the
client configuration uses these exact exclusions; newly failing operations
cause generation to fail instead of silently shrinking the generated client:

- Classifier: `POST /v1/sandbox/classify`, `POST /v1/classify`,
  `POST /v1/classify/batch`, and `POST /` use unsupported `propertyNames`.
- Natural products: `GET /chem/tanimoto` has string defaults for integer query
  parameters `nBits` and `radius`; `GET /depict/2D_enhanced` has an empty query
  default for `arrow` that the transport rejects.

Generation uses `validation = FALSE` so source-validation failures do not prevent
capturing the generator's existing behavior. Separate, unfiltered validation
reports are still part of the manifest. These exclusions are harness policy,
not changes to the shipped schemas or automatic fixes for their contracts.

## Normalization

Client text is hashed as bytes, preserving whitespace, line endings and final
newlines. Temporary roots and fixture source paths become stable placeholders.
Only the manifest's toolkit version, the LICENSE copyright year and its derived
ownership/input hashes, and the validation report's validator version are
masked. Source hashes and schema values remain covered. Binary files are hashed
through a lossless hexadecimal representation. The manifest holds hashes only;
keep full artifacts to inspect a mismatch.

The harness is development tooling under `dev/`, excluded from package builds.
It complements the full package check required for the later importer refactor.

## Referenced-contract provenance

`provenance.csv` freezes 102 operation reference digests captured before the
native reference accessors moved into the importer. Rebasing that reference
onto `main` at `v0.2.5` left all 102 digests unchanged. It covers the
same seven fixtures, including unsupported operations. Do not regenerate it
after a reader migration merely to accept a mismatch.

```r
source('dev/check_ir_provenance.R')
check_ir_provenance()
```

This protects the referenced-schema portion of cassette provenance. The ordinary
package tests continue to cover recorded request and response review.

## Registry provenance (#230)

The reference includes the `importers` object in all seven ownership manifests.
`check_registry_output()` first checks the complete bytes against the baseline.
It verifies that each importer matches the schema inventory, source format and
importer version. It then removes only the provenance object from the serialized
bytes, compares the remaining data with the original manifest minus that object,
and requires that exactly the seven manifest hashes change.

## Review history

The previous baseline at `9a7d31f` included the OAuth sign-in changes from #4
in four fixtures. Its manifest hashes excluded registry provenance. Replaying
the intervening changes through `dc1d6e7` (v0.5.18) accounted for 183 changed
hashes and 53 new artifacts, with no removals.

- #328, #335 and #346 changed wrapper layout, throttling, batching, retry
  behavior, integer identifiers, dependencies and request helper records.
- #362, #364 and #365 added client status helpers, author checks, exports,
  configuration and help.
- #363 added parameter inventories and body locations and fields. #368 added
  declared summaries to all 102 operation records. #370 added body media
  examples to five records.
- #373 added query baseline metadata to ownership manifests.
- #394 added 18 automatic service test files, seven shared runners and seven
  test entry points. It also updated dependencies, setup scripts, configuration,
  literal path escaping and authentication helpers.

Against that release, #393, #398 and #399 changed 120 client artifacts.
The first 113 at `08e209d` cover formatted wrappers, helpers, scripts and
automatic tests, lint fixes, earlier required-body checks and the resulting
configuration and ownership records. At `bcdfb18`, seven automatic test helpers
also pin the package recording flag separately from the transport option
prefix. Only those helpers and their seven ownership manifests differed from
the first review. The artifact keys, operation records, validation results
and 102 referenced contract digests stayed unchanged.
