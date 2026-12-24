# Small local analogues of EASEY, HIFLD, AQS and the cheminformatics
# captures at specmill-schemas af23ee7. No remote service is consulted.
review_schema <- function(
  file,
  paths,
  server = 'https://example.invalid/api',
  security = NULL
) {
  document <- list(
    openapi = '3.0.3',
    info = list(title = 'Probe review', version = '1'),
    paths = paths,
    components = list(
      securitySchemes = list(
        key = list(type = 'apiKey', name = 'X-Key', `in` = 'header')
      )
    )
  )
  if (!is.null(server)) {
    document$servers <- lapply(server, function(url) list(url = url))
  }
  document$security <- security
  jsonlite::write_json(document, file, auto_unbox = TRUE, null = 'null')
  file
}

review_route <- function(id, ..., method = 'get') {
  setNames(
    list(list(
      operationId = id,
      responses = list('200' = list(description = 'OK')),
      ...
    )),
    method
  )
}

review_preview <- function(root, file, ...) {
  specmill::configure_client(root, file, package = 'reviewclient', ...)
}

review_initialize <- function(root, file, ...) {
  specmill::initialize_client(
    root,
    file,
    package = 'reviewclient',
    title = 'Review client',
    author = list(
      given = 'Local',
      family = 'Author',
      email = 'author@example.org'
    ),
    license = 'MIT',
    ...
  )
}

test_that('configuration ranks schema evidence and never elects a probe by default', {
  root <- tempfile()
  schema <- review_schema(
    withr::local_tempfile(fileext = '.json'),
    list(
      '/facilities-mgmt/health' = review_route(
        'HealthController_check',
        tags = list('Health')
      ),
      '/api/health' = review_route('health', summary = 'Liveness / health'),
      '/readyz' = review_route('checkReadiness'),
      '/live' = review_route('checkProcess', method = 'head'),
      '/serviceAvailable' = review_route('serviceAvailable'),
      '/metaData/isAvailable' = review_route(
        'metaDataAvailable',
        summary = 'Ping to see if API service is working',
        security = list(list(key = list()))
      ),
      '/test' = review_route(
        'checkConnection',
        summary = 'Diagnostics',
        description = 'Ping the service.'
      ),
      '/api/rdkit/version' = review_route('versionGet'),
      '/chemicals/msready' = review_route(
        'getMSReady',
        description = 'MSReady chemical search.'
      ),
      '/download/status' = review_route(
        'statusDownload',
        description = 'Download status data.'
      ),
      '/mapping' = review_route('mapping')
    )
  )
  proposal <- review_preview(root, schema)
  choices <- proposal$probe_candidates
  expect_s3_class(choices, 'data.frame')
  expect_identical(choices, review_preview(root, schema)$probe_candidates)
  expect_false(dir.exists(root))
  expect_named(
    yaml::yaml.load(proposal$files[['specmill.yml']])$sitrep,
    character()
  )
  expect_equal(nrow(choices), 9L)
  expect_identical(choices$rank, sort(choices$rank))
  expect_true(all(choices$rank[1:4] == 1L))
  expect_true(all(choices$rank[5:7] == 2L))
  expect_false(anyDuplicated(choices$id) > 0L)
  expect_true(all(nzchar(choices$reason)))
  expect_true(all(choices$status == 'suggested'))
  expect_identical(
    subset(choices, operation == 'GET /facilities-mgmt/health')$service,
    'health'
  )
  expect_identical(subset(choices, operation == 'HEAD /live')$purpose, 'health')
  expect_identical(
    subset(choices, operation == 'GET /api/rdkit/version')$purpose,
    'reachability only'
  )
  expect_identical(
    subset(choices, operation == 'GET /serviceAvailable')$target,
    'https://example.invalid/api/serviceAvailable'
  )
  expect_true(is.na(
    subset(choices, operation == 'GET /serviceAvailable')$exclusion
  ))
  protected <- subset(choices, operation == 'GET /metaData/isAvailable')
  expect_match(protected$exclusion, 'Authentication')
  expect_true(is.na(protected$approval))
  base <- subset(choices, is.na(operation))
  expect_identical(base$target, 'https://example.invalid/api')
  expect_identical(base$method, 'HEAD')
  expect_identical(base$purpose, 'reachability only')
  expect_match(base$reason, 'unauthenticated')
  expect_equal(sum(!is.na(choices$approval)), 8L)
})

