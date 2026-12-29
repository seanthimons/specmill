test_that('per-wrapper HTTP sequences verify page, offset, cursor and batch policies', {
  root <- automatic_sequence_client(withr::local_tempdir())
  rows <- automatic_generate(root)$automatic_tests
  live <- subset(rows, !is.na(test))
  expect_setequal(
    subset(live, layer == 'http' & case == 'request')$wrapper,
    c('pages', 'offsets', 'cursors', 'items', 'bulk', 'get_status')
  )
  expect_setequal(
    subset(live, layer == 'pagination' & case == 'pages')$wrapper,
    c('pages', 'offsets', 'cursors', 'items')
  )
  expect_true('repeated cursor' %in% live$case)
  expect_match(
    subset(rows, wrapper == 'cursors' & !is.na(reason))$reason,
    'after_page'
  )
  expect_true(all(
    c('boundary', 'over', 'failure') %in% subset(live, wrapper == 'bulk')$case
  ))
  expect_true('combined' %in% subset(live, wrapper == 'items')$layer)
  expect_setequal(automatic_run(root)$test, live$test)
  expect_no_error(automatic_generate(root, 'check'))
  for (fault in list(
    c(
      'base::ceiling(base::seq_along(items) / size)',
      'base::ceiling(base::seq_along(items) / (size + 1L))',
      'bulk batch over',
      'observed'
    ),
    c(
      'max_pages = max_pages, max_items = NULL',
      'max_pages = 1L, max_items = NULL',
      'pages pagination pages',
      'observed'
    ),
    c(
      'else api_request_combine(results)',
      'else api_request_combine(base::rev(results))',
      'bulk batch over',
      'result'
    )
  )) {
    failed <- automatic_fault(root, 'api_request.R', fault[1L], fault[2L])
    expect_detection(failed, paste('automatic autotrial', fault[3L]), fault[4L])
  }
  service <- file.path(root, 'apis/default.yml')
  writeLines(
    sub(
      'fan_out: kind',
      'fan_out: kind, concurrency: 2',
      readLines(service),
      fixed = TRUE
    ),
    service
  )
  expect_error(
    automatic_generate(root, 'plan'),
    'batch.concurrency requires native unpaged requests'
  )
})

test_that('fixed request limits reject oversized inputs and runtime splits stay local', {
  root <- automatic_sequence_client(withr::local_tempdir())
  service <- file.path(root, 'apis/default.yml')
  original <- readLines(service)
  for (setting in c(
    'max_items: 2',
    'max_items: {env: AUTO_BATCH_LIMIT, default: 50, cap: 4}, split: true',
    'max_items: 100, split: true'
  )) {
    writeLines(
      sub(
        'max_items: 2, split: true, on_error: drop',
        setting,
        original,
        fixed = TRUE
      ),
      service
    )
    withr::local_envvar(c(AUTO_BATCH_LIMIT = 'deliberately-invalid'))
    rows <- automatic_generate(root)$automatic_tests
    boundary <- subset(rows, wrapper == 'bulk' & layer == 'batch')
    expect_true(all(c('boundary', 'over') %in% boundary$case))
    expect_true(all(boundary$test %in% automatic_run(root)$test))
    expect_identical(Sys.getenv('AUTO_BATCH_LIMIT'), 'deliberately-invalid')
  }
})
