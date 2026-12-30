write_github_outputs <- function(values) {
  path <- Sys.getenv('GITHUB_OUTPUT')
  if (nzchar(path)) {
    stopifnot(!any(grepl('[\r\n]', c(names(values), values))))
    cat(
      paste0(names(values), '=', values, '\n'),
      file = path,
      append = TRUE,
      sep = ''
    )
  }
  invisible(values)
}

#' Run sourceable maintenance commands
#'
#' Adapt the shared generator to existing wrapper/test command flags and locate a client root from a maintenance script.
#'
#' Unlike generate_client(), generation_command() defaults to apply. For stubs use --plan or --check; for tests use --dry-run, --check, or --generate. --help prints usage. The fixed-contract --check and --generate modes require contracts for every selected operation. With kind = "tests", --check-automatic checks supplied results against the current offline plan without running tests or editing the client. Summary values are written to GITHUB_OUTPUT when set. script_root() walks upward from the matching script to DESCRIPTION.
#'
#' @param root Explicit existing client root directory.
#' @param args Character vector of command flags. Use explicit values when calling from a sourced interactive script.
#' @param kind `stubs` reconciles wrappers and documentation, plus tests when project YAML declares `automatic_tests`. `tests` reconciles tests with strict fixed-contract coverage on apply and check. Both default to apply.
#' @param config Project YAML path relative to root, or client hook configuration for hook validation.
#' @param callbacks Explicit environment containing named development callbacks.
#' @param results For `--check-automatic`, the result of running testthat in the client, as accepted by [testing_report()].
#' @return generation_command() invisibly returns the generation result, a [testing_report()] for `--check-automatic`, or NULL for help, and propagates errors. script_root() returns a normalized absolute package root or errors if it cannot locate the script/package.
#' @seealso [Step-by-step guide](https://seanthimons.github.io/specmill/articles/maintenance.html).
#' @export
generation_command <- function(
  root,
  args = character(),
  kind = c('stubs', 'tests'),
  config = 'specmill.yml',
  callbacks = new.env(parent = emptyenv()),
  results = NULL
) {
  kind <- match.arg(kind)
  if (any(args %in% c('--help', '-h'))) {
    cat(
      if (kind == 'tests') {
        paste0(
          'Generate fixed offline contracts: --generate (default), --check, --dry-run.\n',
          'Check automatic offline cases: --check-automatic with results supplied from R.\n'
        )
      } else {
        'Generate wrappers, documentation and configured tests: apply (default), --check, --plan.\n'
      }
    )
    return(invisible(NULL))
  }
  if (kind == 'tests' && identical(args, '--check-automatic')) {
    report <- tryCatch(
      testing_report(root, config, callbacks, results, check_automatic = TRUE),
      error = function(error) {
        write_github_outputs(c(check_status = 'fail'))
        stop(error)
      }
    )
    total <- function(field) {
      sum(vapply(report$services, function(s) s$summary[[field]], numeric(1)))
    }
    values <- c(
      selected = total('selected'),
      eligible = total('automatic_eligible'),
      cases_passed = total('automatic_passed'),
      review = total('automatic_review')
    )
    write_github_outputs(c(check_status = 'pass', values))
    cat(
      'Automatic offline tests passed. ',
      values[['cases_passed']],
      ' cases, ',
      values[['eligible']],
      ' eligible of ',
      values[['selected']],
      ' selected, ',
      values[['review']],
      ' for review.\n',
      sep = ''
    )
    return(invisible(report))
  }
  modes <- intersect(
    args,
    if (kind == 'tests') {
      c('--generate', '--check', '--dry-run')
    } else {
      c('--check', '--plan')
    }
  )
  if (length(modes) > 1L) {
    stop('Choose only one generation mode')
  }
  allowed <- if (kind == 'tests') {
    c('--generate', '--check', '--dry-run')
  } else {
    c('--check', '--plan')
  }
  if (length(setdiff(args, allowed))) {
    stop(
      'Unknown generation argument: ',
      paste(setdiff(args, allowed), collapse = ', ')
    )
  }
  mode <- if ('--check' %in% args) {
    'check'
  } else if (any(c('--dry-run', '--plan') %in% args)) {
    'plan'
  } else {
    'apply'
  }
  root <- normalizePath(root, winslash = '/', mustWork = TRUE)
  before <- list.files(root, recursive = TRUE)
  # A project that explicitly opts out also needs to retire owned cases.
  tests_policy <- kind == 'stubs' &&
    'automatic_tests' %in% names(read_config_yaml(project_path(root, config)))
  gaps <- if (kind == 'tests') {
    inspection <- inspect_client(root, config, callbacks)
    sum(vapply(inspection$coverage, `[[`, integer(1), 'total')) -
      sum(vapply(inspection$operations, `[[`, logical(1), 'contract_declared'))
  } else {
    0L
  }
  if (gaps && mode != 'plan') {
    write_github_outputs(c(
      tests_generated = 0,
      tests_skipped = 0,
      tests_removed = 0,
      check_status = 'fail',
      gaps_remaining = gaps
    ))
    stop('Selected operations are missing fixed contracts: ', gaps)
  }
  result <- tryCatch(
    generate_client(
      root,
      config = config,
      callbacks = callbacks,
      mode = mode,
      artifacts = if (kind == 'tests') {
        'tests'
      } else {
        c('wrappers', 'documentation', if (tests_policy) 'tests')
      }
    ),
    error = function(error) {
      if (kind == 'tests') {
        write_github_outputs(c(
          tests_generated = 0,
          tests_skipped = 0,
          tests_removed = 0,
          check_status = 'fail',
          gaps_remaining = 'unknown'
        ))
      }
      stop(error)
    }
  )
  records <- Filter(
    function(x) startsWith(x$file, if (kind == 'tests') 'tests/' else 'R/'),
    result$files
  )
  changed <- Filter(function(x) x$action == 'write', records)
  created <- sum(!vapply(changed, `[[`, character(1), 'file') %in% before)
  updated <- length(changed) - created
  actions <- vapply(records, `[[`, character(1), 'action')
  print(table(actions))
  print_automatic_cases(result$automatic_tests)
  if (mode == 'plan') {
    pending <- Filter(
      function(x) !x$action %in% c('unchanged', 'retained'),
      result$files
    )
    if (length(pending)) {
      print(
        data.frame(
          file = vapply(pending, `[[`, character(1), 'file'),
          action = vapply(pending, `[[`, character(1), 'action')
        ),
        row.names = FALSE
      )
    }
    if (length(result$diagnostics)) print(result$diagnostics)
  }
  if (kind == 'stubs' && mode == 'apply') {
    write_github_outputs(c(
      stubs_generated = length(changed),
      stubs_created = created,
      stubs_appended = updated,
      stubs_skipped = sum(actions == 'unchanged'),
      stubs_protected = sum(actions == 'protected'),
      drift_count = length(result$drift),
      drift_endpoints = length(unique(vapply(
        result$drift,
        `[[`,
        character(1),
        'endpoint'
      )))
    ))
  }
  if (kind == 'tests') {
    values <- c(
      tests_generated = length(changed),
      tests_created = created,
      tests_updated = updated,
      tests_skipped = sum(actions == 'protected'),
      tests_unchanged = sum(actions == 'unchanged'),
      tests_removed = sum(actions == 'remove'),
      check_status = if (mode == 'plan') {
        'dry_run'
      } else if (gaps) {
        'fail'
      } else {
        'pass'
      },
      gaps_remaining = gaps
    )
    write_github_outputs(values)
  }
  invisible(result)
}