test_that('only chosen safe probes enter a reproducible client or configuration', {
  root <- withr::local_tempdir()
  other <- withr::local_tempdir()
  file <- review_schema(
    withr::local_tempfile(fileext = '.json'),
    list(
      '/health' = review_route('health'),
      '/ready' = review_route('ready'),
      '/version' = review_route('getVersion'),
      '/ping' = review_route('ping', method = 'post')
    )
  )
  preview <- review_preview(root, file)$probe_candidates
  expect_match(subset(preview, method == 'POST')$exclusion, 'GET or HEAD')
  expect_error(
    review_initialize(root, file, approve_probes = NA_character_),
    'approve_probes'
  )
  expect_error(
    review_preview(root, file, approve_probes = 'all', mode = 'apply'),
    'approve_probes'
  )
  expect_length(list.files(root, all.files = TRUE, no.. = TRUE), 0L)
  keep <- subset(
    preview,
    is.na(operation) | operation %in% c('GET /ready', 'GET /version')
  )
  chosen <- keep$approval
  plan <- review_preview(root, file, approve_probes = chosen)
  proposed <- yaml::yaml.load(plan$files[['specmill.yml']])$sitrep$probes
  expect_setequal(names(proposed), keep$id)
  expect_setequal(vapply(proposed, `[[`, character(1), 'review'), chosen)
  expect_true(isTRUE(proposed[[subset(keep, is.na(operation))$id]]$base_url))
  expect_identical(
    proposed[[subset(keep, operation == 'GET /version')$id]]$kind,
    'reachability'
  )
  expect_length(list.files(root, all.files = TRUE, no.. = TRUE), 0L)
  review_preview(other, file, approve_probes = chosen, mode = 'apply')
  review_initialize(root, file, approve_probes = rev(chosen))
  installed <- file.path(root, 'specmill.yml')
  expect_identical(
    readLines(installed),
    readLines(file.path(other, 'specmill.yml'))
  )
  before <- readLines(installed)
  rerun <- review_preview(root, file, mode = 'apply')
  expect_identical(readLines(installed), before)
  expect_identical(
    subset(rerun$probe_candidates, status == 'approved')$id,
    keep$id
  )
  replay <- new.env(parent = baseenv())
  sys.source(file.path(root, 'dev/init.R'), replay)
  clone <- tempfile()
  withr::defer(unlink(clone, recursive = TRUE))
  replay$init_main(clone)
  expect_identical(readLines(file.path(clone, 'specmill.yml')), before)
  sitrep_generate(root)
  sitrep_generate(root, 'check')
  runtime <- sitrep_runtime(root)
  capture.output(report <- runtime$reviewclient_sitrep())
  expect_setequal(report$checks$component, keep$id)
  expect_true(all(report$checks$reason == 'Offline'))
  plan <- sitrep_generate(root, 'plan')
  expect_identical(
    subset(plan$probe_candidates, status == 'approved')$id,
    keep$id
  )
})

