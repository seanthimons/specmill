# Positive IDs are singleton pages. Zero ends a collection, -1 is a scripted failure.
.specmill_sequence <- function(case) {
  replies <- lapply(case$ids, function(id) {
    if (id < 0L) {
      return(.specmill_reply(404L))
    }
    .specmill_reply(body = if (id == 0L) '[]' else sprintf('[{"id":%d}]', id))
  })
  read <- .specmill_offline(case, replies)
  .specmill_callbacks(case)
  result <- tryCatch(
    suppressWarnings(do.call(
      getExportedValue(case$package, case$wrapper),
      case$inputs
    )),
    error = identity
  )
  .specmill_observe(read(), case$wires)
  if (!is.null(case$error)) {
    testthat::expect_true(inherits(result, 'error'))
    if (inherits(result, 'error')) {
      testthat::expect_match(conditionMessage(result), case$error, fixed = TRUE)
    }
    return(invisible(NULL))
  }
  testthat::expect_false(inherits(result, 'error'))
  if (inherits(result, 'error')) {
    return(invisible(NULL))
  }
  testthat::expect_identical(attr(result, 'pagination'), case$pagination)
  failed <- attr(result, 'failed')
  testthat::expect_identical(names(failed), case$failed)
  if (length(failed)) {
    testthat::expect_match(unname(failed), 'HTTP 404')
  }
  attr(result, 'pagination') <- attr(result, 'failed') <- NULL
  ids <- if (isTRUE(case$discard)) integer() else case$ids[case$ids > 0L]
  testthat::expect_identical(result, lapply(ids, function(id) list(id = id)))
}
