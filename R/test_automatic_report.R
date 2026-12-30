# Only inspect syntax when a service file differs. Never source a client test
# in the generation or reporting process.
automatic_expressions <- function(text) {
  expressions <- tryCatch(
    parse(text = text, keep.source = FALSE),
    error = function(e) list()
  )
  calls <- Filter(
    function(x) {
      is.call(x) &&
        length(x) == 3L &&
        identical(x[[1L]], quote(testthat::test_that)) &&
        is.character(x[[2L]]) &&
        length(x[[2L]]) == 1L
    },
    as.list(expressions)
  )
  names(calls) <- vapply(calls, `[[`, character(1), 2L)
  calls
}

automatic_file_status <- function(root, cases, desired) {
  if (!NROW(cases)) {
    return(cases)
  }
  current <- function(file) {
    path <- project_path(root, file)
    file.exists(path) &&
      (is.null(desired[[file]]) || identical(file_text(path), desired[[file]]))
  }
  helpers <- current(automatic_helper_file) && current(replay_runner_file)
  cases$test_present <- cases$test_current <- cases$file_current <- NA
  for (file in unique(stats::na.omit(cases$file))) {
    index <- which(cases$file == file)
    fresh <- current(file)
    cases$file_current[index] <- fresh
    cases$test_present[index] <- fresh
    cases$test_current[index] <- fresh && helpers
    path <- project_path(root, file)
    if (fresh || !file.exists(path)) {
      next
    }
    actual <- automatic_expressions(file_text(path))
    expected <- automatic_expressions(desired[[file]])
    for (i in index) {
      name <- cases$test[[i]]
      cases$test_present[i] <- name %in% names(actual)
      cases$test_current[i] <- helpers &&
        cases$test_present[i] &&
        sum(names(actual) == name) == 1L &&
        identical(actual[[name]], expected[[name]])
    }
  }
  cases
}

# An old file-only result can still describe reviewed tests. It cannot identify
# any one automatic case. If a case appears twice, keep the worse outcome.
automatic_execution <- function(cases, results) {
  status <- rep('not run', nrow(cases))
  if (is.null(results) || !'test' %in% names(results)) {
    return(status)
  }
  key <- function(file, test) {
    paste(basename(as.character(file)), test, sep = '\n')
  }
  ids <- key(cases$file, cases$test)
  supplied <- key(results$file, results$test)
  ran <- split(seq_len(nrow(results)), supplied)
  direct <- which(cases$required & ids %in% names(ran))
  for (i in direct) {
    at <- ran[[ids[[i]]]]
    failed <- results$failed[at] > 0L | as.logical(results$error[at])
    skipped <- as.logical(results$skipped[at])
    status[i] <- if (any(failed, na.rm = TRUE)) {
      'failed'
    } else if (any(skipped, na.rm = TRUE)) {
      'skipped'
    } else if (
      anyNA(failed) ||
        anyNA(skipped) ||
        ('passed' %in% names(results) && !isTRUE(all(results$passed[at] > 0L)))
    ) {
      'not run'
    } else {
      'passed'
    }
  }
  status
}

report_automatic <- function(service, plan, results) {
  routes <- service$routes
  cases <- plan$automatic_tests
  if (NROW(cases)) {
    cases <- cases[cases$service == routes$service[1L], , drop = FALSE]
  }
  if (NROW(cases)) {
    cases$case_id <- paste(
      cases$service,
      cases$route,
      cases$layer,
      cases$case,
      sep = ' | '
    )
    cases$required <- !is.na(cases$test) & is.na(cases$shared_with)
    cases$execution <- automatic_execution(cases, results)
    cases$passed <- cases$required &
      cases$test_current &
      cases$execution == 'passed'
    cases$selection <- routes$selection[match(cases$route, routes$route)]
    cases$support <- routes$support[match(cases$route, routes$route)]
  } else {
    cases <- data.frame(
      test_present = logical(),
      test_current = logical(),
      required = logical(),
      passed = logical()
    )
  }
  baseline <- cases$layer == 'wrapper' & cases$case == 'request'
  if (NROW(routes)) {
    routes$automatic_eligible <- routes$route %in%
      cases$route[baseline & cases$required]
    routes$automatic_passed <- routes$route %in%
      cases$route[baseline & cases$passed]
    blocked <- !is.na(cases$reason) &
      !cases$route %in% routes$route[routes$automatic_eligible]
    routes$automatic_reason <- cases$reason[blocked][match(
      routes$route,
      cases$route[blocked]
    )] %or%
      NA_character_
    service$routes <- routes
  }
  service$summary <- c(
    service$summary,
    list(
      automatic_eligible = sum(routes$automatic_eligible),
      automatic_wrappers_passed = sum(routes$automatic_passed),
      automatic_required = sum(cases$required),
      automatic_passed = sum(cases$passed),
      automatic_missing = sum(cases$required & !cases$test_present),
      automatic_stale = sum(
        cases$required & cases$test_present & !cases$test_current
      ),
      automatic_failed = sum(cases$required & cases$execution == 'failed'),
      automatic_skipped = sum(cases$required & cases$execution == 'skipped'),
      automatic_not_run = sum(cases$required & cases$execution == 'not run'),
      automatic_review = sum(!is.na(cases$reason))
    )
  )
  service$automatic <- cases
  service
}

check_automatic_report <- function(report) {
  if (!report$automatic_tests) {
    stop('Enable automatic_tests: true in project YAML and regenerate first.')
  }
  cases <- do.call(rbind, lapply(report$services, `[[`, 'automatic'))
  routes <- do.call(rbind, lapply(report$services, `[[`, 'routes'))
  selected <- routes$selection == 'selected'
  counts <- paste(
    sum(routes$automatic_eligible),
    'eligible of',
    sum(selected),
    'selected'
  )
  missing <- selected &
    !routes$automatic_eligible &
    is.na(routes$automatic_reason)
  if (any(missing)) {
    stop(
      'No automatic case or explanation for ',
      routes$service[which(missing)[1L]],
      ' ',
      routes$route[which(missing)[1L]],
      '. Inspect the generation plan.'
    )
  }
  if (!any(cases$required)) {
    stop(
      'No automatic cases to verify (',
      counts,
      '). Inspect the generation plan.'
    )
  }
  problem <- cases$execution
  problem[cases$required & !cases$test_current] <- 'stale'
  problem[cases$required & !cases$test_present] <- 'missing'
  bad <- which(cases$required & !cases$passed)
  if (length(bad)) {
    show <- utils::head(bad, 5L)
    stop(
      'Automatic tests incomplete (',
      counts,
      ', ',
      length(bad),
      ' cases). ',
      paste(
        paste(cases$test[show], problem[show], 'in', cases$file[show]),
        collapse = ', '
      ),
      '. Inspect the plan, regenerate stale tests and supply a full test run.',
      call. = FALSE
    )
  }
  if (any(cases$required & !cases$file_current)) {
    stop(
      'Automatic test file is stale. Inspect the generation plan and regenerate.'
    )
  }
  invisible(report)
}