test_that('schema security and target evidence exclude unsafe candidates without guessing', {
  file <- review_schema(
    withr::local_tempfile(fileext = '.json'),
    list(
      '/health' = review_route('inherited'),
      '/ready' = review_route('open', security = list()),
      '/health/{id}' = review_route(
        'variable',
        security = list(),
        parameters = list(
          list(
            name = 'id',
            `in` = 'path',
            required = TRUE,
            schema = list(type = 'string')
          )
        )
      ),
      '/healthz' = review_route(
        'inputs',
        security = list(),
        parameters = list(
          list(
            name = 'q',
            `in` = 'query',
            required = TRUE,
            schema = list(type = 'string')
          )
        )
      ),
      '/live' = review_route(
        'withBody',
        security = list(),
        requestBody = list(
          content = list(
            'application/json' = list(schema = list(type = 'string'))
          )
        )
      ),
      '/ping' = review_route(
        'ping',
        security = list(),
        servers = list(
          list(url = 'https://one.invalid'),
          list(url = 'https://two.invalid')
        )
      )
    ),
    security = list(list(key = list()))
  )
  target <- function(choices, path) {
    choices[match(paste0('GET /', path), choices$operation), ]
  }
  x <- review_preview(tempfile(), file)$probe_candidates
  expect_match(target(x, 'health')$exclusion, 'Authentication')
  expect_true(is.na(target(x, 'ready')$exclusion))
  expect_match(target(x, 'health/{id}')$exclusion, 'literal')
  expect_match(target(x, 'healthz')$exclusion, 'Required')
  expect_match(target(x, 'live')$exclusion, 'body|Unsupported')
  expect_match(target(x, 'ping')$exclusion, 'ambiguous')
  expect_match(subset(x, is.na(operation))$exclusion, 'ambiguous')
  expect_equal(sum(!is.na(x$approval)), 1L)
  y <- review_preview(
    tempfile(),
    file,
    base_url = 'https://chosen.invalid/prefix'
  )$probe_candidates
  expect_identical(
    target(y, 'ping')$target,
    'https://chosen.invalid/prefix/ping'
  )
  expect_true(is.na(subset(y, is.na(operation))$exclusion))
  expect_error(
    review_initialize(
      tempfile(),
      file,
      base_url = 'https://chosen.invalid/prefix',
      approve_probes = target(x, 'ready')$approval
    ),
    'approve_probes'
  )
  z <- review_preview(
    tempfile(),
    file,
    base_url = 'http://127.0.0.1:1'
  )$probe_candidates
  expect_true(all(is.na(z$approval)))
})

test_that('a relative or missing server and an empty shortlist retain an explicit HEAD choice', {
  root <- tempfile()
  schema <- review_schema(
    withr::local_tempfile(fileext = '.json'),
    list(
      '/chemicals/msready' = review_route('getMSReady')
    ),
    server = '/reports'
  )
  x <- review_preview(root, schema)$probe_candidates
  expect_equal(nrow(x), 1L)
  expect_true(is.na(x$approval))
  expect_identical(x$purpose, 'reachability only')
  y <- review_preview(
    root,
    schema,
    origin = 'https://chosen.invalid/spec.json'
  )$probe_candidates
  expect_identical(y$target, 'https://chosen.invalid/reports')
  expect_false(is.na(y$approval))
  expect_false(dir.exists(root))
})

