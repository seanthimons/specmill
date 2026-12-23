test_that('the MeSH inventory links eleven query fields to twenty selected uses without writes', {
  root <- withr::local_tempdir()
  parameter_client(root)
  before <- parameter_hashes(root)
  review <- specmill::inspect_parameters(root)
  expect_identical(review, specmill::inspect_parameters(root))
  expect_identical(parameter_hashes(root), before)
  expect_identical(class(review$parameters), 'data.frame')
  expect_identical(class(review$uses), 'data.frame')
  expect_equal(nrow(review$parameters), 11L)
  expect_equal(nrow(review$uses), 20L)
  expect_setequal(review$parameters$parameter_id, review$uses$parameter_id)
  limits <- subset(review$uses, location == 'query' & name == 'limit')
  expect_equal(nrow(limits), 4L)
  expect_setequal(
    limits$wrapper,
    c('lookupDescriptors', 'lookupPairs', 'lookupTerms', 'sparqlQuery')
  )
  expect_true(all(limits$type == 'integer' & !limits$required))
  expect_equal(sort(unlist(limits$default)), c(10L, 10L, 10L, 1000L))
  expect_true(all(limits$default_source == 'schema'))
  expect_identical(
    subset(review$uses, name == 'inference')$default[[1L]],
    FALSE
  )
  expect_identical(subset(review$uses, name == 'offset')$default[[1L]], 0L)
  expect_equal(
    subset(review$uses, name == 'match')$enum[[1L]],
    list('exact', 'contains', 'startswith')
  )
  expect_identical(
    unique(subset(limits, service == 'lookup')$constraints[[1L]]$maximum),
    50L
  )
  expect_identical(subset(review$parameters, name == 'limit')$n_uses, 4L)
  expect_false(anyDuplicated(review$uses$use_id) > 0L)

  # Compare the read-only result with the generated R interface.
  specmill::generate_client(root, config = 'specmill.yml', mode = 'apply')
  client <- new.env(parent = baseenv())
  for (file in list.files(file.path(root, 'R'), full.names = TRUE)) {
    sys.source(file, client)
  }
  for (u in split(review$uses, review$uses$wrapper)) {
    args <- formals(client[[u$wrapper[[1L]]]])
    expect_setequal(names(args), u$public_name)
    for (i in seq_len(nrow(u))) {
      name <- u$public_name[[i]]
      expect_true(
        if (u$required[[i]]) {
          identical(args[[name]], quote(expr = ))
        } else {
          identical(args[[name]], u$default[[i]])
        },
        info = paste(u$wrapper[[1L]], name)
      )
    }
  }
})

