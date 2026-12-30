test_that('new projects exercise all four public catalogue wrappers without reviewed contracts', {
  skip_if_not_installed('callr')
  root <- file.path(withr::local_tempdir(), 'autotrial')
  automatic_client(root)
  plan <- automatic_generate(root, 'plan')
  expect_false(file.exists(file.path(root, 'tests/testthat.R')))
  expect_setequal(
    plan$automatic_tests$wrapper,
    c('get_item', 'list_items', 'create_item', 'refresh')
  )
  applied <- automatic_generate(root)
  expect_true(file.exists(file.path(root, 'tests/testthat.R')))
  expect_no_error(automatic_generate(root, 'check'))
  results <- automatic_run(root)
  expected <- subset(
    applied$automatic_tests,
    layer == 'wrapper' & case == 'request'
  )
  expect_equal(nrow(expected), 4L)
  expect_true(all(
    expected$test %in% results$test[!results$skipped & results$passed > 0]
  ))
  for (fault in list(
    c('/items/{item_id}', '/wrong/{item_id}', 'case$request'),
    c(
      '  result <- api_request(',
      '  result <- NULL; discarded <- api_request(',
      'sentinel'
    )
  )) {
    failed <- automatic_fault(root, 'get_item.R', fault[1L], fault[2L])
    expect_detection(
      failed,
      'automatic autotrial get_item wrapper request',
      fault[3L]
    )
  }
  expect_error(
    specmill::generation_command(root, '--check', 'tests'),
    'missing fixed contracts: 4'
  )
  expect_equal(specmill::inspect_client(root)$coverage$autotrial$contracts, 0L)
})

test_that('grouped Swagger services preserve manual tests and use reviewed public inputs', {
  skip_if_not_installed('callr')
  work <- withr::local_tempdir()
  schema <- file.path(work, 'places.yml')
  writeLines(
    c(
      "swagger: '2.0'",
      "info: {title: Places, version: '1'}",
      'paths:',
      '  /states/{code}:',
      '    get:',
      '      tags: [states]',
      '      operationId: get_state',
      '      parameters: [{in: path, name: code, required: true, type: string}]',
      "      responses: {'200': {description: OK}}",
      '  /states:',
      '    get:',
      '      tags: [states]',
      '      operationId: states',
      "      responses: {'200': {description: OK}}",
      '  /cities:',
      '    get:',
      '      tags: [cities]',
      '      operationId: cities',
      "      responses: {'200': {description: OK}}"
    ),
    schema
  )
  root <- file.path(work, 'autotrial')
  automatic_client(root, schema)
  service <- file.path(root, 'apis/states.yml')
  lines <- readLines(service)
  lines[lines == 'operations: {}'] <- paste(
    c(
      'operations:',
      '  GET /states/{code}:',
      '    parameters: {path code: {name: state_code}}',
      "    docs: {examples: [{state_code: 'OH'}]}"
    ),
    collapse = '\n'
  )
  writeLines(lines, service)
  dir.create(file.path(root, 'tests/testthat'), recursive = TRUE)
  runner <- file.path(root, 'tests/testthat.R')
  writeLines(
    c('library(testthat)', 'library(autotrial)', "test_check('autotrial')"),
    runner
  )
  manual <- file.path(root, 'tests/testthat/test-manual.R')
  writeLines("testthat::test_that('mine', testthat::expect_true(TRUE))", manual)
  before <- tools::md5sum(c(runner, manual))
  generated <- automatic_generate(root)
  rows <- subset(
    generated$automatic_tests,
    layer == 'wrapper' & case == 'request'
  )
  expect_equal(length(unique(rows$file)), 2L)
  expect_equal(nrow(rows), 3L)
  expect_true(any(grepl(
    'OH',
    readLines(file.path(root, rows$file[rows$wrapper == 'get_state'])),
    fixed = TRUE
  )))
  expect_true(all(rows$test %in% automatic_run(root)$test))
  repeated <- automatic_generate(root)
  expect_true(all(vapply(
    repeated$files,
    function(x) x$action == 'unchanged',
    logical(1)
  )))
  expect_identical(tools::md5sum(c(runner, manual)), before)
  path <- file.path(root, 'specmill.yml')
  writeLines(
    sub('automatic_tests: true', 'automatic_tests: false', readLines(path)),
    path
  )
  automatic_generate(root)
  expect_false(any(file.exists(file.path(root, rows$file))))
  expect_identical(tools::md5sum(c(runner, manual)), before)
})

test_that('unsupported and deferred routes remain visible in the automatic plan', {
  root <- deferral_fixture()
  on.exit(unlink(root, recursive = TRUE), add = TRUE)
  deferral_schema(root)
  writeLines(
    c(
      'Package: autotrial',
      'Version: 0.0.1',
      'Suggests: testthat, withr, callr, httpuv',
      'Imports: httr2, jsonlite, curl'
    ),
    file.path(root, 'DESCRIPTION')
  )
  writeLines('export(demo_good)', file.path(root, 'NAMESPACE'))
  cat(
    'automatic_tests: true\n',
    file = file.path(root, 'specmill.yml'),
    append = TRUE
  )
  plan <- automatic_generate(root, 'plan')
  missing <- subset(plan$automatic_tests, route == 'GET /bad')
  expect_equal(nrow(missing), 1L)
  expect_true(is.na(missing$test))
  expect_match(missing$reason, 'unsupported')
  expect_identical(missing$policy_file, 'service.yml')
  expect_output(print(plan), 'service.yml / selection.include / GET /bad')
  report <- specmill::testing_report(root)$services$demo
  expect_equal(report$summary$selected, 3L)
  expect_equal(report$summary$automatic_eligible, 2L)
  expect_equal(
    subset(report$routes, route == 'GET /bad')$support,
    'unsupported'
  )
  applied <- suppressMessages(automatic_generate(
    root,
    deferrals = list(
      enroll = c('demo GET /bad' = 'Missing response description')
    )
  ))
  held <- subset(applied$automatic_tests, route == 'GET /bad')
  expect_match(held$reason, 'deferred')
  expect_true(is.na(held$test))
  report <- specmill::testing_report(root)$services$demo
  expect_equal(report$summary$selected, 3L)
  blocked <- subset(report$routes, route == 'GET /bad')
  expect_equal(blocked$support, 'deferred')
  expect_match(blocked$reason, 'Missing response description')
  expect_false(blocked$automatic_eligible)
})
