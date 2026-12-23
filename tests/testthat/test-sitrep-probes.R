test_that('only approved probes run online with exact paths, bounded transport and component evidence', {
  listener <- sitrep_listener()
  root <- withr::local_tempdir()
  routes <- c(
    ready = 'GET',
    login = 'GET',
    denied = 'GET',
    unsupported = 'HEAD',
    throttle = 'GET',
    down = 'GET',
    redirect = 'GET',
    missing = 'GET',
    version = 'HEAD',
    unapproved = 'GET'
  )
  base <- paste0(listener$url, '/private-sentinel/api')
  sitrep_probe_client(root, base, routes)
  approved <- setdiff(names(routes), 'unapproved')
  probes <- stats::setNames(
    lapply(approved, function(id) {
      approved_probe(paste0(routes[[id]], ' /', id))
    }),
    approved
  )
  probes$version$kind <- 'reachability'
  probes$duplicate <- probes$ready
  probes$base <- approved_probe()
  sitrep_policy(root, probes)
  sitrep_generate(root, 'plan')
  sitrep_generate(root)
  sitrep_generate(root, 'check')
  runtime <- sitrep_runtime(root)
  runtime$api_request <- function(...) stop('wrapper helper must not run')
  runtime$probe_ready <- function(...) stop('wrapper must not run')
  withr::local_options(list(
    probeclient.request = list(max_retries = 3L, timeout = 90),
    probeclient.dry_run = FALSE
  ))
  withr::local_envvar(c(PROBECLIENT_KEY = 'private-sentinel'))
  capture.output(offline <- runtime$ProbeClient_sitrep())
  expect_true(all(offline$checks$outcome == 'skipped'))
  expect_true(all(offline$checks$reason == 'Offline'))
  options(probeclient.dry_run = TRUE)
  capture.output(dry <- runtime$ProbeClient_sitrep(online = TRUE))
  expect_true(all(dry$checks$reason == 'Dry run'))
  expect_length(listener$calls(), 0L)
  options(probeclient.dry_run = FALSE)
  log <- withr::local_tempfile()
  lines <- capture.output(
    result <- runtime$ProbeClient_sitrep(online = TRUE, log_file = log)
  )
  checks <- result$checks
  expect_identical(lines, readLines(log))
  expect_false(any(grepl(
    'private-sentinel|probe.invalid|X-Secret|/unapproved',
    c(lines, deparse(result))
  )))
  expect_equal(nrow(checks), length(probes))
  expect_setequal(checks$component, names(probes))
  expect_false(anyDuplicated(checks$id) > 0L)
  expect_true(all(is.finite(checks$elapsed_ms) & checks$elapsed_ms >= 0))
  expect_true(all(vapply(
    checks$http_status,
    function(x) any(grepl(paste0('HTTP ', x), lines)),
    logical(1)
  )))
  expect_true(any(grepl('reachability only', lines, fixed = TRUE)))
  expected <- c(
    ready = 'healthy',
    login = 'authentication_required',
    denied = 'access_denied',
    unsupported = 'head_unsupported',
    throttle = 'throttled',
    down = 'server_error',
    redirect = 'redirect',
    missing = 'http_error',
    version = 'reachable',
    duplicate = 'healthy',
    base = 'reachable'
  )
  ordered <- checks[match(names(expected), checks$component), ]
  expect_identical(ordered$outcome, unname(expected))
  expect_identical(
    ordered$http_status,
    c(200L, 401L, 403L, 405L, 429L, 503L, 302L, 404L, 200L, 200L, 200L)
  )
  expect_identical(ordered$elapsed_ms[[1]], ordered$elapsed_ms[[10]])
  expected_calls <- c(
    paste(
      routes[approved],
      paste0('/private-sentinel/api/', approved),
      '0 FALSE'
    ),
    'HEAD /private-sentinel/api 0 FALSE'
  )
  expect_identical(sort(listener$calls()), sort(expected_calls))
})

