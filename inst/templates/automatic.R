# Generated with specmill; do not edit by hand.
# Each case calls the public export. Only the request boundary is replaced.
.specmill_wrapper <- function(case) {
  withr::local_options(list(httr2_mock = function(...) {
    stop('Unexpected HTTP in a wrapper case')
  }))
  captured <- list()
  sentinel <- new.env(parent = emptyenv())
  record <- function(...) {
    captured[[length(captured) + 1L]] <<- list(...)
    sentinel
  }
  bindings <- stats::setNames(list(record), case$helper)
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
  for (field in c('headers', 'cookies')) {
    if (is.null(call[[field]])) call[[field]] <- list()
  }
  testthat::expect_identical(call[names(case$request)], case$request)
  testthat::expect_identical(result, sentinel)
}
