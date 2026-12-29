test_that('the new-client recipe and maintenance command exercise every catalogue export', {
  work <- withr::local_tempdir()
  schema <- system.file(
    'catalogue/schema.json',
    package = 'specmill',
    mustWork = TRUE
  )
  root <- file.path(work, 'autotrial')
  preview <- specmill::configure_client(root, schema, package = 'autotrial')
  expect_false(dir.exists(root))
  expect_true(preview$automatic_tests)
  expect_match(preview$files[['specmill.yml']], 'automatic_tests: true')
  expect_true(any(grepl('test_local', preview$next_steps)))
  automatic_client(root)
  script <- new.env(parent = baseenv())
  sys.source(file.path(root, 'dev/init.R'), script)
  clone <- file.path(work, 'clone')
  script$init_main(clone)
  expect_identical(
    readLines(file.path(clone, 'specmill.yml')),
    readLines(file.path(root, 'specmill.yml'))
  )
  sys.source(file.path(root, 'dev/generate.R'), script)
  plan <- script$generate_main(args = '--plan')
  expect_false(file.exists(file.path(root, 'tests/testthat.R')))
  expect_equal(
    sum(
      plan$automatic_tests$layer == 'wrapper' &
        plan$automatic_tests$case == 'request'
    ),
    4L
  )
  script$generate_main(args = character())
  expect_no_error(script$generate_main(args = '--check'))
  expect_true(file.exists(file.path(root, 'tests/testthat.R')))
  results <- automatic_run(root)
  report <- specmill::testing_report(
    root,
    results = results,
    check_automatic = TRUE
  )
  expect_equal(report$services$autotrial$summary$automatic_wrappers_passed, 4L)
  second <- script$generate_main(args = character())
  expect_true(all(vapply(
    second$files,
    function(f) f$action %in% c('unchanged', 'retained'),
    logical(1)
  )))
  expect_false(dir.exists(file.path(root, 'tests/testthat/fixtures')))
  path <- file.path(root, 'specmill.yml')
  writeLines(
    sub('automatic_tests: true', 'automatic_tests: false', readLines(path)),
    path
  )
  script$generate_main(args = character())
  expect_false(file.exists(file.path(root, 'tests/testthat.R')))
})

test_that('explicit opt-out and absent legacy policy stay disabled until adoption', {
  work <- withr::local_tempdir()
  root <- file.path(work, 'autotrial')
  schema <- system.file(
    'catalogue/schema.json',
    package = 'specmill',
    mustWork = TRUE
  )
  expect_error(
    automatic_client(root, automatic_tests = 'yes'),
    'automatic_tests'
  )
  expect_false(dir.exists(root))
  automatic_client(root, automatic_tests = FALSE)
  recipe <- new.env(parent = baseenv())
  sys.source(file.path(root, 'dev/init.R'), recipe)
  clone <- file.path(work, 'clone')
  recipe$init_main(clone)
  expect_false(specmill::load_project(clone)$automatic_tests)
  expect_false(specmill::configure_client(root, schema)$automatic_tests)
  path <- file.path(root, 'specmill.yml')
  lines <- readLines(path)
  writeLines(lines[!grepl('automatic_tests', lines)], path)
  specmill::generation_command(root)
  expect_false(file.exists(file.path(root, 'tests/testthat.R')))
  expect_false(specmill::configure_client(root, schema)$automatic_tests)
  expect_null(automatic_generate(root, 'plan')$automatic_tests)
  before <- tools::md5sum(c(path, file.path(root, 'R/api_request.R')))
  preview <- specmill::configure_client(root, schema, automatic_tests = TRUE)
  expect_true(preview$automatic_tests)
  expect_identical(tools::md5sum(names(before)), before)
  cat('\nautomatic_tests: true\n', file = path, append = TRUE)
  expect_gt(nrow(automatic_generate(root, 'plan')$automatic_tests), 4L)
  expect_false(file.exists(file.path(root, 'tests/testthat.R')))
  specmill::generation_command(root)
  expect_true(file.exists(file.path(root, 'tests/testthat.R')))
})