test_that('approved probes track effective corrections and stale targets without implicit consent', {
  root <- withr::local_tempdir()
  routes <- list(
    '/health' = review_route('health', security = list()),
    '/ready' = review_route('ready'),
    '/version' = review_route('version', security = list())
  )
  file <- review_schema(
    withr::local_tempfile(fileext = '.json'),
    routes,
    security = list(list(key = list()))
  )
  seen <- review_preview(root, file)$probe_candidates
  chosen <- subset(seen, operation %in% c('GET /health', 'GET /version'))
  review_initialize(root, file, approve_probes = chosen$approval)
  service_file <- file.path(root, 'apis/default.yml')
  service <- yaml::read_yaml(service_file, handlers = list(seq = function(x) x))
  correction <- function(x) {
    list(
      security_correction = list(
        requirements = x,
        reason = 'Reviewed public policy.'
      )
    )
  }
  service$operations[['GET /health']] <- correction(list(list(key = list())))
  service$operations[['GET /ready']] <- correction(list())
  yaml::write_yaml(service, service_file)
  config <- file.path(root, 'specmill.yml')
  schema <- file.path(root, 'schema/openapi.json')
  prior <- tools::md5sum(c(config, schema, service_file))
  current <- review_preview(root, file)$probe_candidates
  expect_match(
    subset(current, operation == 'GET /health')$exclusion,
    'Authentication'
  )
  expect_identical(
    subset(current, operation == 'GET /health')$status,
    'changed'
  )
  expect_true(is.na(subset(current, operation == 'GET /ready')$exclusion))
  expect_identical(
    subset(current, operation == 'GET /ready')$status,
    'suggested'
  )
  plan <- sitrep_generate(root, 'plan')
  expect_identical(plan$probe_candidates, current)
  expect_true(any(grepl('Review sitrep probe', capture.output(print(plan)))))
  expect_identical(tools::md5sum(names(prior)), prior)
  routes[['/version']]$get$servers <- list(list(
    url = 'https://new.invalid/other'
  ))
  routes[['/ping']] <- review_route('ping', security = list())
  review_schema(schema, routes, security = list(list(key = list())))
  service$names[['GET /ping']] <- 'ping'
  service$selection$include <- c(service$selection$include, list('GET /ping'))
  yaml::write_yaml(service, service_file)
  changed <- sitrep_generate(root, 'plan')$probe_candidates
  expect_identical(
    subset(changed, operation == 'GET /version')$status,
    'changed'
  )
  expect_identical(
    subset(changed, operation == 'GET /ping')$status,
    'suggested'
  )
  expect_false(
    subset(changed, operation == 'GET /version')$approval %in% chosen$approval
  )
  sent <- 0L
  testthat::local_mocked_bindings(
    new_handle = function(...) {
      sent <<- sent + 1L
      stop('No network access')
    },
    .package = 'curl'
  )
  sitrep_generate(root)
  runtime <- sitrep_runtime(root)
  withr::local_options(list(reviewclient.dry_run = FALSE))
  capture.output(out <- runtime$reviewclient_sitrep(TRUE))
  expect_identical(sent, 0L)
  expect_equal(nrow(out$checks), 2L)
  expect_true(all(out$checks$outcome == 'skipped'))
  expect_setequal(
    out$checks$reason,
    c('Authentication required', 'Approved probe changed. Review again')
  )
  expect_identical(tools::md5sum(config), prior[config])
  routes[['/version']] <- NULL
  review_schema(schema, routes, security = list(list(key = list())))
  service$names[['GET /version']] <- NULL
  service$selection$include <- setdiff(
    service$selection$include,
    'GET /version'
  )
  yaml::write_yaml(service, service_file)
  retired <- sitrep_generate(root, 'plan')$probe_candidates
  expect_identical(
    subset(retired, operation == 'GET /version')$status,
    'removed'
  )
  expect_true(is.na(subset(retired, operation == 'GET /version')$approval))
  expect_equal(sent, 0L)
})

test_that('multi-API setup separates groups and offers only one base check per API', {
  root <- withr::local_tempdir()
  for (name in c('east', 'west')) {
    review_schema(
      file.path(root, paste0(name, '.json')),
      list(
        '/health' = review_route('health', tags = list('System')),
        '/version' = review_route('version', tags = list('Build'))
      ),
      server = '/'
    )
  }
  apis <- data.frame(
    schema = c('east.json', 'west.json'),
    api = c('east', 'west'),
    base_url = c('https://east.invalid/v1', 'https://west.invalid/v2'),
    include = TRUE
  )
  x <- review_preview(root, apis)$probe_candidates
  expect_equal(nrow(x), 6L)
  expect_setequal(subset(x, is.na(operation))$api, c('east', 'west'))
  expect_setequal(
    subset(x, operation == 'GET /health')$service,
    c('east_system', 'west_system')
  )
  expect_identical(
    subset(x, api == 'west' & operation == 'GET /version')$target,
    'https://west.invalid/v2/version'
  )
  selected <- subset(
    x,
    (api == 'east' & operation == 'GET /health') |
      (api == 'west' & is.na(operation))
  )
  review_initialize(root, apis, approve_probes = selected$approval)
  plan <- sitrep_generate(root, 'plan')
  expect_identical(
    subset(plan$probe_candidates, status == 'approved')$id,
    selected$id
  )
  sitrep_generate(root)
  sitrep_generate(root)
  sitrep_generate(root, 'check')
  runtime <- sitrep_runtime(root)
  capture.output(out <- runtime$reviewclient_sitrep())
  expect_setequal(stats::na.omit(out$checks$component), selected$id)
  expect_true(all(out$checks$outcome == 'skipped'))
  expect_identical(
    review_preview(root, apis)$probe_candidates,
    plan$probe_candidates
  )
})

