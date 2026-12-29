# Generated with specmill; do not edit by hand.
# Each case calls the public export. Only the request boundary is replaced.
.specmill_wrapper <- function(case) {
  withr::local_options(list(httr2_mock = function(...) {
    stop('Unexpected HTTP in a wrapper case')
  }))
  .specmill_callbacks(case)
  if (isTRUE(case$combined)) {
    key <- paste0(case$prefix, '.', sub('^[.]', '', case$helper), '.batching')
    withr::local_options(stats::setNames(list(list(concurrency = 1L)), key))
  }
  captured <- list()
  sentinel <- new.env(parent = emptyenv())
  record <- function(...) {
    captured[[length(captured) + 1L]] <<- list(...)
    sentinel
  }
  bindings <- stats::setNames(list(record), case$helper)
  cached <- NULL
  if (!is.null(case$cached)) {
    bindings[[paste0(case$helper, '_cached')]] <- function(
      .operation,
      .settings,
      ...
    ) {
      cached <<- list(operation = .operation, settings = .settings)
      record(...)
    }
  }
  do.call(
    testthat::local_mocked_bindings,
    c(bindings, list(.package = case$package, .env = environment()))
  )
  withr::local_options(stats::setNames(
    list(FALSE),
    paste0(case$prefix, '.response_cache')
  ))
  wrapper <- getExportedValue(case$package, case$wrapper)
  if (!is.null(case$error)) {
    testthat::expect_error(
      do.call(wrapper, case$inputs),
      case$error,
      fixed = TRUE
    )
    testthat::expect_length(captured, 0L)
    return(invisible(NULL))
  }
  result <- do.call(wrapper, case$inputs)
  testthat::expect_length(captured, 1L)
  if (length(captured) != 1L) {
    return(invisible(NULL))
  }
  call <- captured[[1L]]
  if (!is.null(case$controls)) {
    testthat::expect_identical(call$request_controls, case$controls)
  }
  if (isTRUE(case$check_auth)) {
    testthat::expect_identical(call$auth, case$auth)
  }
  testthat::expect_identical(cached, case$cached)
  for (field in c('headers', 'cookies')) {
    if (is.null(call[[field]])) call[[field]] <- list()
  }
  testthat::expect_identical(call[names(case$request)], case$request)
  testthat::expect_identical(
    result,
    if (isTRUE(case$combined)) list(sentinel) else sentinel
  )
}

# Exercise the wiring of callback names without invoking client business logic.
.specmill_callbacks <- function(case, env = parent.frame(), observe = NULL) {
  if (!is.null(case$hooks)) {
    .specmill_hook_bindings(case, env, observe)
  }
  if (!is.null(case$limit_env)) {
    withr::local_envvar(
      stats::setNames(as.character(case$limit_value), case$limit_env),
      .local_envir = env
    )
  }
  if (!length(case$callbacks)) {
    return(invisible(NULL))
  }
  index <- 0L
  replacements <- list(
    items = identity,
    next_cursor = function(page) {
      index <<- index + 1L
      case$tokens[[if (isTRUE(case$repeated)) 1L else index]]
    },
    completed = function(page, state) FALSE,
    on_limit = function(...) invisible(NULL),
    empty = function() list(),
    warning = function(...) NULL
  )
  bindings <- stats::setNames(
    replacements[names(case$callbacks)],
    unlist(case$callbacks, use.names = FALSE)
  )
  do.call(
    testthat::local_mocked_bindings,
    c(bindings, list(.package = case$package, .env = env))
  )
}
