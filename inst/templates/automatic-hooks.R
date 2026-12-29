# Automatic checks replace business logic. Only reviewed examples run it.
.specmill_hook_bindings <- function(case, env, observe) {
  plan <- case$hooks
  bindings <- list()
  log <- function(name) {
    if (!is.null(observe)) observe(name)
  }
  normalizer <- function(name) {
    force(name)
    function(x) {
      log(name)
      x
    }
  }
  for (name in plan$normalize) {
    bindings[[name]] <- normalizer(name)
  }
  if (length(plan$validate)) {
    bindings[[plan$validate]] <- function(params) {
      log(plan$validate)
      invisible(NULL)
    }
  }
  if (length(plan$formatter)) {
    bindings[[plan$formatter]] <- function(state) {
      log(plan$formatter)
      value <- state$result
      if (!is.null(observe)) {
        attr(value, 'formatted') <- TRUE
      }
      value
    }
  }
  if (length(plan$callback)) {
    # The stock dispatcher looks up rules in its own environment. Give it
    # only the declared chains and stand-ins. Never call a custom dispatcher.
    if (plan$standard) {
      executor <- get(
        plan$callback,
        asNamespace(case$package),
        inherits = FALSE
      )
      source <- paste(
        deparse(body(executor), width.cutoff = 500L),
        collapse = ' '
      )
      if (!identical(source, .specmill_dispatcher_body)) {
        stop('Hook dispatcher changed. Regenerate before testing.')
      }
      isolated <- new.env(parent = baseenv())
      environment(executor) <- isolated
      isolated$run_hook <- executor
      isolated$read_hook_config <- function() {
        stats::setNames(list(plan$chains), case$wrapper)
      }
      rule <- function(name) {
        force(name)
        function(state) {
          log(name)
          state
        }
      }
      for (name in unique(unlist(plan$chains))) {
        isolated[[name]] <- rule(name)
      }
    }
    bindings[[plan$callback]] <- function(fn_name, hook_type, data) {
      stopifnot(
        identical(fn_name, case$wrapper),
        hook_type %in% names(plan$chains)
      )
      log(hook_type)
      if (plan$standard) {
        data <- executor(fn_name, hook_type, data)
      }
      if (hook_type == 'pre_request') data else data$result
    }
  }
  if (length(bindings)) {
    do.call(
      testthat::local_mocked_bindings,
      c(bindings, list(.package = case$package, .env = env))
    )
  }
}

.specmill_hooks <- function(case) {
  events <- character()
  record <- function(name) events <<- c(events, name)
  .specmill_callbacks(case, observe = record)
  index <- 0L
  send <- function(...) {
    record(case$helper)
    index <<- index + 1L
    if (index > length(case$ids)) {
      stop('Unexpected helper invocation')
    }
    if (!is.null(case$order)) {
      return(case$order$reply)
    }
    id <- case$ids[[index]]
    if (id == 0L) list() else list(list(id = id))
  }
  bindings <- stats::setNames(list(send), case$helper)
  do.call(
    testthat::local_mocked_bindings,
    c(bindings, list(.package = case$package, .env = environment()))
  )
  batching <- paste0(sub('^[.]', '', case$helper), '.batching')
  opts <- list(response_cache = FALSE, dry_run = FALSE)
  opts[[batching]] <- list(max_items = case$batch_limit, concurrency = 1L)
  names(opts) <- paste0(case$prefix, '.', names(opts))
  opts$httr2_mock <- function(...) stop('Unexpected HTTP during a hook test')
  withr::local_options(opts)
  result <- do.call(getExportedValue(case$package, case$wrapper), case$inputs)
  testthat::expect_identical(events, case$events)
  attr(result, 'pagination') <- attr(result, 'failed') <- NULL
  expected <- if (!is.null(case$order)) {
    case$order$expected
  } else {
    lapply(case$ids[case$ids > 0L], function(id) list(id = id))
  }
  if (case$formatted) {
    attr(expected, 'formatted') <- TRUE
  }
  testthat::expect_identical(result, expected)
}
