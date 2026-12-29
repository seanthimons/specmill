# Repeat the two frozen tasks in issue-375/walkthrough.md. Run from the
# repository root with an installed specmill. All outputs stay outside Git.
client_library <- function(work) {
  path <- file.path(work, 'deps')
  stopifnot(dir.create(path))
  # On Linux, share installed dependencies without copying the toolkit or
  # reusing a previously installed trial client.
  for (lib in setdiff(.libPaths(), .Library)) {
    pkgs <- list.dirs(lib, recursive = FALSE, full.names = FALSE)
    pkgs <- setdiff(
      pkgs,
      c('specmill', 'cataloguetrial', 'aqstrial', 'adopttrial', 'aqsually')
    )
    src <- file.path(lib, pkgs)
    keep <- file.exists(file.path(src, 'DESCRIPTION')) &
      !file.exists(file.path(path, pkgs))
    if (any(keep)) {
      stopifnot(file.symlink(src[keep], file.path(path, pkgs[keep])))
    }
  }
  normalizePath(path)
}

# Only the parent uses specmill. Run the ordinary package suite in a fresh
# session whose library cannot resolve it. Return no captured request data.
client_tests <- function(root, lib) {
  callr::r(
    function(root) {
      stopifnot(!requireNamespace('specmill', quietly = TRUE))
      started <- proc.time()[['elapsed']]
      run <- testthat::test_local(
        root,
        reporter = 'silent',
        stop_on_failure = FALSE
      )
      seconds <- proc.time()[['elapsed']] - started
      rows <- as.data.frame(run)
      stopifnot(nrow(rows) > 0L, !'specmill' %in% loadedNamespaces())
      list(
        results = rows[c(
          'file',
          'test',
          'passed',
          'failed',
          'skipped',
          'error',
          'warning'
        )],
        seconds = seconds
      )
    },
    args = list(root = root),
    libpath = c(lib, .Library),
    user_profile = FALSE,
    env = c(
      callr::rcmd_safe_env(),
      CI = 'true',
      AQS_EMAIL = '',
      AQS_KEY = '',
      AQSUALLY_AQS_API_AUTH = '',
      AQSTRIAL_AQS_API_AUTH = ''
    )
  )
}

endpoint_results <- function(root, results, n) {
  bad <- subset(
    results,
    failed > 0 | error | skipped | warning > 0 | passed < 1
  )
  if (nrow(bad)) {
    print(utils::head(bad, 10L))
    stop('Expected every client test to pass without warnings or skips')
  }
  report <- specmill::testing_report(
    root,
    results = results,
    check_automatic = TRUE
  )
  cases <- do.call(rbind, lapply(report$services, function(x) x$automatic))
  direct <- subset(cases, layer == 'wrapper' & case == 'request' & required)
  http <- subset(cases, layer == 'http' & case == 'request' & required)
  count <- function(field) {
    sum(vapply(report$services, function(x) x$summary[[field]], numeric(1)))
  }
  stopifnot(
    count('selected') == n,
    count('automatic_eligible') == n,
    nrow(direct) == n,
    !anyDuplicated(direct$wrapper),
    all(direct$passed),
    nrow(http) == n,
    setequal(http$wrapper, direct$wrapper),
    all(http$passed)
  )
  cat(
    'services',
    length(report$services),
    'wrappers',
    n,
    'tests',
    nrow(results),
    'automatic',
    sum(cases$required),
    'shared',
    sum(!is.na(cases$shared_with)),
    'review',
    count('automatic_review'),
    'contracts',
    count('contracts_declared'),
    'scenarios',
    count('scenarios_declared'),
    'hook cases',
    count('hook_cases_declared'),
    '\n'
  )
  tab <- direct[c('service', 'route', 'wrapper', 'execution')]
  names(tab)[4] <- 'wrapper_request'
  tab$http_request <- http$execution[match(tab$wrapper, http$wrapper)]
  tab$cases_passed <- vapply(
    tab$wrapper,
    function(name) sum(cases$passed[cases$wrapper == name]),
    integer(1)
  )
  stopifnot(sum(tab$cases_passed) == count('automatic_passed'))
  tab[order(tab$service, tab$route, method = 'radix'), ]
}

