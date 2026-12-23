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
  expect_setequal(limits$wrapper, c('lookupDescriptors', 'lookupPairs', 'lookupTerms', 'sparqlQuery'))
  expect_true(all(limits$type == 'integer' & !limits$required))
  expect_equal(sort(unlist(limits$default)), c(10L, 10L, 10L, 1000L))
  expect_true(all(limits$default_source == 'schema'))
  expect_identical(subset(review$uses, name == 'inference')$default[[1L]], FALSE)
  expect_identical(subset(review$uses, name == 'offset')$default[[1L]], 0L)
  expect_equal(subset(review$uses, name == 'match')$enum[[1L]], list('exact', 'contains', 'startswith'))
  expect_identical(unique(subset(limits, service == 'lookup')$constraints[[1L]]$maximum), 50L)
  expect_identical(subset(review$parameters, name == 'limit')$n_uses, 4L)
  expect_false(anyDuplicated(review$uses$use_id) > 0L)
})

test_that('OpenAPI YAML distinguishes argument policy from schema evidence, omission and examples', {
  root <- withr::local_tempdir()
  schema <- withr::local_tempfile(fileext = '.yaml')
  writeLines(c(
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
    '      responses: {"200": {description: OK}}'
  ), schema)
  parameter_client(root, schema, 'inputs')
  file <- file.path(root, 'apis/default.yml')
  writeLines(sub('^operations: .*',paste(c(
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
  ),collapse='\n'),readLines(file)),file)
  withr::local_envvar(c(INSPECT_TEST_KEY = 'private-example-sentinel'))
  before <- parameter_hashes(root)
  review <- specmill::inspect_parameters(root)
  expect_identical(parameter_hashes(root), before)
  expect_false(any(grepl('private-example-sentinel', deparse(review))))
  uses <- review$uses
  expect_setequal(subset(uses, name == 'id')$location, c('path', 'query'))
  code <- subset(uses, public_name == 'code')
  expect_identical(code$parameter_description, 'Search code')
  expect_identical(code$schema_description, 'An identifier')
  expect_identical(code$description, 'Reviewed code')
  expect_identical(code$schema_default[[1]], 'first')
  expect_identical(code$default_state, 'null')
  expect_match(code$default_source, 'apis/default.yml#/operations/POST ~1things~1{id}/parameters/query id/default', fixed = TRUE)
  expect_identical(code$parameter_example[[1]]$example, 'alpha')
  expect_identical(code$schema_example[[1]]$example, 'beta')
  expect_identical(code$reviewed_examples[[1]][[1]]$code, 'gamma')
  expect_length(code$reviewed_examples[[1]][[2]], 0L)
  expect_identical(subset(uses, name == 'token')$default_state, 'environment')
  expect_identical(subset(uses, name == 'hidden')$status, 'excluded')
  expect_identical(subset(uses, name == 'nullable')$schema_default_state, 'null')
  expect_identical(subset(uses, name == 'optional')$schema_default_state, 'absent')
  expect_identical(subset(uses, name == 'optional')$default_state, 'omitted')
  expect_identical(subset(uses, name == 'empty')$default[[1]], '')
  expect_identical(subset(uses, location == 'body')$public_name, 'payload')
  expect_identical(subset(uses, location == 'body')$description, 'Document text')
  expect_identical(subset(uses, location == 'body')$default_state, 'omitted')
})
