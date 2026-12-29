# Each cache case uses a fresh state and disposable storage, even when the
# generated client normally uses its persistent disk store.
.specmill_cache <- function(case, call) {
  directory <- withr::local_tempdir()
  replacements <- stats::setNames(
    list(new.env(parent = emptyenv()), function() directory),
    paste0(case$helper, c('_cache_state', '_cache_dir'))
  )
  do.call(
    testthat::local_mocked_bindings,
    c(replacements, list(.package = case$package, .env = environment()))
  )
  key <- paste0(case$prefix, '.response_cache')
  n <- if (is.null(case$changed)) 2L else 3L
  replies <- lapply(seq_len(n), function(i) {
    .specmill_reply(body = sprintf('[{"id":%d}]', i))
  })
  # Set the request environment before enabling cache reads.
  read <- .specmill_offline(case, replies)
  withr::local_options(stats::setNames(list(TRUE), key))
  wires <- list(case$wire)
  check <- function(inputs, id) {
    value <- call(inputs)
    expected <- if (case$wire$method != 'HEAD') list(list(id = id))
    testthat::expect_identical(value, expected)
  }
  check(case$inputs, 1L)
  check(case$inputs, 1L)
  testthat::expect_length(read(), 1L)
  if (!is.null(case$changed)) {
    check(case$changed$inputs, 2L)
    wires <- c(wires, list(case$changed$wire))
    testthat::expect_length(read(), 2L)
  }
  withr::local_options(stats::setNames(list(FALSE), key))
  check(case$inputs, n)
  .specmill_observe(read(), c(wires, list(case$wire)))
}

.specmill_policy <- function(case) {
  .specmill_callbacks(case)
  call <- function(inputs = case$inputs) {
    do.call(getExportedValue(case$package, case$wrapper), inputs)
  }
  if (case$task == 'reuse') {
    return(.specmill_cache(case, call))
  }
  if (case$task == 'missing') {
    case$env[] <- NA_character_
    read <- .specmill_offline(case, list())
    testthat::expect_error(call(), 'Authentication required')
    testthat::expect_length(read(), 0L)
    return(invisible(NULL))
  }
  # An alternative credential must cover the entire requirement on its own.
  alternative <- startsWith(case$task, 'alternative ')
  success <- alternative || case$task == 'recover'
  n <- if (alternative) {
    1L
  } else if (success) {
    2L
  } else if (case$task == 'exhausted') {
    case$attempts
  } else {
    1L
  }
  replies <- rep(list(.specmill_reply(503L)), n)
  if (success) {
    replies[[n]] <- .specmill_reply(body = '[{"id":1}]')
  }
  case$use_retry <- !alternative
  read <- .specmill_offline(case, replies)
  result <- tryCatch(suppressWarnings(call()), error = identity)
  .specmill_observe(read(), rep(list(case$wire), n))
  if (success) {
    expected <- if (case$wire$method != 'HEAD') list(list(id = 1L))
    testthat::expect_identical(result, expected)
  } else if (isTRUE(case$drop)) {
    testthat::expect_length(result, 0L)
  } else {
    testthat::expect_true(inherits(result, 'error'))
    if (inherits(result, 'error')) {
      testthat::expect_match(conditionMessage(result), 'HTTP 503')
    }
  }
}