test_that('interactive setup shows exclusions, asks for distinct choices and cancels without writes', {
  schema <- review_schema(
    withr::local_tempfile(fileext = '.json'),
    list(
      '/health' = review_route('health'),
      '/version' = review_route('version'),
      '/ping' = review_route('ping', method = 'post')
    )
  )
  root <- tempfile()
  withr::defer(unlink(root, recursive = TRUE))
  run <- function(choice, confirm) {
    answers <- c(
      schema,
      root,
      'reviewclient',
      'Review client',
      'Local',
      'Author',
      'author@example.org',
      'MIT',
      '',
      choice,
      confirm,
      'n'
    )
    testthat::local_mocked_bindings(
      interactive = function() TRUE,
      readline = function(prompt = '') {
        answer <- answers[[1L]]
        answers <<- answers[-1L]
        answer
      },
      .package = 'base'
    )
    specmill::setup_client()
  }
  lines <- capture.output(cancelled <- run('1, 4', 'n'))
  expect_null(cancelled)
  expect_false(dir.exists(root))
  expect_true(any(grepl('reachability only', lines)))
  expect_true(any(grepl('GET /health -> health', lines, fixed = TRUE)))
  expect_true(any(grepl('literal GET or HEAD', lines)))
  expect_error(capture.output(run('2', 'y')), 'eligible')
  expect_error(capture.output(run('all', 'y')), 'eligible')
  expect_false(dir.exists(root))
  capture.output(run('1, 4', 'y'))
  probes <- yaml::read_yaml(file.path(root, 'specmill.yml'))$sitrep$probes
  expect_length(probes, 2L)
  expect_identical(probes[[1L]]$operation, 'GET /health')
  expect_true(probes[[2L]]$base_url)
})

test_that('unknown security cannot silently make a candidate public', {
  file <- withr::local_tempfile(fileext = '.json')
  review_schema(
    file,
    list(
      '/health' = review_route(
        'health',
        security = structure(list(), names = character())
      ),
      '/ready' = review_route('ready', security = list(NULL)),
      '/live' = review_route('live', security = list(list())),
      '/ping' = review_route(
        'ping',
        security = list(setNames(list(), character()))
      ),
      '/version' = review_route('version', security = list())
    ),
    security = list(list(key = list()))
  )
  x <- review_preview(tempfile(), file)$probe_candidates
  malformed <- subset(
    x,
    operation %in% c('GET /health', 'GET /ready', 'GET /live')
  )
  expect_equal(nrow(malformed), 3L)
  expect_true(all(is.na(malformed$approval)))
  expect_true(all(grepl('security|Unsupported', malformed$exclusion)))
  expect_false(anyNA(
    subset(x, operation %in% c('GET /ping', 'GET /version'))$approval
  ))
})

test_that('review tokens track changed contracts and ignore unrelated edits or wrapper spelling', {
  file <- withr::local_tempfile(fileext = '.json')
  routes <- list(
    '/version' = review_route('version'),
    '/health' = review_route(
      'componentHealth',
      summary = 'Service ready',
      parameters = list(
        list(name = 'details', `in` = 'query', schema = list(type = 'integer'))
      )
    )
  )
  preview <- function(name_case = 'asis') {
    review_schema(file, routes)
    choices <- review_preview(
      tempfile(),
      file,
      name_case = name_case
    )$probe_candidates
    subset(choices, operation == 'GET /health')$approval
  }
  initial <- preview()
  expect_false(is.na(initial))
  routes[['/version']] <- NULL
  routes[['/items']] <- review_route('other')
  expect_identical(preview('snake_case'), initial)
  routes[['/health']]$get$parameters[[1L]]$schema$type <- 'string'
  changed <- preview()
  expect_false(identical(changed, initial))
  routes[['/health']]$get$description <- 'Downloads the full service history.'
  expect_false(identical(preview(), changed))
})

