test_that('dot-prefixed companions keep HTTP coverage without exporting helpers', {
  skip_if_not_installed('withr')
  skip_if_not_installed('callr')
  skip_if_not_installed('httpuv')
  skip_if_not_installed('httr2')
  root <- file.path(withr::local_tempdir(), 'autotrial')
  automatic_client(root, companions = 'pagination')
  scaffold <- getFromNamespace('request_helper_scaffold', 'specmill')
  emit <- function(name) {
    scaffold(
      name,
      'https://api.example.org',
      NULL,
      'AUTOTRIAL_NATIVE_DRY_RUN',
      companions = c('batching', 'pagination')
    )
  }
  helper <- emit('.h')
  expect_false(grepl("#' @export", helper$code, fixed = TRUE))
  expect_match(helper$code, "#' @noRd\n.h_batched", fixed = TRUE)
  expect_match(emit('public')$code, "#' @export\npublic_batched", fixed = TRUE)
  expect_false(any(grepl('[ \t]$', strsplit(helper$code, '\n')[[1L]])))
  specmill::apply_files(
    root,
    list(
      'R/internal.R' = helper$code,
      '.specmill/helpers/.h.json' = helper$provenance
    ),
    mode = 'apply'
  )
  service <- file.path(root, 'apis/default.yml')
  cat('\nhelper: .h\n', file = service, append = TRUE)
  inspect <- function() specmill::inspect_client(root)$helpers[['.h']]
  expect_false(inspect()$customized)
  expect_false(inspect()$upstream_changed)
  rows <- automatic_generate(root)$automatic_tests
  exports <- readLines(file.path(root, 'NAMESPACE'))
  expect_false(any(grepl('export(.h_', exports, fixed = TRUE)))
  http <- subset(rows, layer == 'http' & case == 'request')
  expect_equal(nrow(http), 4L)
  expect_true(all(http$test %in% automatic_run(root)$test))

  cat(
    '\n# client edit\n',
    file = file.path(root, 'R/internal.R'),
    append = TRUE
  )
  expect_true(inspect()$customized)
  cases <- automatic_generate(root, 'plan')$automatic_tests
  expect_match(subset(cases, layer == 'http')$reason, 'custom transport')
})

test_that('Air sees internal companions before their baseline is recorded', {
  skip_if_not_installed('withr')
  skip_if(!nzchar(Sys.which('air')), 'Air unavailable')
  root <- withr::local_tempdir()
  writeLines(
    c('[format]', 'line-width = 120'),
    file.path(root, 'air.toml')
  )
  scaffold <- getFromNamespace('request_helper_scaffold', 'specmill')
  helper <- scaffold(
    '.ct_request',
    'https://example.invalid',
    NULL,
    'EXAMPLE_DRY_RUN',
    companions = c('batching', 'pagination'),
    root = root
  )
  record <- jsonlite::fromJSON(helper$provenance)
  path <- file.path(root, 'z_specmill_request.R')
  writeLines(helper$code, path)
  expect_identical(system2('air', c('format', shQuote(path))), 0L)
  expect_identical(paste(readLines(path), collapse = '\n'), record$baseline)
})
