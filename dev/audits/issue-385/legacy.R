# Run once with the release used by #375. Keep an independently reviewed
# contract, an ordinary package test and a client-owned runner.
legacy_client <- function(work) {
  stopifnot(dir.create(work))
  root <- file.path(work, 'adopttrial')
  specmill::initialize_client(
    root,
    system.file('catalogue/schema.json', package = 'specmill', mustWork = TRUE),
    package = 'adopttrial',
    title = 'Catalogue Adoption Trial',
    author = list(
      given = 'Example',
      family = 'Maintainer',
      email = 'you@example.org'
    ),
    license = 'MIT + file LICENSE',
    base_url = 'https://api.example.org'
  )
  stopifnot(
    !any(grepl('automatic_tests', readLines(file.path(root, 'specmill.yml'))))
  )
  dir.create(file.path(root, 'tests/testthat'), recursive = TRUE)
  writeLines(
    c(
      '# Client-owned runner',
      'library(testthat)',
      'library(adopttrial)',
      "test_check('adopttrial')"
    ),
    file.path(root, 'tests/testthat.R')
  )
  writeLines(
    c(
      "testthat::test_that('the list accepts page three', {",
      '  withr::local_options(list(adopttrial.dry_run = TRUE))',
      '  testthat::expect_identical(',
      "    list_items(page = 3L)$url, 'https://api.example.org/items?page=3'",
      '  )',
      '})'
    ),
    file.path(root, 'tests/testthat/test-manual.R')
  )
  writeLines(
    c(
      'GET /items/{item_id}:',
      '  inputs: {item_id: item-1, language: en}',
      '  calls:',
      '    - helper: api_request',
      '      arguments:',
      '        method: GET',
      "        path: '/items/{item_id}'",
      '        path_params: {item_id: item-1}',
      '        query: {language: en}',
      '        body: null',
      '        request_controls:',
      '          timeout: 30',
      '          max_retries: 0',
      '          retry_writes: false',
      '          throttle: {capacity: 5, fill_time_s: 1}',
      '        server:',
      '          diagnostic: Relative server URL requires a recorded origin or explicit base URL override',
      '      response: {id: item-1}',
      '  result: {id: item-1}'
    ),
    file.path(root, 'tests/testthat/reviewed.yml')
  )
  cat(
    '\ncontracts_file: tests/testthat/reviewed.yml\n',
    file = file.path(root, 'apis/default.yml'),
    append = TRUE
  )
  specmill::generate_client(root, config = 'specmill.yml', mode = 'apply')
  run <- as.data.frame(testthat::test_local(root, reporter = 'silent'))
  stopifnot(nrow(run) == 2L, all(run$passed > 0L), !any(run$skipped))
  cat('Legacy contract and manual test passed.\n')
}

if (sys.nframe() == 0L) {
  legacy_client(commandArgs(TRUE)[1])
}