test_that('Swagger YAML sends exactly the separately approved requests on explicit online use', {
  listener <- sitrep_listener()
  file <- withr::local_tempfile(fileext = '.yml')
  root <- withr::local_tempdir()
  doc <- list(
    swagger = '2.0',
    info = list(title = 'Local service', version = '1'),
    host = sub('^http://', '', listener$url),
    schemes = list('http'),
    basePath = '/api',
    paths = list(
      '/health' = review_route('checkHealth', security = list()),
      '/ready' = review_route('ready', security = list()),
      '/version' = review_route('getVersion', security = list()),
      '/metaData/isAvailable' = review_route(
        'getMeta',
        security = list(list(key = list()))
      )
    ),
    securityDefinitions = list(
      key = list(type = 'apiKey', name = 'X-Key', `in` = 'header')
    )
  )
  yaml::write_yaml(doc, file)
  all <- review_preview(root, file)$probe_candidates
  chosen <- subset(
    all,
    is.na(operation) | operation %in% c('GET /health', 'GET /version')
  )
  expect_false(anyNA(chosen$approval))
  review_initialize(root, file, approve_probes = chosen$approval)
  sitrep_generate(root)
  plan <- sitrep_generate(root, 'plan')
  expect_setequal(
    subset(plan$probe_candidates, status == 'approved')$id,
    chosen$id
  )
  sitrep_generate(root, 'check')
  runtime <- sitrep_runtime(root)
  withr::local_options(list(reviewclient.dry_run = FALSE))
  capture.output(offline <- runtime$reviewclient_sitrep())
  expect_length(listener$calls(), 0L)
  capture.output(result <- runtime$reviewclient_sitrep(online = TRUE))
  expect_setequal(
    listener$calls(),
    c(
      'GET /api/health 0 FALSE',
      'GET /api/version 0 FALSE',
      'HEAD /api 0 FALSE'
    )
  )
  expect_length(listener$calls(), 3L)
  expect_identical(
    sort(result$checks$outcome),
    c('healthy', 'reachable', 'reachable')
  )
})

test_that('uncertain requiredness and a reserved authentication header block suggestions', {
  file <- withr::local_tempfile(fileext = '.json')
  param <- function(required, name = 'q', where = 'query') {
    list(list(
      name = name,
      `in` = where,
      required = required,
      schema = list(type = 'string')
    ))
  }
  review_schema(
    file,
    list(
      '/readyz' = review_route('ready', parameters = param('true')),
      '/healthz' = review_route('health', parameters = param(NULL)),
      '/live' = review_route('live', parameters = param(1L)),
      '/ping' = review_route(
        'ping',
        parameters = param(TRUE, 'Authorization', 'header')
      ),
      '/version' = review_route('version', parameters = param(FALSE))
    )
  )
  x <- review_preview(tempfile(), file)$probe_candidates
  blocked <- subset(x, !is.na(operation) & operation != 'GET /version')
  expect_equal(nrow(blocked), 4L)
  expect_true(all(is.na(blocked$approval)))
  expect_true(all(grepl('input|Unsupported', blocked$exclusion)))
  expect_false(anyNA(subset(x, operation == 'GET /version')$approval))
})

