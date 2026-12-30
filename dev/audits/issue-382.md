# Which defects do the generated tests detect?

Run the regression from the specmill checkout with the test dependencies installed.

```r
testthat::test_local(
  filter = '^automatic-(defects|http|sequence|variants|wrapper)$',
  stop_on_failure = TRUE
)
```

The tests create temporary clients from the bundled catalogue and fixed
two-input, paging and batching schemas. Each clean suite must pass first.
The four-route catalogue ran 25 distinct cases in the baseline, the untouched
rerun and the spacing-only edit. The comparison uses the service, public
wrapper, layer, case and the failed assertion. A skipped case, an exception
or a failure in a different assertion cannot satisfy it.

The test names below omit the common `automatic autotrial` prefix.
Each row names at least one required failure. A single change may also affect
other checks on the same operation.

| Seeded change | Required failing case | Assertion |
|---|---|---|
| Wrong route | `get_item wrapper request` | Helper arguments |
| GET rendered as POST | `get_item wrapper request`, `get_item http request` | Helper arguments and observed HTTP method |
| Swapped string arguments | `pair wrapper vary left`, `pair wrapper vary right` | Independently varied arguments |
| Fixed language at English | `get_item wrapper vary language` | Query language |
| Helper removed query fields | `get_item http request`, `list_items http request` | Query pairs at the server |
| Encoded slash changed to a path separator | `get_item http escape item_id` | Escaped path at the server |
| Literal `%2F` collapsed into an encoded slash (#391) | `get_item http escape item_id` | Distinct `%252F` and `%2F` in one path segment |
| Duplicate helper invocation | `get_item wrapper request` | Exactly one captured call |
| Returned NULL after sending | `get_item wrapper request` | Returned sentinel |
| Paging stopped after one page | `pages pagination pages` | Request count |
| Split one item too late | `bulk batch over` | Request count |
| Reversed combined records | `bulk batch over` | Public result |

The method defect changes the operation passed to the renderer **before**
it produces the wrapper. A separate reference calls `get_item('ref/id', 'fr')`
and checks GET, the literal route template and both named arguments. The
defective client really sends POST to that recorder. The generated test files
match the clean client's byte for byte.

All other changes edit a single line in the disposable client. The harness
parses it, runs the generated tests in a fresh R process, verifies the test
tree's checksums and restores the original source bytes. These regressions run
in specmill's package check. Client packages receive no mutation tooling.
The examples establish sensitivity to these particular defects. They cannot
establish that a shared source declaration is correct or that a live API agrees.
