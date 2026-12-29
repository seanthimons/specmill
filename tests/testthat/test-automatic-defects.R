# Freeze the catalogue reference outside the renderer, expected test generator
# and request helper. Source just the generated client in a disposable scope.
catalogue_reference <- function(root) {
  client <- new.env(parent = baseenv())
  for (file in c('api_validation.R', 'get_item.R')) {
    sys.source(file.path(root, 'R', file), client)
  }
  client$api_request <- function(method, path, path_params, query, ...) {
    list(method, path, path_params, query)
  }
  client$get_item('ref/id', language = 'fr')
}

test_that('an isolated method defect before rendering leaves independent tests intact', {
  work <- withr::local_tempdir()
  root <- file.path(work, 'clean', 'autotrial')
  dir.create(dirname(root))
  automatic_client(root)
  rows <- automatic_generate(root)$automatic_tests
  baseline <- automatic_run(root)
  expect_identical(sort(unique(rows$test)), sort(baseline$test))
  expect_true(all(baseline$passed > 0L))
  reference <- list(
    'GET',
    '/items/{item_id}',
    list(item_id = 'ref/id'),
    list(language = 'fr')
  )
  expect_identical(catalogue_reference(root), reference)
  hashes <- automatic_test_hashes(root)

  # Rerun unchanged, then change formatting only. Neither counts as a kill.
  control <- automatic_run(root)
  expect_identical(baseline$test, control$test)
  spaced <- automatic_fault(
    root,
    'get_item.R',
    'result <- api_request(',
    'result  <-  api_request(',
    control = TRUE
  )
  expect_identical(baseline$test, spaced$test)
  expect_identical(automatic_test_hashes(root), hashes)

  broken <- file.path(work, 'defective', 'autotrial')
  dir.create(dirname(broken))
  automatic_client(broken)
  renderer <- render_operation
  testthat::local_mocked_bindings(
    render_operation = function(operation, spec) {
      if (operation$name == 'get_item') {
        operation$method <- 'POST'
      }
      renderer(operation, spec)
    },
    .package = 'specmill'
  )
  generated <- automatic_generate(broken)
  expect_identical(generated$automatic_tests, rows)
  expect_identical(automatic_test_hashes(broken), hashes)
  reference[[1L]] <- 'POST'
  expect_identical(catalogue_reference(broken), reference)
  failed <- automatic_run(broken, fail = FALSE)
  expect_detection(
    failed,
    'automatic autotrial get_item http request',
    'got$method'
  )
  expect_detection(
    failed,
    'automatic autotrial get_item wrapper request',
    'case$request'
  )
})

test_that('a duplicate send and loss of slash escaping fail their own assertions', {
  root <- file.path(withr::local_tempdir(), 'autotrial')
  automatic_client(root)
  rows <- automatic_generate(root)$automatic_tests
  expect_setequal(automatic_run(root)$test, rows$test)
  duplicate <- automatic_fault(
    root,
    'get_item.R',
    'result <- api_request(',
    'for (attempt in 1:2) result <- api_request('
  )
  expect_detection(
    duplicate,
    'automatic autotrial get_item wrapper request',
    'captured'
  )
  encode <- 'utils::URLencode(value, reserved = TRUE, repeated = TRUE)'
  for (fault in list(c('%2F', '/'), c('%252F', '%2F'))) {
    unescaped <- automatic_fault(
      root,
      'api_request.R',
      encode,
      sprintf(
        "base::gsub('%s', '%s', %s, fixed = TRUE)",
        fault[1],
        fault[2],
        encode
      )
    )
    expect_detection(
      unescaped,
      'automatic autotrial get_item http escape item_id',
      'got$path'
    )
  }
  expect_no_error(automatic_generate(root, 'check'))
})