test_that('OpenAPI YAML distinguishes argument policy from schema evidence, omission and examples', {
  root <- withr::local_tempdir()
  schema <- withr::local_tempfile(fileext = '.yaml')
  writeLines(
    c(
      'openapi: 3.0.3',
      'info: {title: Inputs, version: "1"}',
      'paths:',
      '  /things/{id}:',
      '    parameters:',
      '    - {name: id, in: path, required: true, schema: {type: string}}',
      '    post:',
      '      operationId: saveThing',
      '      parameters:',
      '      - name: id',
      '        in: query',
      '        description: Search code',
      '        example: alpha',
      '        schema: {type: string, default: first, example: beta, description: An identifier}',
      '      - {name: empty, in: query, allowEmptyValue: true, schema: {type: string, default: ""}}',
      '      - {name: nullable, in: query, schema: {type: string, nullable: true, default: null}}',
      '      - {name: optional, in: query, schema: {type: string}}',
      '      - {name: token, in: header, schema: {type: string}}',
      '      - {name: hidden, in: query, schema: {type: string}}',
      '      requestBody:',
      '        content:',
      '          application/json:',
      '            schema: {type: string, example: original}',
      '      responses: {"200": {description: OK}}',
      '  /binary:',
      '    put:',
      '      operationId: upload',
      '      requestBody:',
      '        required: true',
      '        content:',
      '          application/octet-stream:',
      '            schema: {type: string, format: binary}',
      '      responses: {"200": {description: OK}}'
    ),
    schema
  )
  parameter_client(root, schema, 'inputs')
  file <- file.path(root, 'apis/default.yml')
  writeLines(
    sub(
      '^operations: .*',
      paste(
        c(
          'operations:',
          '  POST /things/{id}:',
          '    parameters:',
          '      query id: {name: code, description: Reviewed code, default: null}',
          '      header token: {env: INSPECT_TEST_KEY}',
          '      query hidden: {exclude: true}',
          '    body: {name: payload, description: Document text}',
          '    docs:',
          '      examples:',
          '      - {id: abc, code: gamma, payload: submitted}',
          '      - {id: def}'
        ),
        collapse = '\n'
      ),
      readLines(file)
    ),
    file
  )
  withr::local_envvar(c(INSPECT_TEST_KEY = 'private-example-sentinel'))
  before <- parameter_hashes(root)
  review <- specmill::inspect_parameters(root)
  expect_identical(parameter_hashes(root), before)
  expect_false(any(grepl('private-example-sentinel', deparse(review))))
  binary <- subset(review$uses, wrapper == 'upload')
  expect_identical(binary$required, TRUE)
  expect_identical(
    binary$description,
    'Raw vector of bytes to upload as application/octet-stream.'
  )
  uses <- subset(review$uses, wrapper == 'saveThing')
  expect_setequal(subset(uses, name == 'id')$location, c('path', 'query'))
  code <- subset(uses, public_name == 'code')
  expect_identical(code$parameter_description, 'Search code')
  expect_identical(code$schema_description, 'An identifier')
  expect_identical(code$description, 'Reviewed code')
  expect_identical(code$schema_default[[1]], 'first')
  expect_identical(code$default_state, 'null')
  expect_match(
    code$default_source,
    'apis/default.yml#/operations/POST ~1things~1{id}/parameters/query id/default',
    fixed = TRUE
  )
  expect_identical(code$parameter_example[[1]]$example, 'alpha')
  expect_identical(code$schema_example[[1]]$example, 'beta')
  expect_identical(code$reviewed_examples[[1]][[1]]$code, 'gamma')
  expect_length(code$reviewed_examples[[1]][[2]], 0L)
  expect_identical(subset(uses, name == 'token')$default_state, 'environment')
  expect_identical(subset(uses, name == 'hidden')$status, 'excluded')
  expect_identical(
    subset(uses, name == 'nullable')$schema_default_state,
    'null'
  )
  expect_identical(
    subset(uses, name == 'optional')$schema_default_state,
    'absent'
  )
  expect_identical(subset(uses, name == 'optional')$default_state, 'omitted')
  expect_identical(subset(uses, name == 'empty')$default[[1]], '')
  expect_identical(subset(uses, location == 'body')$public_name, 'payload')
  expect_identical(
    subset(uses, location == 'body')$description,
    'Document text'
  )
  expect_identical(subset(uses, location == 'body')$default_state, 'omitted')
})

