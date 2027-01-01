test_that('auth, retry and cache policies run in isolation and identify their representative', {
  root <- automatic_policy_client(withr::local_tempdir())
  cache <- withr::local_tempdir()
  withr::local_envvar(c(
    R_USER_CACHE_DIR = cache,
    AUTOTRIAL_HEADER = 'ambient-value',
    AUTOTRIAL_RECORD = 'true'
  ))
  rows <- automatic_generate(root)$automatic_tests
  expect_setequal(
    subset(rows, layer == 'http' & case == 'request')$wrapper,
    c('get_items', 'get_more', 'public_status', 'write_once', 'write_again')
  )
  expect_false(any(
    rows$wrapper == 'public_status' & rows$layer == 'authentication'
  ))
  expect_true(all(
    c(
      'missing',
      'alternative 2',
      'recover',
      'exhausted',
      'single attempt',
      'reuse'
    ) %in%
      rows$case
  ))
  expect_equal(sum(rows$layer == 'cache' & !is.na(rows$shared_with)), 1L)
  expect_equal(sum(rows$layer == 'cache' & is.na(rows$shared_with)), 1L)
  for (i in 1:2) {
    results <- automatic_run(
      root,
      check_env = c('AUTOTRIAL_HEADER', 'AUTOTRIAL_RECORD')
    )
    expect_setequal(rows$test, results$test)
    expect_false(anyDuplicated(results$test) > 0L)
  }
  expect_false(dir.exists(file.path(cache, 'autotrial')))
  files <- list.files(
    file.path(root, 'tests'),
    recursive = TRUE,
    full.names = TRUE
  )
  expect_false(any(grepl(
    'ambient-value|example-to-omit',
    unlist(lapply(files, readLines))
  )))
  expect_false(any(grepl('cassette|[.]rds$', files)))
  for (fault in list(
    c(
      'api_auth.R',
      "scheme$location == 'header'",
      "scheme$location == 'query'",
      'get_items',
      'request'
    ),
    c(
      'api_request.R',
      'writes <- controls$retry_writes',
      'writes <- TRUE',
      'write_once',
      'single attempt'
    ),
    c(
      'api_request.R',
      'identity <- arguments',
      'identity <- list(auth = arguments$auth)',
      'get_items',
      'reuse'
    )
  )) {
    failed <- automatic_fault(root, fault[1L], fault[2L], fault[3L])
    target <- subset(
      rows,
      wrapper == fault[4L] & case == fault[5L] & layer != 'wrapper'
    )
    expect_true(any(target$test %in% failed$test))
  }
})