test_that('availability reports are not service checks and declared summaries survive generated names', {
  file <- withr::local_tempfile(fileext = '.json')
  root <- withr::local_tempdir()
  review_schema(
    file,
    list(
      '/health' = review_route('health', summary = 'health'),
      '/test' = review_route('ping', summary = 'ping'),
      '/other' = review_route('getServiceAvailability'),
      '/health/version' = review_route('build'),
      '/status/download' = review_route(
        'getAvailabilityReport',
        description = 'Download past availability data for reports.'
      ),
      '/inventory' = review_route('getProductAvailability'),
      '/metrics' = review_route(
        'getUsage',
        description = 'Download historical service availability reports.'
      )
    )
  )
  x <- review_preview(root, file)$probe_candidates
  expect_setequal(
    stats::na.omit(x$operation),
    c('GET /health', 'GET /test', 'GET /other', 'GET /health/version')
  )
  expect_identical(
    subset(x, operation == 'GET /health/version')$purpose,
    'reachability only'
  )
  keep <- subset(x, operation %in% c('GET /health', 'GET /test'))
  review_initialize(root, file, approve_probes = keep$approval)
  after <- sitrep_generate(root, 'plan')$probe_candidates
  expect_setequal(subset(after, status == 'approved')$id, keep$id)
  expect_identical(review_preview(root, file)$probe_candidates, after)
})

test_that('manual probes are independent even with a shared operation or resolver', {
  file <- withr::local_tempfile(fileext = '.json')
  root <- withr::local_tempdir()
  review_schema(
    file,
    list(
      '/health' = review_route('health'),
      '/version' = review_route('version')
    )
  )
  review_initialize(root, file)
  probe <- list(api = 'reviewclient', operation = 'GET /health')
  manual <- list(
    first = probe,
    second = probe,
    build = list(api = 'reviewclient', operation = 'GET /version')
  )
  sitrep_policy(root, manual)
  x <- review_preview(root, file)$probe_candidates
  expect_identical(subset(x, id == 'build')$purpose, 'reachability only')
  expect_identical(anyDuplicated(x$approval), 0L)
  choice <- subset(x, id == 'second')$approval
  proposal <- review_preview(root, file, approve_probes = choice)
  expect_identical(
    subset(proposal$probe_candidates, status == 'approved')$id,
    'second'
  )
  probes <- yaml::yaml.load(proposal$files[['specmill.yml']])$sitrep$probes
  expect_identical(probes$second$review, choice)
  expect_null(probes$first$review)
  sitrep_policy(root, probes)
  plan <- sitrep_generate(root, 'plan')$probe_candidates
  expect_identical(subset(plan, status == 'approved')$id, 'second')
  sitrep_generate(root)
  runtime <- sitrep_runtime(root)
  capture.output(out <- runtime$reviewclient_sitrep())
  expect_identical(
    subset(out$checks, component == 'build')$purpose,
    'reachability only'
  )
  path <- file.path(root, 'apis/default.yml')
  service <- yaml::read_yaml(path, handlers = list(seq = function(x) x))
  service$defaults$server <- list(resolver = 'choose_host', key = 'host')
  yaml::write_yaml(service, path)
  writeLines(
    "choose_host <- function(key, server) stop('Do not call in a preview')",
    file.path(root, 'R/choose_host.R')
  )
  updated <- sitrep_generate(root, 'plan')$probe_candidates
  expect_identical(subset(updated, id == 'first')$status, 'manual')
  expect_identical(subset(updated, id == 'second')$status, 'changed')
  expect_true(all(is.na(updated$approval)))
})

test_that('a malformed optional input invalidates the previously approved operation', {
  file <- withr::local_tempfile(fileext = '.json')
  root <- withr::local_tempdir()
  paths <- list(
    '/live' = review_route(
      'live',
      parameters = list(
        list(
          name = 'detail',
          `in` = 'query',
          required = FALSE,
          schema = list(type = 'string')
        )
      )
    )
  )
  review_schema(file, paths)
  x <- review_preview(root, file)$probe_candidates
  review_initialize(
    root,
    file,
    approve_probes = subset(x, operation == 'GET /live')$approval
  )
  paths[['/live']]$get$parameters[[1L]]$required <- 'true'
  review_schema(file.path(root, 'schema/openapi.json'), paths)
  row <- subset(
    sitrep_generate(root, 'plan')$probe_candidates,
    operation == 'GET /live'
  )
  expect_identical(row$status, 'changed')
  expect_true(is.na(row$approval))
  expect_match(row$exclusion, 'input')
})
