test_that('upstream conflicts stay distinct from reviewed local exceptions', {
  root <- withr::local_tempdir()
  parameter_client(root)
  file <- file.path(root, 'apis/lookup.yml')
  policy <- yaml::read_yaml(file, handlers = list(seq = function(x) x))
  policy$operations[['GET /lookup/pair']] <- list(
    parameters = list('query limit' = list(name = 'rows', default = 12L)),
    docs = list(
      parameters = list(rows = 'Number of pairs.'),
      examples = list(list(rows = 5L))
    )
  )
  yaml::write_yaml(policy, file)
  before <- parameter_hashes(root)
  review <- specmill::inspect_parameters(root)
  expect_identical(parameter_hashes(root), before)
  for (view in c('conflicts', 'missing', 'overrides')) {
    x <- review[[view]]
    expect_identical(class(x), 'data.frame')
    expect_true(all(x$use_id %in% review$uses$use_id))
    expect_true(all(x$parameter_id %in% review$parameters$parameter_id))
  }
  limits <- subset(review$conflicts, name == 'limit' & layer == 'schema')
  upstream <- subset(limits, field == 'default')
  expect_equal(nrow(upstream), 4L)
  expect_identical(sort(unlist(upstream$value)), c(10L, 10L, 10L, 1000L))
  expect_length(unique(subset(upstream, service == 'lookup')$variant), 1L)
  expect_equal(length(unique(upstream$variant)), 2L)
  bounds <- subset(limits, field == 'bounds' & service == 'lookup')
  expect_equal(nrow(bounds), 3L)
  expect_true(all(vapply(
    bounds$value,
    function(x) {
      identical(x$minimum, 1L) && identical(x$maximum, 50L)
    },
    logical(1)
  )))
  expect_false('type' %in% limits$field)
  descriptions <- subset(
    review$conflicts,
    name == 'label' & layer == 'schema' & field == 'description'
  )
  expect_length(unique(descriptions$variant), 3L)
  expect_false(any(descriptions$overridden))
  effective <- subset(
    review$conflicts,
    name == 'limit' & layer == 'effective' & field == 'default'
  )
  expect_identical(sort(unlist(effective$value)), c(10L, 10L, 12L, 1000L))
  expect_identical(effective$public_name[effective$overridden], 'rows')
  exceptions <- subset(
    review$overrides,
    wrapper == 'lookupPairs' & name == 'limit'
  )
  expect_setequal(
    exceptions$field,
    c('public_name', 'description', 'default', 'example')
  )
  value <- subset(exceptions, field == 'default')
  expect_identical(value$value[[1L]], 12L)
  expect_identical(value$upstream[[1L]], 10L)
  expect_match(
    value$evidence_source,
    'apis/lookup.yml#/operations/GET ~1lookup~1pair/parameters/query limit/default',
    fixed = TRUE
  )
  expect_false(
    'rows' %in% subset(review$missing, field == 'example')$public_name
  )
})

review_client <- function(root, paths) {
  schema <- withr::local_tempfile(fileext = '.yaml')
  writeLines(
    c(
      'openapi: 3.0.3',
      'info: {title: Review, version: "1"}',
      'servers: [{url: "https://example.invalid/api"}]',
      'paths:',
      paths
    ),
    schema
  )
  parameter_client(root, schema, 'review')
}

test_that('different field shapes, enums and examples keep their routes and exact values', {
  root <- withr::local_tempdir()
  review_client(
    root,
    c(
      '  /numbers:',
      '    get:',
      '      operationId: numbers',
      '      parameters:',
      '      - {in: query, name: limit, description: Count, example: 1, schema: {type: integer, enum: [1, 2], default: 2}}',
      '      - {in: header, name: limit, description: Header, example: Code, schema: {type: string}}',
      '      - {in: query, name: kind, description: Kind code, example: A, schema: {type: string, enum: [A, B]}}',
      '      responses: {"200": {description: OK}}',
      '  /everything:',
      '    get:',
      '      operationId: everything',
      '      parameters:',
      '      - {in: query, name: limit, description: Count, example: All, schema: {type: string, enum: [All], default: All}}',
      '      - {in: query, name: kind, description: Kind code, example: A, schema: {type: string, enum: [B, A]}}',
      '      responses: {"200": {description: OK}}',
      '  /many:',
      '    get:',
      '      operationId: many',
      '      parameters:',
      '      - {in: query, name: limit, required: true, description: Counts, example: [3, 5], schema: {type: array, items: {type: integer}}}',
      '      responses: {"200": {description: OK}}'
    )
  )
  result <- specmill::inspect_parameters(root)
  conflicts <- result$conflicts
  expect_true(all(conflicts$name == 'limit' & conflicts$location == 'query'))
  expect_true(all(
    c(
      'type',
      'shape',
      'required',
      'enum',
      'description',
      'example',
      'default'
    ) %in%
      conflicts$field
  ))
  expect_identical(
    subset(
      conflicts,
      field == 'default' & layer == 'effective' & wrapper == 'everything'
    )$value[[1]],
    'All'
  )
  expect_equal(nrow(result$missing), 0L)
  expect_equal(nrow(result$overrides), 0L)
  expect_equal(nrow(subset(result$uses, location == 'header')), 1L)
})