test_that('a resolver runs only for online checks and retains schema path and override precedence', {
  listener <- sitrep_listener()
  root <- withr::local_tempdir()
  sitrep_probe_client(
    root,
    '/embedded/v2',
    override = paste0(listener$url, '/init')
  )
  file <- file.path(root, 'apis/default.yml')
  service <- yaml::read_yaml(file, handlers = list(seq = function(x) x))
  service$defaults$server <- list(resolver = 'choose_url', key = 'sample')
  yaml::write_yaml(service, file)
  writeLines(
    c(
      'choose_url <- function(key, server) {',
      '  options(sitrep.resolver.calls = getOption("sitrep.resolver.calls", 0L) + 1L)',
      '  message("private-sentinel")',
      '  warning("private-sentinel")',
      '  cat("private-sentinel")',
      '  value <- getOption(paste0("probeclient.", key))',
      '  if (is.null(value)) stop("private-sentinel")',
      '  value',
      '}'
    ),
    file.path(root, 'R/choose_url.R')
  )
  sitrep_policy(
    root,
    list(health = approved_probe('GET /ready'), base = approved_probe())
  )
  withr::local_options(list(
    probeclient.sample = paste0(listener$url, '/resolver'),
    probeclient.dry_run = FALSE,
    probeclient.request = NULL,
    sitrep.resolver.calls = 0L
  ))
  sitrep_generate(root)
  runtime <- sitrep_runtime(root)
  capture.output(report <- runtime$ProbeClient_sitrep())
  expect_true(all(report$checks$target == 'unresolved'))
  options(probeclient.dry_run = TRUE)
  capture.output(report <- runtime$ProbeClient_sitrep(TRUE))
  expect_identical(getOption('sitrep.resolver.calls'), 0L)
  expect_length(listener$calls(), 0L)
  options(probeclient.dry_run = FALSE)
  lines <- capture.output(report <- runtime$ProbeClient_sitrep(TRUE))
  expect_false(any(grepl(
    'private-sentinel|probe.invalid',
    c(lines, deparse(report))
  )))
  expect_setequal(
    listener$calls(),
    c('GET /embedded/v2/ready 0 FALSE', 'HEAD /embedded/v2 0 FALSE')
  )
  expect_true(all(report$checks$target == 'override'))
  options(probeclient.sample = NULL)
  lines <- capture.output(report <- runtime$ProbeClient_sitrep(TRUE))
  expect_false(any(grepl(
    'private-sentinel|probe.invalid',
    c(lines, deparse(report))
  )))
  expect_true(all(
    report$checks$target == 'unresolved' & report$checks$outcome == 'skipped'
  ))
  expect_length(listener$calls(), 2L)
  n <- getOption('sitrep.resolver.calls')
  options(
    probeclient.request = list(base_url = paste0(listener$url, '/forced/'))
  )
  capture.output(report <- runtime$ProbeClient_sitrep(TRUE))
  expect_identical(getOption('sitrep.resolver.calls'), n)
  expect_setequal(
    tail(listener$calls(), 2L),
    c('GET /forced/ready 0 FALSE', 'HEAD /forced/ 0 FALSE')
  )
  options(
    probeclient.request = list(base_url = 'http://user:private-sentinel@host/')
  )
  lines <- capture.output(report <- runtime$ProbeClient_sitrep(TRUE))
  expect_true(all(report$checks$outcome == 'skipped'))
  expect_false(any(grepl('private-sentinel', c(lines, deparse(report)))))
  expect_length(listener$calls(), 4L)
})

test_that('only unambiguous, non-local approved targets are contacted', {
  listener <- sitrep_listener()
  root <- withr::local_tempdir()
  sitrep_probe_client(
    root,
    paste0(listener$url, '/api'),
    c(ready = 'GET', other = 'GET')
  )
  file <- file.path(root, 'schema/openapi.json')
  doc <- jsonlite::read_json(file)
  doc$paths[['/other']]$get$servers <- list(list(
    url = paste0(listener$url, '/other-base')
  ))
  jsonlite::write_json(doc, file, auto_unbox = TRUE)
  sitrep_policy(
    root,
    list(base = approved_probe(), ready = approved_probe('GET /ready'))
  )
  sitrep_generate(root)
  runtime <- sitrep_runtime(root)
  withr::local_options(list(
    probeclient.dry_run = FALSE,
    probeclient.request = NULL
  ))
  capture.output(report <- runtime$ProbeClient_sitrep(TRUE))
  expect_identical(report$checks$outcome, c('skipped', 'healthy'))
  expect_identical(report$checks$reason[[1]], 'Ambiguous targets')
  expect_identical(listener$calls(), 'GET /api/ready 0 FALSE')
  # An unrecognized option must never fall back to the schema host.
  options(probeclient.request = list(base_ur = paste0(listener$url, '/typo')))
  capture.output(report <- runtime$ProbeClient_sitrep(TRUE))
  expect_true(all(report$checks$outcome == 'skipped'))
  expect_length(listener$calls(), 1L)
  for (host in c(
    'localhost',
    '127.0.0.1',
    '127.1',
    '[::1]',
    '169.254.169.254',
    'db.local'
  )) {
    options(
      probeclient.request = list(
        base_url = paste0('http://', host, ':', listener$port, '/unsafe')
      )
    )
    capture.output(report <- runtime$ProbeClient_sitrep(TRUE))
    expect_true(all(report$checks$reason == 'Local-only target'), info = host)
    expect_true(all(is.na(report$checks$http_status)))
  }
  expect_length(listener$calls(), 1L)
  options(
    probeclient.request = list(base_url = paste0(listener$url, '/single'))
  )
  capture.output(report <- runtime$ProbeClient_sitrep(TRUE))
  expect_identical(report$checks$outcome, c('reachable', 'healthy'))
  expect_setequal(
    tail(listener$calls(), 2L),
    c('HEAD /single 0 FALSE', 'GET /single/ready 0 FALSE')
  )
})