benchmark <- function(dataset, route, work) {
  stopifnot(
    dataset %in% c('catalogue', 'aqs'),
    route %in% c('prompted', 'scripted', 'path')
  )
  aqs <- dataset == 'aqs'
  prompted <- route == 'prompted'
  stopifnot(aqs || route != 'path', dir.create(work))
  work <- normalizePath(work)
  lib <- client_library(work)
  package <- paste0(dataset, 'trial')
  root <- file.path(work, package)
  n <- if (aqs) 79L else 4L
  schema <- if (aqs) {
    normalizePath(Sys.getenv('AQS_SCHEMA'), mustWork = TRUE)
  } else {
    system.file('catalogue/schema.json', package = 'specmill', mustWork = TRUE)
  }
  hash <- if (aqs) {
    '9bea55cacfff11a04e56b8e18a7477d6af3ea284042d10d7322da049413a092b'
  } else {
    '16033419bc86fca7c99e6a41c870a30bb969c9e5161fa6dbeb93affe79b99f79'
  }
  stopifnot(identical(digest::digest(file = schema, algo = 'sha256'), hash))
  base <- if (!aqs) 'https://api.example.org'
  naming <- if (route == 'path') 'path' else 'operation_id'
  start <- proc.time()[['elapsed']]
  mark <- function(stage) {
    cat(
      'elapsed',
      dataset,
      route,
      stage,
      proc.time()[['elapsed']] - start,
      '\n'
    )
  }

  if (prompted) {
    answers <- c(
      schema,
      root,
      package,
      'Example Client',
      'Example',
      'Maintainer',
      'you@example.org',
      'MIT + file LICENSE',
      if (aqs) '' else base,
      '',
      'y',
      'n'
    )
    status <- system2(
      file.path(R.home('bin'), 'R'),
      c('--vanilla', '--quiet', '--interactive', '--no-readline'),
      input = c(
        'options(error = function() quit(status = 1))',
        'specmill::setup_client()',
        answers,
        "quit('no')"
      )
    )
    stopifnot(status == 0L, file.exists(file.path(root, 'specmill.yml')))
  } else {
    preview <- specmill::configure_client(
      root,
      schema,
      package = package,
      naming = naming,
      name_case = 'snake_case',
      base_url = base
    )
    print(preview$blockers)
    specmill::initialize_client(
      root,
      schema,
      package = package,
      title = 'Example Client',
      author = list(
        given = 'Example',
        family = 'Maintainer',
        email = 'you@example.org'
      ),
      license = 'MIT + file LICENSE',
      base_url = base,
      naming = naming,
      name_case = 'snake_case'
    )
  }
  mark('initialized')
  if (aqs && route != 'path') {
    # Apply the same reviewed name as #375, this time at preview, before
    # a failed plan. Retain the other route's public name.
    path <- file.path(root, 'apis/qa_annual_performance_evaluations.yml')
    lines <- readLines(path)
    index <- grep('^  GET /qaAnnualPerformanceEvaluations/byPQAO:', lines)
    stopifnot(length(index) == 1L)
    lines[index] <- sub(
      ': .*',
      ': qa_annual_performance_evaluations_by_pqao',
      lines[index]
    )
    writeLines(lines, path)
  }
  generate <- function(mode) {
    result <- specmill::generate_client(
      root,
      config = 'specmill.yml',
      mode = mode
    )
    stopifnot(
      length(result$operations) == n,
      !length(result$diagnostics),
      nrow(result$automatic_tests) >= n
    )
    result
  }
  plan <- generate('plan')
  mark('planned')
  applied <- generate('apply')
  mark('wrappers')
  checked <- generate('check')
  mark('checked')

  # Compare the full, independently specified GET in dry-run mode.
  runtime <- new.env(parent = baseenv())
  for (name in c(
    'api_request',
    'api_validation',
    if (aqs) 'api_auth',
    if (aqs) 'available' else 'get_item'
  )) {
    sys.source(file.path(root, 'R', paste0(name, '.R')), runtime)
  }
  withr::local_options(list(
    aqstrial.dry_run = TRUE,
    cataloguetrial.dry_run = TRUE
  ))
  request <- if (!aqs) {
    runtime$get_item('item-1', language = 'en')
  } else if (prompted) {
    runtime$serviceAvailable()
  } else {
    runtime$service_available()
  }
  url <- if (aqs) {
    'https://aqs.epa.gov/data/api/serviceAvailable'
  } else {
    'https://api.example.org/items/item-1?language=en'
  }
  stopifnot(identical(request$method, 'GET'), identical(request$url, url))
  mark('request')
  run <- client_tests(root, lib)
  mark('tested')
  cat('test seconds', run$seconds, '\n')
  saveRDS(run$results, file.path(work, 'results.rds'))
  endpoints <- endpoint_results(root, run$results, n)
  mark('verified')
  utils::write.csv(
    endpoints,
    file.path(work, 'endpoints.csv'),
    row.names = FALSE
  )
  files <- list.files(
    file.path(root, 'tests'),
    recursive = TRUE,
    full.names = TRUE
  )
  cat('test files', length(files), 'bytes', sum(file.size(files)), '\n')
  stopifnot(length(files) == (if (aqs) 19L else 3L))
  hashes <- function() {
    tools::md5sum(list.files(
      root,
      all.files = TRUE,
      recursive = TRUE,
      full.names = TRUE
    ))
  }
  before <- hashes()
  again <- generate('apply')
  stopifnot(
    identical(before, hashes()),
    all(vapply(again$files, function(f) f$action == 'unchanged', logical(1)))
  )
  mark('stable')
}

if (sys.nframe() == 0L) {
  args <- commandArgs(TRUE)
  stopifnot(length(args) == 3L)
  benchmark(args[1], args[2], args[3])
}
