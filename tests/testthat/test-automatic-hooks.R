test_that('hook structure is checked separately from reviewed business outcomes', {
  root <- automatic_sequence_client(withr::local_tempdir())
  path <- file.path(root, 'DESCRIPTION')
  dcf <- read.dcf(path)
  dcf[1, 'Imports'] <- paste0(dcf[1, 'Imports'], ', yaml')
  dcf[1, 'Suggests'] <- sub(', yaml', '', dcf[1, 'Suggests'], fixed = TRUE)
  write.dcf(dcf, path)
  specmill::configure_hooks(root, mode = 'apply')
  writeLines(
    c(
      'pages:',
      '  pre_request: [clean_page, domain_rule]',
      '  post_response: [transform_page]',
      '  post_combine: [summarize_pages]',
      'items:',
      '  pre_request: [reject_bad]',
      '  post_response: [transform_page]',
      '  post_combine: [summarize_pages]',
      'bulk:',
      '  post_response: [transform_page]',
      'get_status:',
      '  pre_request: [skip_status]',
      '  post_response: [unwrap]'
    ),
    file.path(root, 'inst/hooks.yml')
  )
  writeLines(
    c(
      'clean_page <- function(state) {',
      '  state$params$page <- abs(state$params$page)',
      '  state',
      '}',
      'domain_rule <- function(state) stop("unreviewed rule ran")',
      'transform_page <- function(state) stop("unreviewed transform ran")',
      'summarize_pages <- function(state) stop("unreviewed summary ran")',
      'normalize_page <- function(x) stop("unreviewed normalizer ran")',
      'validate_page <- function(params) stop("unreviewed validator ran")',
      'format_pages <- function(state) stop("unreviewed formatter ran")',
      'reject_bad <- function(state) {',
      '  if (identical(state$params$kind, "bad")) stop("bad kind")',
      '  state',
      '}',
      'skip_status <- function(state) {',
      '  state$skip_request <- TRUE',
      '  state$result <- list(payload = list(code = "local"))',
      '  state',
      '}',
      'unwrap <- function(state) state$result$payload'
    ),
    file.path(root, 'R/rules.R')
  )
  path <- file.path(root, 'apis/default.yml')
  lines <- sub(
    'fan_out: kind, on_error: drop',
    'fan_out: kind, on_error: stop',
    readLines(path),
    fixed = TRUE
  )
  lines[lines == '  GET /items/{kind}:'] <- paste(
    c(
      '  GET /pages:',
      '    normalize_inputs: {page: normalize_page}',
      '    validate_inputs: validate_page',
      '    result_formatter: format_pages',
      '  GET /status:',
      '    post_on_skip: true',
      '    result_order: {rows: [rank, id], columns: [id, rank]}',
      '  GET /items/{kind}:',
      '    post_response_scope: combined'
    ),
    collapse = '\n'
  )
  writeLines(
    c(
      lines,
      'hook_config: inst/hooks.yml',
      'hook_callback: run_hook',
      'testing: {file: tests/testthat/fixtures/testing.yml}'
    ),
    path
  )
  fixture <- file.path(root, 'tests/testthat/fixtures/testing.yml')
  dir.create(dirname(fixture), recursive = TRUE)
  writeLines(
    c(
      'hook_cases:',
      '  page_sign:',
      '    hook: clean_page',
      '    stage: pre_request',
      '    state: {params: {page: -2}}',
      '    expect: {state: {params: {page: 2}}}',
      'hook_integrations:',
      '  skipped:',
      '    operation: get_status',
      '    inputs: {}',
      '    calls: []',
      '    result: {code: local}',
      '    sequence: [skip_status, unwrap]',
      '  rejected:',
      '    operation: items',
      '    inputs: {kind: bad}',
      '    calls: []',
      '    error: {class: client_hook_error, hook: reject_bad, stage: pre_request}',
      '    sequence: [reject_bad]'
    ),
    fixture
  )
  before <- tools::md5sum(fixture)
  rows <- automatic_generate(root)$automatic_tests
  hooks <- subset(rows, layer == 'hooks' & !is.na(test))
  expect_setequal(hooks$wrapper, c('pages', 'items', 'bulk', 'get_status'))
  missing <- subset(rows, layer == 'hooks' & !is.na(reason))
  expect_true(any(grepl('pre_request domain_rule', missing$case, fixed = TRUE)))
  expect_true(all(grepl(
    'hook_cases|hook_integrations|contract',
    missing$reason
  )))
  expect_false(any(grepl('clean_page|skip_status|unwrap', missing$case)))
  expect_false(any(grepl('dispatcher', missing$case)))
  expect_identical(tools::md5sum(fixture), before)
  passed <- automatic_run(root, 'automatic|hook')
  expect_true(all(hooks$test %in% passed$test))
  expect_equal(sum(grepl('^test-hook-', passed$file)), 3L)
  for (fault in list(
    c('pages', 'state <- run_hook(', 'state <- base::list(params = params) # '),
    c(
      'pages',
      'state <- run_hook(',
      'run_hook("pages", "pre_request", list(params = params)); state <- run_hook('
    ),
    c(
      'get_status',
      'result <- result[index, position, drop = FALSE]',
      'result <- result[, 1L, drop = FALSE]'
    )
  )) {
    failed <- automatic_fault(
      root,
      paste0(fault[1L], '.R'),
      fault[2L],
      fault[3L]
    )
    expect_true(any(subset(hooks, wrapper == fault[1L])$test %in% failed$test))
  }
  expect_no_error(automatic_generate(root, 'check'))

  # Authored tests detect business drift independently of the structural checks.
  rules <- file.path(root, 'R/rules.R')
  writeLines(
    sub('state$result$payload', 'state$result', readLines(rules), fixed = TRUE),
    rules
  )
  broken <- automatic_run(root, 'hook', fail = FALSE)
  expect_match(
    broken$test[broken$failed > 0 & !broken$error],
    '^skipped runs get_status'
  )

  # Unfamiliar dispatchers are never executed by automatic checks.
  executor <- file.path(root, 'R/hook_registry.R')
  writeLines(
    "run_hook <- function(...) stop('custom post_combine executed')",
    executor
  )
  custom <- automatic_generate(root)$automatic_tests
  expect_true(any(custom$case == 'dispatcher run_hook'))
  expect_setequal(automatic_run(root)$test, custom$test[!is.na(custom$test)])
})