test_that('review distinguishes absent, unusable, invalid and masked evidence without writing', {
  root <- withr::local_tempdir()
  review_client(
    root,
    c(
      '  /search:',
      '    get:',
      '      operationId: searchRecords',
      '      parameters:',
      '      - {in: query, name: limit, description: "TODO", example: 12, schema: {type: integer, minimum: 1, maximum: 10, default: 20}}',
      '      - {in: query, name: code, description: " ", schema: {type: string, example: string}}',
      '      - {in: query, name: label, schema: {type: string}}',
      '      - {in: query, name: offset, description: Skip records, example: 0, schema: {type: integer}}',
      '      - {in: query, name: full, description: Include metadata, example: false, schema: {type: boolean}}',
      '      - {in: query, name: hidden, description: Hidden setting, schema: {type: string}}',
      '      - in: query',
      '        name: range',
      '        description: Row interval',
      '        schema: {type: string, pattern: "^[0-9]+:[0-9]+$"}',
      '        examples:',
      '          valid: {value: "0:10"}',
      '          wrong: {value: text}',
      '          remote: {externalValue: "https://example.invalid/external"}',
      '      responses: {"200": {description: OK}}'
    )
  )
  file <- file.path(root, 'apis/default.yml')
  policy <- yaml::read_yaml(file, handlers = list(seq = function(x) x))
  policy$operations[['GET /search']] <- list(
    parameters = list(
      'query limit' = list(name = 'rows'),
      'query hidden' = list(exclude = TRUE)
    ),
    docs = list(examples = list(list(rows = 0L), list(rows = 5L)))
  )
  yaml::write_yaml(policy, file)
  before <- parameter_hashes(root)
  result <- specmill::inspect_parameters(root)
  missing <- result$missing
  bad <- subset(missing, public_name == 'rows' & problem == 'invalid')
  expect_setequal(bad$field, c('default', 'example'))
  expect_equal(nrow(bad), 3L)
  expect_true(all(bad$path == '/search' & bad$method == 'GET'))
  expect_true(all(bad$wrapper == 'searchRecords' & nzchar(bad$reason)))
  expect_true(all(grepl(
    '#/paths/~1search/get/parameters/0',
    bad$source_location,
    fixed = TRUE
  )))
  expect_true(any(grepl(
    'apis/default.yml#/operations/GET ~1search/docs/examples/0/rows',
    bad$evidence_source,
    fixed = TRUE
  )))
  expect_false(any(
    missing$field == 'example' &
      missing$problem == 'absent' &
      missing$name %in% c('limit', 'range')
  ))
  expect_true(any(
    missing$name == 'range' &
      missing$problem == 'invalid' &
      grepl('pattern', missing$reason)
  ))
  expect_true(any(missing$name == 'range' & missing$problem == 'external'))
  expect_true(all(subset(missing, name %in% c('limit', 'range'))$has_example))
  expect_false(any(subset(missing, name %in% c('code', 'label'))$has_example))
  expect_setequal(
    subset(missing, field == 'description')$name,
    c('limit', 'label', 'code')
  )
  expect_identical(
    subset(missing, name == 'code' & field == 'example')$problem,
    'placeholder'
  )
  expect_identical(
    subset(missing, name == 'label' & field == 'example')$problem,
    'absent'
  )
  expect_false(any(missing$name %in% c('offset', 'full', 'hidden')))
  expect_true(any(
    result$overrides$name == 'hidden' & result$overrides$field == 'exclude'
  ))
  expect_identical(subset(result$uses, name == 'limit')$default[[1L]], 20L)
  expect_true(all(
    subset(result$uses, name %in% c('offset', 'full'))$default_state ==
      'omitted'
  ))
  expect_error(
    specmill::generate_client(
      root,
      config = 'specmill.yml',
      mode = 'apply',
      validation = FALSE
    ),
    'Invalid selected operation defaults'
  )
  expect_identical(before, parameter_hashes(root))
  policy$operations[['GET /search']]$parameters[['query limit']]$default <- 8L
  yaml::write_yaml(policy, file)
  repaired <- specmill::inspect_parameters(root)
  expect_identical(subset(repaired$uses, name == 'limit')$default[[1L]], 8L)
  expect_true(any(
    repaired$missing$field == 'default' &
      repaired$missing$problem == 'masked_invalid'
  ))
})