test_that('invalid or stale approvals never guess an alternative route', {
  listener <- sitrep_listener()
  root <- withr::local_tempdir()
  sitrep_probe_client(
    root,
    listener$url,
    c(ready = 'GET', protected = 'GET', needs = 'GET', body = 'GET')
  )
  for (probe in list(
    approved_probe('POST /ready'),
    approved_probe('GET /{input}'),
    approved_probe('HEAD //host/path'),
    approved_probe('GET /a/../b'),
    approved_probe('GET /a?key=1'),
    approved_probe('GET /a#fragment'),
    approved_probe('GET /ready', base_url = TRUE),
    approved_probe(kind = 'health'),
    approved_probe('GET /ready', token = 'not-allowed'),
    list(api = 'ProbeClient', base_url = FALSE)
  )) {
    sitrep_policy(root, list(check = probe))
    expect_error(
      specmill::load_project(root),
      'sitrep.probes.check',
      fixed = TRUE
    )
  }
  file <- file.path(root, 'schema/openapi.json')
  doc <- jsonlite::read_json(file)
  doc$components$securitySchemes$key <- list(
    type = 'apiKey',
    name = 'X-API-Key',
    `in` = 'header'
  )
  doc$paths[['/protected']]$get$security <- list(list(key = list()))
  doc$paths[['/needs']]$get$parameters <- list(list(
    name = 'q',
    `in` = 'query',
    required = TRUE,
    schema = list(type = 'string')
  ))
  doc$paths[['/body']]$get$requestBody <- list(
    content = list('application/json' = list(schema = list(type = 'string')))
  )
  jsonlite::write_json(doc, file, auto_unbox = TRUE)
  sitrep_policy(
    root,
    list(
      removed = approved_probe('GET /gone'),
      login = approved_probe('GET /protected'),
      supplied = approved_probe('GET /needs'),
      payload = approved_probe('GET /body')
    )
  )
  config <- file.path(root, 'specmill.yml')
  policy <- yaml::read_yaml(config, handlers = list(seq = function(x) x))
  policy$authentication <- list(key = 'PROBECLIENT_KEY')
  yaml::write_yaml(policy, config)
  withr::local_envvar(c(PROBECLIENT_KEY = 'private-sentinel'))
  withr::local_options(list(
    probeclient.dry_run = FALSE,
    probeclient.request = NULL
  ))
  suppressWarnings(sitrep_generate(root))
  runtime <- sitrep_runtime(root)
  lines <- capture.output(report <- runtime$ProbeClient_sitrep(TRUE))
  expect_true(all(report$checks$outcome == 'skipped'))
  expect_match(
    paste(report$checks$reason, collapse = ' '),
    'no longer selected'
  )
  expect_false(any(grepl('private-sentinel', c(lines, deparse(report)))))
  expect_length(listener$calls(), 0L)
})

test_that('a stalled probe is cancelled in five seconds and does not drop other results', {
  listener <- sitrep_listener()
  root <- withr::local_tempdir()
  sitrep_probe_client(
    root,
    listener$url,
    c(ready = 'GET', slow = 'GET', after = 'HEAD')
  )
  sitrep_policy(
    root,
    list(
      ready = approved_probe('GET /ready'),
      slow = approved_probe('GET /slow'),
      later = approved_probe('HEAD /after')
    )
  )
  sitrep_generate(root)
  runtime <- sitrep_runtime(root)
  withr::local_options(list(
    probeclient.request = list(timeout = 90, max_retries = 5L),
    probeclient.dry_run = FALSE
  ))
  start <- proc.time()[['elapsed']]
  capture.output(report <- runtime$ProbeClient_sitrep(TRUE))
  elapsed <- proc.time()[['elapsed']] - start
  expect_lt(elapsed, 7)
  expect_identical(report$checks$outcome, c('healthy', 'timeout', 'healthy'))
  expect_true(is.na(report$checks$http_status[[2]]))
  expect_gte(report$checks$elapsed_ms[[2]], 4500)
  expect_setequal(
    listener$calls(),
    c('GET /ready 0 FALSE', 'GET /slow 0 FALSE', 'HEAD /after 0 FALSE')
  )
})