test_that('inventory separates mapped helper arguments, retained, excluded and unsupported routes', {
  root <- withr::local_tempdir()
  writeLines(
    c('config_version: 1', 'services: [routes.yml]', 'helper: send'),
    file.path(root, 'specmill.yml')
  )
  path <- file.path(root, 'routes.yml')
  writeLines(
    c(
      'id: search',
      'schemas: {files: [paths.json]}',
      'selection: {exclude: ["^/skip$"]}',
      'operations:',
      '  GET /mapped:',
      '    inputs:',
      '      rows: {type: integer, default: 0}',
      '      mode: {type: character, required: false}',
      '    request:',
      '      arguments:',
      '        query: {object: {limit: {from: [params, rows]}}}',
      '        local_mode: {from: [params, mode]}',
      '  GET /retained:',
      '    implementation: existing',
      '    inputs: {take: {type: integer, default: 2}}',
      '    request: {arguments: {amount: {from: [params, take]}}}',
      '  GET /hidden:',
      '    exclude_parameters: [limit]'
    ),
    path
  )
  operation <- function(name, type = 'integer', format = NULL) {
    schema <- list(type = type)
    if (!is.null(format)) {
      schema$format <- format
    }
    list(
      get = list(
        operationId = name,
        parameters = list(list(
          name = 'limit',
          `in` = 'query',
          schema = schema
        )),
        responses = list('200' = list(description = 'OK'))
      )
    )
  }
  doc <- list(
    openapi = '3.0.3',
    info = list(title = 'Services', version = '1'),
    paths = list(
      '/mapped' = operation('mapped'),
      '/skip' = operation('skip'),
      '/retained' = operation('retained'),
      '/hidden' = operation('hidden'),
      '/unsupported' = operation('unsupported', 'string', 'binary')
    )
  )
  jsonlite::write_json(doc, file.path(root, 'paths.json'), auto_unbox = TRUE)
  review <- specmill::inspect_parameters(root)
  u <- review$uses
  expect_identical(
    subset(review$operations, path == '/skip')$status,
    'excluded'
  )
  expect_identical(subset(u, wrapper == 'retained')$status, 'retained')
  expect_identical(subset(u, wrapper == 'unsupported')$status, 'unsupported')
  expect_identical(subset(u, wrapper == 'hidden')$status, 'excluded')
  expect_identical(subset(u, public_name == 'rows')$wire_name, 'limit')
  expect_identical(subset(u, public_name == 'rows')$wire_location, 'query')
  expect_identical(subset(u, public_name == 'rows')$default[[1L]], 0L)
  expect_true(is.na(subset(u, public_name == 'mode')$wire_name))
  expect_identical(
    subset(u, public_name == 'mode')$bindings[[1L]],
    'local_mode'
  )
  expect_identical(subset(u, public_name == 'mode')$default_state, 'omitted')
  expect_true(is.na(subset(u, public_name == 'take')$wire_name))
  writeLines(
    c(
      'id: search',
      'schemas: {files: [paths.json]}',
      'selection: {include: []}'
    ),
    path
  )
  empty <- specmill::inspect_parameters(root)
  expect_identical(nrow(empty$parameters), 0L)
  expect_identical(nrow(empty$uses), 0L)
  expect_identical(names(empty$uses), names(u))
  expect_true(all(empty$operations$status == 'excluded'))

  writeLines(
    c('id: search', 'schemas: {files: [paths.json]}', 'prepare: custom'),
    path
  )
  callbacks <- new.env(parent = emptyenv())
  callbacks$custom <- function(...) stop('inspection ran the callback')
  pending <- specmill::inspect_parameters(root, callbacks = callbacks)
  unresolved <- subset(pending$uses, status == 'unresolved')
  expect_equal(nrow(unresolved), 4L)
  expect_true(all(is.na(unresolved$public_name)))
  expect_true(all(is.na(unresolved$wire_name)))
})

