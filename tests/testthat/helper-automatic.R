# Exercise the generated package in a clean session, including its own helpers.
automatic_client <- function(
  root,
  schema = system.file(
    'catalogue/schema.json',
    package = 'specmill',
    mustWork = TRUE
  ),
  ...
) {
  specmill::initialize_client(
    root,
    schema,
    package = 'autotrial',
    title = 'Offline Test Client',
    author = list(
      given = 'Example',
      family = 'Maintainer',
      email = 'you@example.org'
    ),
    license = 'MIT + file LICENSE',
    base_url = 'https://api.example.org',
    ...
  )
  cat(
    '\nautomatic_tests: true\n',
    file = file.path(root, 'specmill.yml'),
    append = TRUE
  )
}

automatic_generate <- function(root, mode = 'apply', ...) {
  specmill::generate_client(root, config = 'specmill.yml', mode = mode, ...)
}

automatic_run <- function(
  root,
  filter = 'automatic',
  fail = TRUE,
  check_env = character()
) {
  callr::r(
    function(root, filter, fail, check_env) {
      if (length(check_env)) {
        before <- Sys.getenv(check_env, unset = NA_character_)
      }
      results <- testthat::test_local(
        root,
        filter = filter,
        reporter = 'silent',
        stop_on_failure = FALSE
      )
      if (
        length(check_env) &&
          !identical(before, Sys.getenv(check_env, unset = NA_character_))
      ) {
        stop('A test changed the caller environment')
      }
      rows <- as.data.frame(results)
      broken <- which(rows$error | rows$failed > 0 | rows$skipped)
      if (!nrow(rows)) {
        stop('No generated tests ran')
      }
      rows$problem <- rows$failure <- rep('', nrow(rows))
      for (i in broken) {
        details <- Filter(
          function(x) !inherits(x, 'expectation_success'),
          results[[i]]$results
        )
        failures <- Filter(
          function(x) inherits(x, 'expectation_failure'),
          details
        )
        rows$failure[i] <- paste(
          vapply(failures, '[[', character(1), 'message'),
          collapse = ' '
        )
        rows$problem[i] <- paste(
          vapply(details, '[[', character(1), 'message'),
          collapse = ' '
        )
      }
      if (fail && length(broken)) {
        show <- head(broken, 5L)
        stop(
          paste(rows$test[show], rows$problem[show], collapse = '\n'),
          call. = FALSE
        )
      }
      rows
    },
    list(root, filter, fail, check_env)
  )
}

automatic_test_hashes <- function(root) {
  dir <- file.path(root, 'tests')
  files <- list.files(dir, recursive = TRUE, all.files = TRUE)
  stats::setNames(as.character(tools::md5sum(file.path(dir, files))), files)
}

# A defect must cause the specified assertion to fail in the named case.
# An error, skip or unrelated failure is never evidence of detection.
expect_detection <- function(result, test, assertion) {
  rows <- result[result$test == test, , drop = FALSE]
  detected <- nrow(rows) == 1L &&
    !rows$error &&
    !rows$skipped &&
    rows$failed > 0L &&
    grepl(assertion, rows$failure, fixed = TRUE)
  expect_true(
    detected,
    info = paste(
      test,
      'needed',
      assertion,
      'but observed',
      paste(rows$problem, collapse = ' ')
    )
  )
}

# Mutate only a disposable client's source and restore the exact bytes even if
# parsing or the harness fails. The expected tests must remain unchanged.
automatic_fault <- function(root, file, before, after, control = FALSE) {
  path <- file.path(root, 'R', file)
  bytes <- readBin(path, 'raw', n = file.size(path))
  hashes <- automatic_test_hashes(root)
  on.exit(writeBin(bytes, path), add = TRUE)
  original <- readLines(path)
  changed <- sub(before, after, original, fixed = TRUE)
  stopifnot(sum(changed != original) == 1L)
  writeLines(changed, path)
  parse(file = path)
  result <- automatic_run(root, fail = control)
  stopifnot(identical(automatic_test_hashes(root), hashes))
  if (control) {
    return(result)
  }
  result[result$failed > 0 & !result$error, , drop = FALSE]
}

# DCF may wrap a version constraint across lines. Compare whole package
# entries independently of the package order in the scaffold.
client_test_suggests <- function(description) {
  entries <- trimws(strsplit(description[1L, 'Suggests'], ',', fixed = TRUE)[[
    1L
  ]])
  entries <- gsub('[[:space:]]+', ' ', entries)
  stopifnot(all(
    c(
      'callr',
      'httpuv',
      'later',
      'promises',
      'testthat (>= 3.2.0)',
      'vcr (>= 2.0.0)',
      'withr',
      'yaml'
    ) %in%
      entries
  ))
  entries
}
