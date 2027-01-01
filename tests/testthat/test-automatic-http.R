test_that('HTTP checks observe the real helper and distinguish lost query fields', {
  root <- file.path(withr::local_tempdir(), 'autotrial')
  automatic_client(root)
  rows <- automatic_generate(root)$automatic_tests
  http <- subset(rows, layer == 'http' & case == 'request')
  expect_setequal(
    http$wrapper,
    c('get_item', 'list_items', 'create_item', 'refresh')
  )
  expect_true(all(c('empty', 'error') %in% rows$case))
  results <- automatic_run(root)
  expect_true(all(http$test %in% results$test[results$passed > 0]))
  failed <- automatic_fault(
    root,
    'api_request.R',
    'query <- base::Filter(base::Negate(base::is.null), query)',
    'query <- base::list()'
  )
  for (wrapper in c('get_item', 'list_items')) {
    expect_detection(
      failed,
      paste('automatic autotrial', wrapper, 'http request'),
      'ordered(pairs)'
    )
  }
  expect_false(any(grepl('wrapper request', failed$test)))
  path <- file.path(root, 'R/api_request.R')
  cat('\n# client customization\n', file = path, append = TRUE)
  plan <- automatic_generate(root, 'plan')$automatic_tests
  expect_match(subset(plan, layer == 'http')$reason, 'custom')
  expect_equal(
    sum(plan$layer == 'wrapper' & plan$case == 'request' & !is.na(plan$test)),
    4L
  )
})

test_that('generated HTTP cases exercise parameter styles and supported payloads', {
  work <- withr::local_tempdir()
  schema <- file.path(work, 'wire.yml')
  writeLines(
    c(
      "openapi: 3.0.3",
      "info: {title: Wire, version: '1'}",
      'paths:',
      '  /strings/{label}:',
      '    get:',
      '      operationId: get_strings',
      '      parameters:',
      "        - {in: path, name: label, required: true, example: 'a b/c', schema: {type: string}}",
      "        - {in: query, name: tag, example: ['a b', 'x/y', 'a b'], schema: {type: array, items: {type: string}}}",
      "        - {in: header, name: X-Mode, example: test, schema: {type: string}}",
      "        - {in: cookie, name: mode, example: 'a=b', schema: {type: string}}",
      "      responses: {'200': {description: OK}}",
      '  /form:',
      '    post:',
      '      operationId: submit_form',
      '      requestBody:',
      '        required: true',
      '        content:',
      '          application/x-www-form-urlencoded:',
      '            schema:',
      '              type: object',
      "              properties: {text: {type: string, example: 'a+b & c'}, tags: {type: array, items: {type: string}}}",
      "      responses: {'200': {description: OK}}",
      '  /multipart:',
      '    post:',
      '      operationId: submit_file',
      '      requestBody:',
      '        required: true',
      '        content:',
      '          multipart/form-data:',
      '            schema:',
      '              type: object',
      "              properties: {text: {type: string}, blob: {type: string, format: binary}, meta: {type: object, properties: {id: {type: integer}}}}",
      "      responses: {'200': {description: OK}}",
      '  /binary:',
      '    put:',
      '      operationId: put_binary',
      '      requestBody:',
      '        required: true',
      '        content:',
      '          application/octet-stream:',
      '            schema: {type: string, format: binary}',
      "      responses: {'200': {description: OK}}",
      '  /text:',
      '    patch:',
      '      operationId: patch_text',
      '      requestBody:',
      '        required: true',
      '        content:',
      '          text/plain:',
      '            schema: {type: string}',
      "      responses: {'200': {description: OK}}"
    ),
    schema
  )
  root <- file.path(work, 'autotrial')
  automatic_client(root, schema)
  service <- file.path(root, 'apis/default.yml')
  writeLines(
    sub(
      'operations: {}',
      'operations:\n  PUT /binary: {batch: {max_bytes: 3}}',
      readLines(service),
      fixed = TRUE
    ),
    service
  )
  rows <- automatic_generate(root)$automatic_tests
  expect_true(all(c('byte boundary', 'byte overflow') %in% rows$case))
  http <- subset(rows, layer == 'http' & case == 'request')
  expect_equal(nrow(http), 5L)
  expect_true(all(http$test %in% automatic_run(root)$test))
})

test_that('loopback rejects foreign origins and redirects and stops on test errors', {
  root <- file.path(withr::local_tempdir(), 'autotrial')
  automatic_client(root)
  automatic_generate(root)
  guard <- file.path(root, 'tests/testthat/test-isolation.R')
  writeLines(
    c(
      "testthat::test_that('guard', {",
      "  server <- .specmill_server()",
      "  case <- list(prefix = 'autotrial_native', helper = 'api_request')",
      "  other <- 'http://127.0.0.1:1/'",
      "  replies <- list(.specmill_reply(302L, headers = list(Location = other)))",
      "  read <- .specmill_offline(case, replies)",
      "  testthat::expect_identical(Sys.getenv('AUTOTRIAL_RECORD'), 'false')",
      "  testthat::expect_error(httr2::req_perform(httr2::request(other)), 'Blocked non-loopback')",
      "  url <- paste0(server$url, '/local')",
      "  testthat::expect_error(httr2::req_perform(httr2::request(url)), 'Blocked redirect')",
      "  testthat::expect_length(read(), 1L)",
      "  writeLines(server$dir, '../../worker-path')",
      "  stop('intentional failure')",
      "})"
    ),
    guard
  )
  result <- automatic_run(root, 'isolation', fail = FALSE)
  expect_true(result$error)
  expect_identical(result$failed, 0L)
  expect_match(result$problem, 'intentional failure')
  expect_false(dir.exists(readLines(file.path(root, 'worker-path'))))
})
