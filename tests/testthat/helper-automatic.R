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
      rows$problem <- rep('', nrow(rows))
      for (i in broken) {
        details <- Filter(
          function(x) !inherits(x, 'expectation_success'),
          results[[i]]$results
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

# Change one statement only in the temporary client's R source. Keep its
# generated expectations fixed, including the identity of the failed test.
automatic_fault <- function(root, file, before, after) {
  path <- file.path(root, 'R', file)
  original <- readLines(path)
  on.exit(writeLines(original, path), add = TRUE)
  changed <- sub(before, after, original, fixed = TRUE)
  stopifnot(sum(changed != original) == 1L)
  writeLines(changed, path)
  result <- automatic_run(root, fail = FALSE)
  result[result$failed > 0 & !result$error, , drop = FALSE]
}
