test_that('the automatic gate requires current results for each case in a service file', {
  root <- file.path(withr::local_tempdir(), 'autotrial')
  automatic_client(root)
  automatic_generate(root)
  baseline <- automatic_run(root)
  report <- function(results = NULL, check = FALSE) {
    specmill::testing_report(
      root,
      results = results,
      check_automatic = check
    )$services$autotrial
  }
  hashes <- function() {
    tools::md5sum(list.files(
      root,
      all.files = TRUE,
      full.names = TRUE,
      recursive = TRUE
    ))
  }
  before <- hashes()
  present <- report()
  expect_equal(present$summary$selected, 4L)
  expect_equal(present$summary$automatic_eligible, 4L)
  expect_true(all(present$automatic$execution == 'not run'))
  expect_error(report(check = TRUE), 'not run')
  passed <- report(baseline, TRUE)
  expect_equal(passed$summary$automatic_wrappers_passed, 4L)
  expect_equal(passed$summary$automatic_passed, nrow(baseline))
  expect_equal(passed$summary$contracts_declared, 0L)
  expect_equal(passed$summary$tests_passed, 0L)
  expect_false(anyDuplicated(passed$automatic$case_id) > 0L)
  expect_true(all(passed$automatic$test_current))
  expect_true(all(
    subset(passed$automatic, !is.na(shared_with))$execution == 'not run'
  ))
  expect_no_error(specmill::generation_command(
    root,
    '--check-automatic',
    'tests',
    results = baseline
  ))
  expect_error(
    specmill::generation_command(root, '--check', 'tests'),
    'missing fixed contracts: 4'
  )

  target <- 'automatic autotrial get_item wrapper vary language'
  at <- which(baseline$test == target)
  expect_length(at, 1L)
  expect_error(
    report(baseline[-at, ], TRUE),
    'get_item.*vary language.*not run'
  )
  files_only <- baseline[c('file', 'failed', 'error', 'skipped')]
  expect_error(report(files_only, TRUE), 'not run')
  for (state in c('skipped', 'failed', 'error')) {
    changed <- baseline
    changed[[state]][at] <- if (state == 'failed') 1L else TRUE
    expected <- if (state == 'skipped') state else 'failed'
    rows <- report(changed)$automatic
    expect_equal(sum(rows$execution == expected), 1L)
    expect_true(any(rows$execution == 'passed'))
    expect_error(report(changed, TRUE), paste0('vary language.*', expected))
  }
  expect_identical(hashes(), before)

  path <- file.path(root, unique(passed$automatic$file))
  original <- readLines(path)
  start <- grep(target, original, fixed = TRUE)
  end <- min(which(seq_along(original) > start & original == '})'))
  writeLines(original[-(start:end)], path)
  lost <- report(baseline)$automatic
  expect_false(lost$test_present[lost$test == target])
  expect_true(all(lost$test_present[lost$test != target]))
  expect_error(report(baseline, TRUE), 'vary language.*missing')
  # Keep the modified case syntactically valid when its call spans lines.
  stale <- append(original, '  testthat::expect_true(TRUE)', after = start)
  writeLines(stale, path)
  expect_error(report(baseline, TRUE), 'vary language.*stale')
  writeLines(original, path)
  helper <- file.path(root, 'tests/testthat/helper-specmill-automatic.R')
  cat('\n# local changes\n', file = helper, append = TRUE)
  expect_error(report(baseline, TRUE), 'stale')
  unlink(path)
  expect_error(report(baseline, TRUE), 'missing')
})

test_that('identical routes and excluded siblings stay with their own service', {
  root <- file.path(withr::local_tempdir(), 'autotrial')
  automatic_client(root)
  cfg <- file.path(root, 'specmill.yml')
  writeLines(
    sub(
      '- apis/default.yml',
      '- apis/default.yml\n- apis/other.yml',
      readLines(cfg),
      fixed = TRUE
    ),
    cfg
  )
  writeLines(
    c(
      'id: mirror',
      'schemas: {files: [schema/openapi.json]}',
      'selection: {include: [GET /items]}',
      'names: {GET /items: mirror_items}'
    ),
    file.path(root, 'apis/other.yml')
  )
  automatic_generate(root)
  results <- automatic_run(root)
  report <- specmill::testing_report(
    root,
    results = results,
    check_automatic = TRUE
  )
  expect_true('autotrial_sitrep' %in% report$manual_exports)
  mirror <- report$services$mirror
  expect_equal(mirror$summary$selected, 1L)
  expect_equal(mirror$summary$automatic_wrappers_passed, 1L)
  expect_equal(mirror$summary$schema_operations, 4L)
  expect_true(all(nzchar(
    subset(mirror$routes, selection == 'excluded')$reason
  )))
  expect_equal(report$services$autotrial$summary$automatic_wrappers_passed, 4L)
  other <- results[!grepl('mirror', results$file), ]
  expect_error(
    specmill::testing_report(root, results = other, check_automatic = TRUE),
    'mirror.*mirror_items.*not run'
  )
  writeLines(
    sub('automatic_tests: true', 'automatic_tests: false', readLines(cfg)),
    cfg
  )
  expect_error(
    specmill::testing_report(root, results = results, check_automatic = TRUE),
    'automatic_tests: true'
  )
})
