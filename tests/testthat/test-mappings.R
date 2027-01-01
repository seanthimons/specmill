mappings_acceptance <- function() {
  source <- tempfile(fileext = '.R')
  writeLines(
    c(
      'base::identity(NULL)',
      '(function() stop("must not run"))()',
      'mapped <- function(x) x'
    ),
    source
  )
  definitions <- getFromNamespace('tg_find_function_defs_in_file', 'specmill')
  stopifnot(identical(names(definitions(source)), 'mapped'))
  writeLines('broken <- function(', source)
  stopifnot(inherits(tryCatch(definitions(source), error = identity), 'error'))
  root <- tempfile('mapped-client-')
  dir.create(root)
  fixture <- system.file('catalogue', package = 'specmill', mustWork = TRUE)
  stopifnot(all(file.copy(
    list.files(fixture, full.names = TRUE),
    root,
    recursive = TRUE
  )))
  writeLines(
    c('config_version: 1', 'validation: false', 'services: [service.yml]'),
    file.path(root, 'specmill.yml')
  )
  service <- c(
    'id: mapped',
    'schemas: {files: [schema.json]}',
    'helper: catalogue_request',
    'selection: {methods: [GET], exclude: ["^/items$"]}',
    'hooks:',
    '  get_item: {pre_request: [normalize_input], post_response: [extract_output]}',
    'operations:',
    '  GET /items/{item_id}:',
    '    parameters:',
    '      path item_id: {name: identifier}',
    '      query language: {default: fr}',
    '    extra_parameters:',
    '      enabled: {type: logical, default: false}',
    '      mode: {type: character, default: [wide, raw]}',
    '    parameter_order: [identifier, mode, language, enabled]',
    '    request:',
    '      arguments:',
    '        route: {value: items}',
    '        id: {from: [params, identifier]}',
    '        language: {from: [params, language]}',
    '        enabled: {from: [params, enabled]}',
    '        amount: {value: 0.0}',
    '        payload: {value: [null]}',
    '    docs:',
    '      title: Mapped item',
    '      lifecycle: stable',
    '      examples: [{identifier: sample}]'
  )
  put <- function(lines) writeLines(lines, file.path(root, 'service.yml'))
  put(service)
  project <- specmill::load_project(root)
  selected <- project$services$mapped
  operation <- specmill::read_operations(
    selected$files,
    selected$policy
  )$operations[[1L]]
  configured <- getFromNamespace('configure_operation', 'specmill')(
    operation,
    selected
  )
  env <- new.env(parent = baseenv())
  eval(
    parse(text = getFromNamespace('validation_runtime', 'specmill')()),
    env
  )
  calls <- list()
  order <- character()
  skip <- FALSE
  env$run_hook <- function(name, stage, data) {
    order <<- c(order, stage)
    if (stage == 'pre_request') {
      data$params <- list(
        identifier = trimws(data$params$identifier),
        language = NULL
      )
      data$skip_request <- skip
      data$result <- 'skipped'
      return(data)
    }
    stopifnot(
      identical(data$params$enabled, FALSE),
      is.null(data$params$language)
    )
    data$result
  }
  env$catalogue_request <- function(...) {
    calls[[length(calls) + 1L]] <<- list(...)
    order <<- c(order, 'request')
    'complete'
  }
  render <- function(spec = configured$spec) {
    eval(
      parse(text = specmill::render_operation(configured$operation, spec)),
      env
    )
    env$get_item
  }
  fn <- render()
  stopifnot(identical(
    formals(fn),
    formals(function(
      identifier,
      mode = c('wide', 'raw'),
      language = 'fr',
      enabled = FALSE
    ) {
      NULL
    })
  ))
  # Standalone rendering matches unshadowed generation; the flag opts in to guards.
  guarded <- configured$operation
  guarded$guard_literals <- TRUE
  stopifnot(grepl(
    "mode = base::evalq(c('wide', 'raw'), envir = base::baseenv())",
    gsub('"', "'", specmill::render_operation(guarded, configured$spec)),
    fixed = TRUE
  ))
  # Imports shadow base in namespace lookup, so they set the guard too.
  guarded_with <- function(imports) {
    root <- tempfile('guard-')
    dir.create(root)
    fixture <- system.file('catalogue', package = 'specmill', mustWork = TRUE)
    stopifnot(all(file.copy(
      list.files(fixture, full.names = TRUE),
      root,
      recursive = TRUE
    )))
    write(imports, file.path(root, 'NAMESPACE'), append = TRUE)
    writeLines(
      c('config_version: 1', 'validation: false', 'services: [service.yml]'),
      file.path(root, 'specmill.yml')
    )
    writeLines(
      c(
        'id: s',
        'schemas: {files: [schema.json]}',
        'helper: catalogue_request',
        'operations:',
        '  GET /items/{item_id}:',
        '    extra_parameters:',
        '      format: {type: character, default: [compact, tidy]}'
      ),
      file.path(root, 'service.yml')
    )
    specmill::generate_client(
      validation = FALSE,
      root,
      config = 'specmill.yml',
      mode = 'apply',
      artifacts = 'wrappers'
    )
    code <- unlist(lapply(
      list.files(file.path(root, 'R'), full.names = TRUE),
      readLines
    ))
    formal <- any(grepl('format = base::evalq(', code, fixed = TRUE))
    # Generated bodies follow the same flag (inlined functions always stay wrapped).
    stopifnot(identical(
      any(grepl('base::evalq(list(', code, fixed = TRUE)),
      formal
    ))
    formal
  }
  stopifnot(
    !guarded_with(character()),
    !guarded_with('import(stats, except = c(filter))'),
    guarded_with('importFrom(shadowpkg, c)'),
    guarded_with('import(uninstalledshadowpkg)')
  )
  # extra_parameters constraints are generated into client-side validation (#194).
  constrained <- tempfile('constraint-')
  dir.create(constrained)
  fixture <- system.file('catalogue', package = 'specmill', mustWork = TRUE)
  stopifnot(all(file.copy(
    list.files(fixture, full.names = TRUE),
    constrained,
    recursive = TRUE
  )))
  writeLines(
    c('config_version: 1', 'validation: false', 'services: [service.yml]'),
    file.path(constrained, 'specmill.yml')
  )
  writeLines(
    c(
      'id: s',
      'schemas: {files: [schema.json]}',
      'helper: catalogue_request',
      'operations:',
      '  GET /items/{item_id}:',
      '    extra_parameters:',
      '      page: {type: integer, minimum: 0}',
      '      sort: {type: array, items: {type: string}}'
    ),
    file.path(constrained, 'service.yml')
  )
  specmill::generate_client(
    validation = FALSE,
    constrained,
    config = 'specmill.yml',
    mode = 'apply',
    artifacts = 'wrappers'
  )
  code <- unlist(lapply(
    list.files(file.path(constrained, 'R'), full.names = TRUE),
    readLines
  ))
  stopifnot(
    any(grepl(
      'page = list(type = "integer", description = "page", minimum = 0L)',
      code,
      fixed = TRUE
    )),
    any(grepl('items = list(type = "string")', code, fixed = TRUE)),
    any(grepl('page = "client"', code, fixed = TRUE))
  )
  constrained_env <- new.env()
  for (path in list.files(file.path(constrained, 'R'), full.names = TRUE)) {
    sys.source(path, constrained_env)
  }
  constrained_env$catalogue_request <- function(...) list()
  stopifnot(inherits(
    try(constrained_env$get_item('a', page = -1L), silent = TRUE),
    'try-error'
  ))
  constrained_env$get_item('a', page = 1, sort = list('x'))
  stopifnot(identical(fn(' sample '), 'complete'))
  stopifnot(identical(
    calls,
    list(list(
      route = 'items',
      id = 'sample',
      language = NULL,
      enabled = FALSE,
      amount = 0,
      payload = list(NULL)
    ))
  ))
  stopifnot(identical(order, c('pre_request', 'request', 'post_response')))
  calls <- list()
  order <- character()
  skip <- TRUE
  stopifnot(
    identical(fn('sample'), 'skipped'),
    !length(calls),
    identical(order, 'pre_request')
  )
  spec <- configured$spec
  spec$post_on_skip <- TRUE
  spec$post_state <- 'hook_state'
  order <- character()
  fn <- render(spec)
  # The post hook receives the complete pre-hook state on the configured path.
  env$run_hook <- function(name, stage, data) {
    order <<- c(order, stage)
    if (stage == 'pre_request') {
      return(list(
        params = data$params,
        skip_request = TRUE,
        result = 'skipped',
        sentinel = 42L
      ))
    }
    stopifnot(identical(data$sentinel, 42L))
    data$result
  }
  stopifnot(
    identical(fn('sample'), 'skipped'),
    !length(calls),
    identical(order, c('pre_request', 'post_response'))
  )
  # Client-owned hooks may replace request representations through existing maps.
  spec <- configured$spec
  spec$request <- list(
    arguments = list(
      body = list(from = c('hook_state', 'request', 'body')),
      options = list(from = c('hook_state', 'request', 'options'))
    )
  )
  spec$post_state <- 'hook_state'
  env$run_hook <- function(name, stage, data) {
    order <<- c(order, stage)
    if (stage == 'pre_request') {
      data$request <- list(
        body = list(inputType = 'MOL', query = data$params$identifier),
        options = list(enabled = FALSE, limit = 0L)
      )
      data$params <- list(language = '')
      data$sentinel <- 42L
      return(data)
    }
    stopifnot(data$sentinel == 42L, data$request$options$limit == 0L)
    data$result
  }
  calls <- list()
  order <- character()
  fn <- render(spec)
  stopifnot(
    identical(fn('sample'), 'complete'),
    identical(order, c('pre_request', 'request', 'post_response')),
    identical(
      calls,
      list(list(
        body = list(inputType = 'MOL', query = 'sample'),
        options = list(enabled = FALSE, limit = 0L)
      ))
    )
  )
  # A hook exception propagates without an unintended helper or fallback call.
  calls <- list()
  env$run_hook <- function(...) stop('client transformation failed')
  error <- tryCatch(fn('sample'), error = identity)
  stopifnot(
    inherits(error, 'error'),
    grepl('client transformation failed', conditionMessage(error)),
    !length(calls)
  )
  reshape <- list(
    name = 'reshape',
    method = 'POST',
    path = '/reshape',
    parameters = list(),
    body = list(type = 'integer'),
    body_required = TRUE,
    body_media = 'application/json'
  )
  env$run_hook <- function(name, stage, data) {
    data$params$body <- 'client-owned representation'
    data
  }
  env$record <- function(...) list(...)
  eval(
    parse(
      text = specmill::render_operation(
        reshape,
        list(
          helper = 'record',
          hooks = list(reshape = list(pre_request = 'reshape_body'))
        )
      )
    ),
    env
  )
  stopifnot(identical(env$reshape(1L)$body, 'client-owned representation'))
  fails <- function(lines, pattern) {
    put(lines)
    error <- tryCatch(
      specmill::generate_client(
        validation = FALSE,
        root,
        config = 'specmill.yml',
        mode = 'plan'
      ),
      error = identity
    )
    stopifnot(inherits(error, 'error'), grepl(pattern, conditionMessage(error)))
  }
  fails(
    sub('path item_id:', 'path missing:', service, fixed = TRUE),
    'Unknown parameter'
  )
  fails(
    sub('name: identifier', 'name: language', service, fixed = TRUE),
    'colliding'
  )
  fails(
    sub('[params, identifier]', '[params, missing]', service, fixed = TRUE),
    'missing public parameter'
  )
  fails(
    sub('[params, identifier]', '[global, identifier]', service, fixed = TRUE),
    'start with'
  )
  fails(c(service, '      tags: {eval: malicious}'), 'Unsafe documentation tag')
  fails(
    sub(
      'required: true',
      'required: false',
      c(service, '    post_on_skip: invalid'),
      fixed = TRUE
    ),
    'true or false'
  )
  mapped <- c(
    'id: mapped',
    'schemas: {files: [schema.json]}',
    'helper: catalogue_request',
    'selection: {methods: [GET], exclude: ["^/items$"]}',
    'defaults:',
    '  request: {arguments: {amount: {value: 10.0}}}',
    'operations:',
    '  GET /items/{item_id}:',
    '    inputs:',
    '      query: {type: character, required: true}',
    '      limit: {type: numeric, default: 0}',
    '    request:',
    '      arguments:',
    '        amount: {from: [params, limit]}',
    '        body: {object: {search: {from: [params, query]}, nullable: {value: null}}}',
    '        options: {vector: {limit: {from: [params, limit]}}}',
    '        rows: {array: [{object: {query: {from: [params, query]}}}, {value: null}]}',
    '        compact: {compact_object: {zero: {value: 0.0}, retained: {value: false}, omitted: {value: null}}}',
    '        empty: {compact_object: {omitted: {value: null}}}',
    '        batch: {callback: batch_default}'
  )
  put(mapped)
  callbacks <- new.env(parent = emptyenv())
  callbacks$batch_default <- function(operation) {
    quote(as.numeric(Sys.getenv('APIPAK_TEST_BATCH', '1000')))
  }
  previous_batch <- Sys.getenv('APIPAK_TEST_BATCH', unset = NA_character_)
  Sys.unsetenv('APIPAK_TEST_BATCH')
  on.exit(
    if (is.na(previous_batch)) {
      Sys.unsetenv('APIPAK_TEST_BATCH')
    } else {
      Sys.setenv(APIPAK_TEST_BATCH = previous_batch)
    },
    add = TRUE
  )
  project <- specmill::load_project(root, callbacks = callbacks)
  selected <- project$services$mapped
  operation <- specmill::read_operations(
    selected$files,
    selected$policy
  )$operations[[1L]]
  configured <- getFromNamespace('configure_operation', 'specmill')(
    operation,
    selected
  )
  eval(
    parse(
      text = specmill::render_operation(configured$operation, configured$spec)
    ),
    env
  )
  env$catalogue_request <- function(...) list(...)
  stopifnot(identical(
    formals(env$get_item),
    formals(function(query, limit = 0) NULL)
  ))
  stopifnot(identical(
    env$get_item('a/b'),
    list(
      amount = 0,
      body = list(search = 'a/b', nullable = NULL),
      options = c(limit = 0),
      rows = list(list(query = 'a/b'), NULL),
      compact = list(zero = 0, retained = FALSE),
      empty = list(),
      batch = 1000
    )
  ))
  stopifnot(
    length(configured$operation$schema_parameters) == 2L,
    is.null(configured$operation$body)
  )
  stopifnot(inherits(tryCatch(env$get_item(), error = identity), 'error'))
  put(sub('rows: .*', 'rows: {array: {query: {value: 1}}}', mapped))
  error <- tryCatch(
    specmill::load_project(root, callbacks = callbacks),
    error = identity
  )
  stopifnot(
    inherits(error, 'error'),
    grepl('sequence of bindings', conditionMessage(error))
  )
  put(mapped)
  stopifnot(identical(
    env$get_item(NULL)$body,
    list(search = NULL, nullable = NULL)
  ))
  missing_policy <- sub(
    'query: {type: character, required: true}',
    'query: {type: character, required: true, missing_as_null: true}',
    mapped,
    fixed = TRUE
  )
  stopifnot(!identical(missing_policy, mapped))
  put(missing_policy)
  missing_service <- specmill::load_project(
    root,
    callbacks = callbacks
  )$services[[1L]]
  missing_configured <- getFromNamespace('configure_operation', 'specmill')(
    operation,
    missing_service
  )
  eval(
    parse(
      text = specmill::render_operation(
        missing_configured$operation,
        missing_configured$spec
      )
    ),
    env
  )
  stopifnot(identical(env$get_item()$body, env$get_item(NULL)$body))
  put(mapped)
  configured$spec$documentation <- TRUE
  configured$spec$docs <- list(
    examples = list(list(query = list('first', 'second')))
  )
  documented <- specmill::render_operation(
    configured$operation,
    configured$spec
  )
  example <- sub(
    "^#' ",
    '',
    grep("^#' get_item\\(", strsplit(documented, '\n')[[1L]], value = TRUE)
  )
  stopifnot(identical(
    eval(parse(text = example), env)$body$search,
    c('first', 'second')
  ))
  error <- tryCatch(specmill::load_project(root), error = identity)
  stopifnot(
    inherits(error, 'error'),
    grepl('Unresolved callback', conditionMessage(error))
  )
  cat(
    'Mappings: typed defaults, aliases, request bindings, hook order, skip/state semantics, and invalid configuration passed.\n'
  )
}
test_that('mappings bind typed defaults, request arguments, hook order and skip state', {
  mappings_acceptance()
  succeed()
})