test_that('API, group and operation provenance survive repeated names and input order', {
  root <- withr::local_tempdir()
  doc <- jsonlite::read_json(test_path(
    'fixtures',
    'parameters',
    'mesh.swagger.json'
  ))
  for (id in c('east', 'west')) {
    doc$info$title <- paste(id, 'API')
    doc$host <- paste0(id, '.example.invalid')
    jsonlite::write_json(
      doc,
      file.path(root, paste0(id, '.json')),
      auto_unbox = TRUE
    )
  }
  apis <- specmill::configure_apis(root, review = FALSE)
  parameter_client(root, apis, 'many')
  path <- file.path(root, 'apis/east.yml')
  policy <- yaml::read_yaml(path, handlers = list(seq = function(x) x))
  policy$groups$east_lookup$operations[['GET /lookup/pair']] <- list(
    parameters = list('query limit' = list(name = 'rows', default = 12L)),
    docs = list(parameters = list(rows = 'Number of pairs.'))
  )
  yaml::write_yaml(policy, path)
  before <- parameter_hashes(root)
  review <- specmill::inspect_parameters(root)
  expect_identical(before, parameter_hashes(root))
  expect_identical(nrow(review$parameters), 22L)
  expect_identical(nrow(review$uses), 40L)
  expect_setequal(review$uses$api, c('east', 'west'))
  pair <- subset(review$uses, public_name == 'rows')
  expect_identical(pair$wrapper, 'east_lookupPairs')
  expect_identical(pair$wire_name, 'limit')
  expect_identical(pair$default[[1L]], 12L)
  expect_identical(pair$schema_default[[1L]], 10L)
  expect_identical(pair$description, 'Number of pairs.')
  expect_identical(
    pair$description_source,
    'apis/east.yml#/groups/east_lookup/operations/GET ~1lookup~1pair/docs/parameters/rows'
  )
  expect_identical(
    pair$public_name_source,
    'apis/east.yml#/groups/east_lookup/operations/GET ~1lookup~1pair/parameters/query limit/name'
  )
  expect_identical(
    subset(
      review$uses,
      wrapper == 'west_lookupPairs' & name == 'limit'
    )$default[[1L]],
    10L
  )
  configuration <- file.path(root, 'specmill.yml')
  project <- yaml::read_yaml(
    configuration,
    handlers = list(seq = function(x) x)
  )
  project$services <- rev(project$services)
  yaml::write_yaml(project, configuration)
  expect_identical(specmill::inspect_parameters(root), review)
})

test_that('inspection follows merged sources, pagination defaults and directly mapped request bodies', {
  root <- withr::local_tempdir()
  file <- system.file(
    'catalogue/schema.json',
    package = 'specmill',
    mustWork = TRUE
  )
  file.copy(file, file.path(root, c('a.json', 'b.json')))
  writeLines(
    c('config_version: 1', 'services: [service.yml]', 'helper: send'),
    file.path(root, 'specmill.yml')
  )
  writeLines(
    c(
      'id: catalogue',
      'schemas: {files: [a.json, b.json]}',
      'operations:',
      '  GET /items:',
      '    pagination: {mode: page, parameter: page, start: 1, max_pages: 3}',
      '  POST /items:',
      '    inputs: {payload: {type: object, required: true}}',
      '    request: {arguments: {body: {from: [params, payload]}}}'
    ),
    file.path(root, 'service.yml')
  )
  review <- specmill::inspect_parameters(root)
  expect_setequal(review$operations$source, c('a.json', 'b.json'))
  expect_identical(anyDuplicated(review$uses$use_id), 0L)
  inputs <- subset(review$uses, path == '/items' & method == 'GET')
  expect_setequal(inputs$public_name, c('page', 'all_pages', 'max_pages'))
  expect_equal(subset(inputs, name == 'page')$default, list(1L))
  expect_identical(
    subset(inputs, name == 'page')$default_source,
    'service.yml#/operations/GET ~1items/pagination/start'
  )
  expect_identical(subset(inputs, name == 'max_pages')$default, list(3L))
  expect_identical(
    subset(inputs, name == 'max_pages')$default_source,
    'service.yml#/operations/GET ~1items/pagination/max_pages'
  )
  expect_identical(subset(inputs, name == 'all_pages')$default, list(TRUE))
  expect_true(all(is.na(subset(inputs, location == 'client')$wire_name)))
  payload <- subset(review$uses, public_name == 'payload')
  expect_identical(payload$location, 'body')
  expect_identical(payload$wire_location, 'body')
  expect_true(payload$schema_required)
  expect_match(payload$source_location, 'requestBody')
  expect_true(length(payload$constraints[[1]]$properties) > 0L)
})

