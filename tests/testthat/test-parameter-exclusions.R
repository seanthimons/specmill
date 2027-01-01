parameter_exclusions_acceptance <- function() {
  # GH #59: Springdoc folds the multipart upload variant into JSON operations
  # as binary/object query parameters. Service config drops them per operation.
  folded <- function(operation_id) {
    list(
      operationId = operation_id,
      parameters = list(
        list(
          name = 'files[]',
          `in` = 'query',
          schema = list(
            type = 'array',
            items = list(type = 'string', format = 'binary')
          )
        ),
        list(name = 'request', `in` = 'query', schema = list(type = 'object')),
        list(name = 'mode', `in` = 'query', schema = list(type = 'string'))
      ),
      requestBody = list(
        required = TRUE,
        content = list(
          'application/json' = list(
            schema = list(
              type = 'object',
              properties = list(
                chemicals = list(
                  type = 'array',
                  items = list(type = 'string')
                )
              )
            )
          )
        )
      ),
      responses = list('200' = list(description = 'OK'))
    )
  }
  document <- list(
    openapi = '3.0.3',
    info = list(title = 'Springdoc', version = '1'),
    paths = list(
      '/api/hazard' = list(post = folded('hazard')),
      '/api/alerts' = list(post = folded('alerts')),
      '/api/upload' = list(
        post = list(
          operationId = 'upload',
          requestBody = list(
            content = list(
              'multipart/form-data' = list(
                schema = list(
                  type = 'object',
                  properties = list(
                    file = list(type = 'string', format = 'binary')
                  )
                )
              )
            )
          ),
          responses = list('200' = list(description = 'OK'))
        )
      )
    )
  )
  root <- tempfile('parameter-exclusions-')
  dir.create(root)
  on.exit(unlink(root, recursive = TRUE), add = TRUE)
  schema <- file.path(root, 'schema.json')
  jsonlite::write_json(document, schema, auto_unbox = TRUE)
  read <- function(exclusions = list()) {
    specmill::read_operations(
      schema,
      list(exclude_parameters_overrides = exclusions)
    )
  }
  `%or%` <- getFromNamespace('%or%', 'specmill')
  codes <- function(parsed) {
    stats::setNames(
      vapply(parsed$diagnostics, function(x) x$code %or% '', character(1)),
      vapply(parsed$diagnostics, `[[`, character(1), 'key')
    )
  }

  # Without an exclusion the audit still blocks the folded parameters.
  stopifnot(identical(
    codes(read())[c('POST /api/hazard', 'POST /api/alerts')],
    c(
      'POST /api/hazard' = 'binary_parameter',
      'POST /api/alerts' = 'binary_parameter'
    )
  ))

  parsed <- read(list('POST /api/hazard' = c('files[]', 'request')))
  hazard <- Filter(function(x) x$key == 'POST /api/hazard', parsed$operations)
  record <- Filter(function(x) x$key == 'POST /api/hazard', parsed$inventory)
  upload <- Filter(function(x) x$key == 'POST /api/upload', parsed$operations)
  stopifnot(
    length(hazard) == 1L,
    identical(
      vapply(hazard[[1L]]$parameters, `[[`, character(1), 'name'),
      'mode'
    ),
    identical(hazard[[1L]]$excluded_parameters, c('files[]', 'request')),
    identical(record[[1L]]$excluded_parameters, c('files[]', 'request')),
    # Only listed operations change; unlisted folded parameters stay blocked.
    identical(codes(parsed)[['POST /api/alerts']], 'binary_parameter'),
    # Real uploads are request bodies and never need an exclusion.
    length(upload) == 1L,
    identical(upload[[1L]]$body_media, 'multipart/form-data')
  )

  fails <- function(exclusions, pattern) {
    error <- tryCatch(read(exclusions), error = identity)
    stopifnot(
      inherits(error, 'error'),
      grepl(pattern, conditionMessage(error), fixed = TRUE)
    )
  }
  # A typo must not silently leave (or hide) a parameter.
  fails(
    list('POST /api/hazard' = c('files', 'request')),
    'POST /api/hazard: no schema parameter files'
  )
  fails(list('POST /api/nothing' = 'files[]'), 'Unknown operation override')

  # Service config: generated wrapper keeps the JSON body and drops the variant.
  file.copy(
    list.files(
      system.file('catalogue', package = 'specmill', mustWork = TRUE),
      full.names = TRUE
    ),
    root,
    recursive = TRUE,
    overwrite = FALSE
  )
  writeLines(
    c('config_version: 1', 'services: [service.yml]'),
    file.path(root, 'specmill.yml')
  )
  service <- function(settings) {
    writeLines(
      c(
        'id: s',
        'schemas: {files: [schema.json]}',
        'helper: catalogue_request',
        'selection: {include: [POST /api/hazard]}',
        settings
      ),
      file.path(root, 'service.yml')
    )
  }
  service('defaults: {exclude_parameters: [request]}')
  error <- tryCatch(specmill::load_project(root), error = identity)
  stopifnot(grepl(
    'exclude_parameters belongs under operations',
    conditionMessage(error)
  ))
  service(c(
    'operations:',
    '  POST /api/hazard:',
    '    exclude_parameters: ["files[]", request]'
  ))
  specmill::generate_client(
    validation = FALSE,
    root,
    config = 'specmill.yml',
    mode = 'apply',
    artifacts = 'wrappers'
  )
  env <- new.env(parent = baseenv())
  for (file in list.files(file.path(root, 'R'), full.names = TRUE)) {
    sys.source(file, env)
  }
  stopifnot(identical(names(formals(env$hazard)), c('mode', 'body')))
  env$hazard(body = list(chemicals = list('water')), mode = 'fast')
  call <- env$captured()[[1L]]
  stopifnot(
    identical(call$query, list(mode = 'fast')),
    identical(call$body, list(chemicals = list('water')))
  )
  # A corrected schema can drop either or both of the folded fields (#395).
  generate <- function(mode, absent = 'warn') {
    specmill::generate_client(
      root,
      config = 'specmill.yml',
      mode = mode,
      artifacts = 'wrappers',
      absent_overrides = absent
    )
  }
  original <- document$paths[['/api/hazard']]$post$parameters
  for (removed in list(1L, 2L, 1:2)) {
    document$paths[['/api/hazard']]$post$parameters <- original[-removed]
    jsonlite::write_json(document, schema, auto_unbox = TRUE)
    expect_error(generate('plan', 'error'), 'Invalid exclude_parameters')
    missing <- vapply(original[removed], `[[`, character(1), 'name')
    matched <- setdiff(c('files[]', 'request'), missing)
    expect_warning(
      plan <- generate('plan'),
      paste0('POST /api/hazard: ', paste(missing, collapse = ', ')),
      fixed = TRUE
    )
    op <- plan$operations[[1L]]
    row <- Filter(function(x) x$key == op$key, plan$inventory)[[1L]]
    expect_identical(op$excluded_parameters, if (length(matched)) matched)
    expect_identical(row$excluded_parameters, op$excluded_parameters)
    expect_identical(vapply(op$parameters, `[[`, character(1), 'name'), 'mode')
    expect_true(op$body_required)
    expect_warning(generate('apply'), 'exclude_parameters')
    expect_warning(generate('check'), 'exclude_parameters')
  }
  # A present, ineligible name is never treated as absent, even alongside
  # another name that disappeared.
  document$paths[['/api/hazard']]$post$parameters <- list(
    list(
      name = 'request',
      `in` = 'path',
      required = TRUE,
      schema = list(type = 'string')
    )
  )
  names(document$paths)[1L] <- '/api/hazard/{request}'
  jsonlite::write_json(document, schema, auto_unbox = TRUE)
  writeLines(
    gsub(
      'POST /api/hazard',
      '"POST /api/hazard/{request}"',
      readLines(file.path(root, 'service.yml')),
      fixed = TRUE
    ),
    file.path(root, 'service.yml')
  )
  expect_error(
    suppressWarnings(generate('plan')),
    'only query, header, and cookie parameters can be excluded'
  )
  cat(
    'Parameter exclusions: listed folded upload parameters dropped and recorded; others stay blocked.\n'
  )
}
test_that('parameter exclusions drop only listed folded upload parameters', {
  parameter_exclusions_acceptance()
  succeed()
})

test_that('absent parameter exclusions respect warning mode in IR readers', {
  schema <- test_path('fixtures', 'discovery', 'monitoring.json')
  policy <- list(
    exclude_parameters_overrides = list(
      'GET /v1/readings:list' = c('pageSize', 'obsolete')
    )
  )
  expect_error(specmill::read_operations(schema, policy), 'Unknown parameter')
  policy$absent_override_mode <- 'warn'
  expect_warning(
    records <- specmill::read_operations(schema, policy),
    'GET /v1/readings:list.*obsolete'
  )
  op <- records$operations$readings_list
  expect_identical(op$excluded_inputs[[1L]]$name, 'pageSize')
  expect_false(
    'pageSize' %in% vapply(op$parameters, `[[`, character(1), 'name')
  )
})