test_that('a failed connection keeps other evidence and leaks no transport conditions', {
  listener <- sitrep_listener()
  root <- withr::local_tempdir()
  sitrep_probe_client(root, listener$url, c(broken = 'GET', ready = 'GET'))
  file <- file.path(root, 'schema/openapi.json')
  doc <- jsonlite::read_json(file)
  doc$paths[['/broken']]$get$servers <- list(list(
    url = paste0(listener$closed, '/private-sentinel')
  ))
  jsonlite::write_json(doc, file, auto_unbox = TRUE)
  sitrep_policy(
    root,
    list(
      failed = approved_probe('GET /broken'),
      active = approved_probe('GET /ready')
    )
  )
  sitrep_generate(root)
  runtime <- sitrep_runtime(root)
  withr::local_options(list(
    probeclient.request = NULL,
    probeclient.dry_run = FALSE
  ))
  lines <- capture.output(report <- runtime$ProbeClient_sitrep(TRUE))
  expect_identical(report$checks$outcome, c('transport_error', 'healthy'))
  expect_identical(report$checks$http_status, c(NA_integer_, 200L))
  expect_true(all(is.finite(report$checks$elapsed_ms)))
  expect_false(any(grepl(
    'probe.invalid|private-sentinel|Failed to connect',
    c(lines, deparse(report))
  )))
  expect_identical(listener$calls(), 'GET /ready 0 FALSE')
})

test_that('shared tag groups contribute one API target and installed reports need no specmill', {
  listener <- sitrep_listener()
  root <- withr::local_tempdir()
  operation <- function(name) {
    list(
      get = list(
        operationId = name,
        tags = list(name),
        responses = list('200' = list(description = 'OK'))
      )
    )
  }
  for (api in c('west', 'east')) {
    doc <- list(
      openapi = '3.0.3',
      info = list(title = paste(api, 'API'), version = '1'),
      servers = list(list(url = paste0(listener$url, '/', api))),
      paths = list('/ready' = operation('ready'), '/other' = operation('other'))
    )
    jsonlite::write_json(
      doc,
      file.path(root, paste0(api, '.json')),
      auto_unbox = TRUE
    )
  }
  apis <- specmill::configure_apis(root, review = FALSE)
  specmill::initialize_client(
    root,
    apis,
    package = 'ManyChecks',
    title = 'Checks client',
    author = list(
      given = 'Test',
      family = 'Maintainer',
      email = 'test@example.org'
    ),
    license = 'MIT + file LICENSE'
  )
  sitrep_policy(
    root,
    list(
      east_http = approved_probe(api = 'east'),
      east_health = approved_probe('GET /ready', 'east'),
      west_http = approved_probe(api = 'west')
    )
  )
  sitrep_generate(root)
  initial <- parameter_hashes(root)
  sitrep_generate(root)
  sitrep_generate(root, 'check')
  expect_identical(initial, parameter_hashes(root))
  libs <- standalone_library(root)
  isolated <- callr::r(
    function() {
      stopifnot(!requireNamespace('specmill', quietly = TRUE))
      library(ManyChecks)
      capture.output(report <- ManyChecks_sitrep())
      report
    },
    libpath = libs
  )
  expect_length(listener$calls(), 0L)
  expect_true(all(isolated$checks$outcome == 'skipped'))
  client <- loadNamespace('ManyChecks', lib.loc = libs[[1]])
  withr::defer(unloadNamespace('ManyChecks'))
  withr::local_options(list(
    manychecks.request = NULL,
    manychecks.dry_run = FALSE
  ))
  capture.output(report <- client$ManyChecks_sitrep(online = TRUE))
  expect_identical(
    report$checks$outcome,
    c('reachable', 'healthy', 'reachable')
  )
  expect_match(report$checks$service[[1]], ',', fixed = TRUE)
  expect_identical(report$checks$api, c('east', 'east', 'west'))
  expect_identical(
    sort(listener$calls()),
    sort(c(
      'HEAD /east 0 FALSE',
      'GET /east/ready 0 FALSE',
      'HEAD /west 0 FALSE'
    ))
  )
})
