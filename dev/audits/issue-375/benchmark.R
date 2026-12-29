# Replay the 0.5.17 walkthrough in a fresh R session. See README.md.
setup_baseline <- function(dataset, route) {
  stopifnot(
    dataset %in% c('catalogue', 'aqs'),
    route %in% c('prompted', 'scripted', 'path'),
    as.character(utils::packageVersion('specmill')) == '0.5.17'
  )
  aqs <- dataset == 'aqs'
  prompted <- route == 'prompted'
  package <- paste0(dataset, 'trial')
  root <- tempfile(package)
  on.exit(unlink(root, recursive = TRUE), add = TRUE)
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
    # A separate interactive session reads the actual prompts from stdin.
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
      base_url = base,
      naming = naming,
      name_case = 'snake_case'
    )
    print(preview$diagnostics)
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
  generate <- function(mode) {
    result <- specmill::generate_client(
      root,
      config = 'specmill.yml',
      mode = mode,
      validation = if (!aqs) FALSE
    )
    stopifnot(
      length(result$operations) == (if (aqs) 79L else 4L),
      !length(result$diagnostics)
    )
  }
  if (aqs && route != 'path') {
    error <- tryCatch(generate('plan'), error = conditionMessage)
    stopifnot(is.character(error), grepl('Operation name collision', error))
    mark('blocked')
    service <- file.path(root, 'apis/qa_annual_performance_evaluations.yml')
    lines <- readLines(service)
    index <- grep('^  GET /qaAnnualPerformanceEvaluations/byPQAO:', lines)
    stopifnot(length(index) == 1L)
    lines[index] <- sub(
      ': .*',
      ': qa_annual_performance_evaluations_by_pqao',
      lines[index]
    )
    writeLines(lines, service)
  }
  generate('plan')
  mark('planned')
  generate('apply')
  mark('wrappers')
  generate('check')
  mark('checked')

  wrapper <- if (!aqs) {
    'get_item'
  } else if (prompted) {
    'serviceAvailable'
  } else {
    'service_available'
  }
  inputs <- if (aqs) list() else list(item_id = 'item-1', language = 'en')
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
  request <- do.call(runtime[[wrapper]], inputs)
  expected_url <- if (aqs) {
    'https://aqs.epa.gov/data/api/serviceAvailable'
  } else {
    'https://api.example.org/items/item-1?language=en'
  }
  stopifnot(
    identical(request$method, 'GET'),
    identical(request$url, expected_url)
  )
  mark('request')

  # Persist one independently specified fixture following the testing guide.
  args <- list(
    method = 'GET',
    path = if (aqs) '/serviceAvailable' else '/items/{item_id}',
    path_params = if (aqs) list() else list(item_id = 'item-1'),
    query = if (aqs) list() else list(language = 'en'),
    body = NULL,
    request_controls = list(
      timeout = 30L,
      max_retries = 0L,
      retry_writes = FALSE,
      throttle = list(capacity = 5L, fill_time_s = 1L)
    ),
    server = if (aqs) {
      list(url = 'https://aqs.epa.gov/data/api')
    } else {
      list(
        diagnostic = 'Relative server URL requires a recorded origin or explicit base URL override'
      )
    }
  )
  if (aqs) {
    args$auth <- list()
  }
  response <- list(id = 'item-1')
  contract <- list(
    inputs = inputs,
    calls = list(list(
      helper = 'api_request',
      arguments = args,
      response = response
    )),
    result = response
  )
  fixture <- 'tests/testthat/fixtures/contracts.rds'
  dir.create(dirname(file.path(root, fixture)), recursive = TRUE)
  saveRDS(stats::setNames(list(contract), wrapper), file.path(root, fixture))
  cat(
    paste0('\ncontracts_file: ', fixture, '\n'),
    file = file.path(
      root,
      if (aqs) 'apis/available.yml' else 'apis/default.yml'
    ),
    append = TRUE
  )
  writeLines(
    c(
      'library(testthat)',
      paste0('library(', package, ')'),
      sprintf("test_check('%s')", package)
    ),
    file.path(root, 'tests/testthat.R')
  )
  for (mode in c('plan', 'apply', 'check')) {
    generate(mode)
    mark(paste0('test_', mode))
  }
  result <- testthat::test_local(
    root,
    reporter = 'silent',
    stop_on_failure = TRUE
  )
  tests <- as.data.frame(result)
  stopifnot(
    nrow(tests) == 1L,
    tests$file == paste0('test-contract-', wrapper, '.R'),
    !tests$skipped,
    tests$passed >= 2L
  )
  mark('passed')
}

if (sys.nframe() == 0L) {
  args <- commandArgs(trailingOnly = TRUE)
  stopifnot(length(args) == 2L)
  setup_baseline(args[[1L]], args[[2L]])
}