test_that('a mapped wire destination never replaces a native field and an invalid default stays inspectable', {
  root <- withr::local_tempdir()
  file.copy(
    test_path('fixtures', 'parameters', 'mesh.swagger.json'),
    file.path(root, 'mesh.json')
  )
  writeLines(
    c('config_version: 1', 'services: [service.yml]', 'helper: send'),
    file.path(root, 'specmill.yml')
  )
  writeLines(
    c(
      'id: mesh',
      'schemas: {files: [mesh.json]}',
      'operations:',
      '  GET /sparql:',
      '    request: {arguments: {query: {object: {format: {from: [params, offset]}}}}}',
      '  GET /lookup/pair:',
      '    parameters: {query limit: {default: 999}}'
    ),
    file.path(root, 'service.yml')
  )
  before <- parameter_hashes(root)
  review <- specmill::inspect_parameters(root)
  expect_identical(parameter_hashes(root), before)
  offset <- subset(review$uses, public_name == 'offset')
  expect_identical(offset$name, 'offset')
  expect_identical(offset$wire_name, 'format')
  expect_identical(offset$default, list(0L))
  expect_identical(offset$schema_default, list(0L))
  bad <- subset(review$uses, wrapper == 'lookupPairs' & name == 'limit')
  expect_identical(bad$status, 'unsupported')
  expect_equal(bad$default, list(999))
  expect_match(bad$default_problem, 'Invalid numeric bounds')
  expect_match(
    subset(review$operations, wrapper == 'lookupPairs')$reason,
    'Invalid configuration default'
  )
  writeLines(
    c(
      'config_version: 1',
      'services: [service.yml, second.yml]',
      'helper: send'
    ),
    file.path(root, 'specmill.yml')
  )
  writeLines(
    c('id: other', 'schemas: {files: [mesh.json]}'),
    file.path(root, 'second.yml')
  )
  expect_error(specmill::inspect_parameters(root), 'collide across services')
})

test_that('an explicit inputs map replaces inherited defaults, including the source pointer', {
  root <- withr::local_tempdir()
  file.copy(
    test_path('fixtures', 'parameters', 'mesh.swagger.json'),
    file.path(root, 'mesh.json')
  )
  writeLines(
    c('config_version: 1', 'services: [service.yml]', 'helper: send'),
    file.path(root, 'specmill.yml')
  )
  writeLines(
    c(
      'id: mesh',
      'schemas: {files: [mesh.json]}',
      'selection: {include: ["GET /sparql"]}',
      'defaults:',
      '  inputs: {rows: {type: integer, default: 4}}',
      '  request: {arguments: {query: {object: {limit: {from: [params, rows]}}}}}',
      'operations:',
      '  GET /sparql:',
      '    inputs: {rows: {type: integer, required: false}}'
    ),
    file.path(root, 'service.yml')
  )
  row <- specmill::inspect_parameters(root)$uses
  expect_identical(row$default_state, 'omitted')
  expect_identical(row$default_source, 'none')
  expect_identical(row$schema_default, list(1000L))
})

test_that('Discovery bodies retain neutral source evidence and paging controls remain local', {
  root <- withr::local_tempdir()
  parameter_client(
    root,
    test_path('fixtures', 'discovery', 'monitoring.json'),
    'monitor'
  )
  inventory <- specmill::inspect_parameters(root)
  bodies <- subset(inventory$uses, location == 'body')
  expect_equal(nrow(bodies), 2L)
  expect_true(all(grepl(
    '/methods/lookup',
    bodies$source_location,
    fixed = TRUE
  )))
  controls <- subset(inventory$uses, location == 'client')
  expect_setequal(controls$name, c('all_pages', 'max_pages'))
  expect_true(all(is.na(controls$wire_location)))
})