test_that('empty and clean inventories keep the same review columns', {
  clean <- withr::local_tempdir()
  empty <- withr::local_tempdir()
  review_client(
    clean,
    c(
      '  /ready:',
      '    get:',
      '      operationId: ready',
      '      parameters:',
      '      - {in: query, name: id, description: Lookup key, example: alpha, schema: {type: string}}',
      '      responses: {"200": {description: OK}}'
    )
  )
  review_client(
    empty,
    c(
      '  /ready:',
      '    get:',
      '      operationId: ready',
      '      responses: {"200": {description: OK}}'
    )
  )
  a <- specmill::inspect_parameters(clean)
  b <- specmill::inspect_parameters(empty)
  for (name in c('missing', 'conflicts', 'overrides')) {
    expect_equal(nrow(a[[name]]), 0L)
    expect_identical(a[[name]], b[[name]])
  }
})

test_that('property annotations and declaration order do not masquerade as shape differences', {
  root <- withr::local_tempdir()
  routes <- function(name, note, example, required) {
    c(
      paste0('  /', name, ':'),
      '    post:',
      paste0('      operationId: ', name),
      '      requestBody:',
      '        required: true',
      '        content:',
      '          application/json:',
      '            schema:',
      '              type: object',
      paste0('              required: [', required, ']'),
      '              properties:',
      paste0(
        '                description: {type: string, description: ',
        note,
        '}'
      ),
      paste0('                count: {type: integer, example: ', example, '}'),
      '      responses: {"200": {description: OK}}'
    )
  }
  review_client(
    root,
    c(
      routes('first', 'Original', 1, 'description, count'),
      routes('second', 'Updated', 2, 'count, description')
    )
  )
  review <- specmill::inspect_parameters(root)
  expect_false('shape' %in% review$conflicts$field)
  expect_identical(nrow(review$uses), 2L)
  expect_true(all(review$uses$location == 'body'))
})

test_that('conflicts are scoped per API and exceptions do not leak to a namesake', {
  root <- withr::local_tempdir()
  for (api in c('east', 'west')) {
    doc <- jsonlite::read_json(test_path(
      'fixtures',
      'parameters',
      'mesh.swagger.json'
    ))
    doc$info$title <- paste(api, 'API')
    doc$host <- paste0(api, '.example.invalid')
    if (api == 'west') {
      doc$paths[['/sparql']] <- NULL
      for (key in names(doc$paths)) {
        for (i in seq_along(doc$paths[[key]]$get$parameters)) {
          p <- doc$paths[[key]]$get$parameters[[i]]
          if (p$name == 'limit') {
            doc$paths[[key]]$get$parameters[[i]]$default <- 20L
          }
        }
      }
    }
    jsonlite::write_json(
      doc,
      file.path(root, paste0(api, '.json')),
      auto_unbox = TRUE
    )
  }
  parameter_client(root, specmill::configure_apis(root, review = FALSE), 'many')
  file <- file.path(root, 'apis/east.yml')
  policy <- yaml::read_yaml(file, handlers = list(seq = function(x) x))
  policy$groups$east_lookup$operations[['GET /lookup/pair']] <- list(
    parameters = list('query limit' = list(name = 'rows', default = NULL))
  )
  yaml::write_yaml(policy, file)
  before <- parameter_hashes(root)
  review <- specmill::inspect_parameters(root)
  expect_identical(parameter_hashes(root), before)
  limits <- subset(review$conflicts, name == 'limit' & field == 'default')
  expect_identical(unique(limits$api), 'east')
  expect_identical(
    subset(limits, public_name == 'rows' & layer == 'effective')$state,
    'null'
  )
  local <- subset(review$overrides, field == 'default' & name == 'limit')
  expect_identical(local$api, 'east')
  expect_identical(local$value, list(NULL))
  expect_identical(local$state, 'null')
  expect_match(
    local$evidence_source,
    'apis/east.yml#/groups/east_lookup/operations/',
    fixed = TRUE
  )
})

test_that('reviewed sequences, transport and stale names follow the public example contract', {
  root <- withr::local_tempdir()
  review_client(
    root,
    c(
      '  /search:',
      '    get:',
      '      operationId: searchRecords',
      '      parameters:',
      '      - {in: query, name: ids, schema: {type: array, items: {type: integer}}}',
      '      - {in: query, name: tags, example: [""], schema: {type: array, items: {type: string}}}',
      '      - {in: query, name: page, example: 1, schema: {type: integer, minimum: 1, default: -1}}',
      '      - {in: query, name: count, schema: {type: integer, minimum: 1}}',
      '      responses: {"200": {description: OK}}',
      '  /upload:',
      '    put:',
      '      operationId: upload',
      '      requestBody:',
      '        required: true',
      '        content:',
      '          application/octet-stream:',
      '            example: alice',
      '            schema: {type: string, format: binary}',
      '      responses: {"200": {description: OK}}'
    )
  )
  file <- file.path(root, 'apis/default.yml')
  policy <- yaml::read_yaml(file, handlers = list(seq = function(x) x))
  policy$operations[['GET /search']] <- list(
    parameters = list('query page' = list(name = 'rows', required = TRUE)),
    docs = list(
      examples = list(list(
        ids = list(3L, 5L),
        page = 2L,
        count = 0L,
        typo = 4L
      ))
    )
  )
  yaml::write_yaml(policy, file)
  review <- specmill::inspect_parameters(root)
  expect_true(subset(review$uses, name == 'ids')$has_example)
  expect_false(any(
    subset(review$uses, name == 'tags' | location == 'body')$has_example
  ))
  bad <- subset(review$missing, field == 'example' & problem == 'invalid')
  expect_match(subset(bad, name == 'tags')$reason, 'Empty query')
  expect_match(subset(bad, location == 'body')$reason, 'raw vector')
  stale <- subset(bad, public_name == 'rows')
  expect_match(stale$reason, 'unknown.*page')
  expect_match(
    subset(review$operations, wrapper == 'searchRecords')$reason,
    'unknown.*typo'
  )
  expect_match(stale$evidence_source, 'docs/examples/0/page', fixed = TRUE)
  expect_true(any(
    review$missing$name == 'page' & review$missing$problem == 'masked_invalid'
  ))
  zero <- subset(review$overrides, field == 'example' & name == 'count')
  expect_identical(zero$upstream_state, 'absent')
  expect_identical(zero$value[[1L]], list(0L))
  expect_identical(
    review$overrides$parameter_id,
    sort(review$overrides$parameter_id, method = 'radix')
  )
})

test_that('local constraints stay distinct from wire constraints and validate public values', {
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
      '  GET /lookup/pair:',
      '    inputs: {rows: {type: integer, minimum: 10, default: 2}}',
      '    request: {arguments: {query: {object: {limit: {from: [params, rows]}}}}}',
      '    docs: {examples: [{rows: 2}, {rows: 51}]}',
      '  GET /lookup/descriptor:',
      '    extra_parameters: {size: {type: integer, minimum: 10}}',
      '  GET /lookup/term:',
      '    extra_parameters: {size: {type: integer, minimum: 1}}'
    ),
    file.path(root, 'service.yml')
  )
  before <- parameter_hashes(root)
  review <- specmill::inspect_parameters(root)
  expect_identical(parameter_hashes(root), before)
  mapped <- subset(review$uses, public_name == 'rows')
  expect_false(mapped$has_example)
  expect_match(mapped$default_problem, 'numeric bounds')
  expect_identical(mapped$constraints[[1L]]$minimum, 1L)
  expect_identical(mapped$public_constraints[[1L]]$minimum, 10L)
  expect_equal(
    nrow(subset(review$missing, public_name == 'rows' & problem == 'invalid')),
    3L
  )
  local <- subset(review$conflicts, name == 'size' & field == 'bounds')
  expect_identical(local$layer, rep('effective', 2L))
  expect_true(all(local$overridden))
  expect_true(all(grepl(
    'extra_parameters/size',
    local$evidence_source,
    fixed = TRUE
  )))
  edits <- subset(review$overrides, name == 'size')
  expect_equal(
    nrow(subset(edits, field == 'bounds' & upstream_state == 'absent')),
    2L
  )
  expect_false('required' %in% edits$field)
  expect_true(all(subset(edits, field == 'type')$upstream_state == 'absent'))
  expect_true(all(subset(review$uses, name == 'size')$type == 'unknown'))
  expect_false(any(
    review$conflicts$name == 'size' & review$conflicts$layer == 'schema'
  ))
  expect_identical(
    review$conflicts$parameter_id,
    sort(review$conflicts$parameter_id, method = 'radix')
  )
})
