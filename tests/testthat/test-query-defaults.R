test_that('a reviewed lookup default changes omitted requests independently of examples', {
  root <- withr::local_tempdir()
  parameter_client(root)
  parameter_generate(root, 'apply')
  before <- parameter_client_env(root)
  wrappers <- c('lookupDescriptors', 'lookupPairs', 'lookupTerms')
  args <- function(env) {
    lapply(wrappers, function(name) formals(env[[name]])$limit)
  }
  expect_identical(args(before), rep(list(10L), 3L))
  rule <- lookup_default()
  rule$description <- 'Number of matches to return.'
  rule$example <- 5L
  required <- function(name, example) {
    list(
      scope = rule$scope,
      location = 'query',
      names = list(name),
      type = 'string',
      required = TRUE,
      example = example
    )
  }
  rules <- list(
    lookup_limit = rule,
    label = required('label', 'vitamin C'),
    descriptor = required('descriptor', 'D000001')
  )
  write_parameter_rules(root, rules)
  hashes <- parameter_hashes(root)
  report <- specmill::inspect_parameters(root)
  plan <- parameter_generate(root, 'plan')
  expect_identical(report$parameter_rules, plan$parameter_rules)
  expect_identical(
    report$parameter_rules,
    specmill::inspect_client(root)$parameter_rules
  )
  changes <- query_defaults(report)
  expect_equal(nrow(changes), 3L)
  expect_setequal(changes$wrapper, wrappers)
  expect_true(all(changes$rule_id == 'lookup_limit'))
  expect_true(all(changes$status == 'inherited' & changes$change == 'new'))
  expect_identical(changes$previous, rep(list(10L), 3L))
  expect_true(all(changes$previous_source == 'schema'))
  expect_true(all(changes$previous_state == 'value'))
  expect_identical(changes$effective, rep(list(25L), 3L))
  expect_true(all(changes$effective_state == 'value'))
  source <- 'apis/parameters.yml#/rules/lookup_limit/default'
  expect_true(all(changes$effective_source == source))
  printed <- paste(capture.output(print(plan)), collapse = '\n')
  expect_match(printed, 'lookupDescriptors')
  expect_match(printed, '10L.*25L')
  expect_match(printed, source, fixed = TRUE)
  limits <- lookup_limits(report)
  expect_identical(limits$default, changes$effective)
  expect_identical(limits$schema_default, changes$previous)
  expect_identical(limits$default_source, changes$effective_source)
  expect_true(all(limits$description == rule$description))
  expect_identical(
    limits$reviewed_examples,
    rep(list(list(list(limit = 5L))), 3L)
  )
  expect_identical(
    subset(report$uses, service == 'sparql' & name == 'limit')$default,
    list(1000L)
  )
  expect_error(parameter_generate(root, 'check'), 'stale')
  expect_identical(parameter_hashes(root), hashes)
  parameter_generate(root, 'apply')
  client <- parameter_client_env(root)
  expect_identical(args(client), rep(list(25L), 3L))
  expect_identical(formals(client$sparqlQuery), formals(before$sparqlQuery))
  withr::local_options(list(
    mesh.dry_run = TRUE,
    mesh.request = list(base_url = 'http://127.0.0.1:1/mesh')
  ))
  for (name in wrappers) {
    values <- list(label = 'vitamin C')
    if (name == 'lookupPairs') {
      values$descriptor <- 'D000001'
    }
    url <- function(...) do.call(client[[name]], c(values, list(...)))$url
    expect_match(url(), 'limit=25$')
    expect_match(url(limit = 7L), 'limit=7$')
    expect_false(grepl('limit=', url(limit = NULL), fixed = TRUE))
    expect_identical(
      url(limit = 7L),
      do.call(before[[name]], c(values, list(limit = 7L)))$url
    )
    page <- readLines(file.path(root, 'man', paste0(name, '.Rd')))
    expect_true(any(grepl('limit = 25L', page, fixed = TRUE)))
    expect_true(any(grepl('limit = 5L', page, fixed = TRUE)))
  }
  expect_match(client$sparqlQuery(query = 'ASK {}')$url, 'limit=1000')
  stable <- parameter_hashes(root)
  again <- query_defaults(parameter_generate(root, 'apply'))
  expect_true(all(again$change == 'unchanged'))
  expect_identical(again$previous, changes$effective)
  expect_true(all(again$previous_source == source))
  parameter_generate(root, 'check')
  expect_identical(parameter_hashes(root), stable)
})

test_that('null, zero and false remain distinct from absent policy and local exceptions', {
  root <- withr::local_tempdir()
  parameter_client(root)
  parameter_schema_edit(root, function(doc) {
    inputs <- doc$paths[['/sparql']]$get$parameters
    inputs[[3L]]$default <- TRUE
    inputs[[4L]]$default <- 11L
    doc$paths[['/sparql']]$get$parameters <- inputs
    doc
  })
  policy <- parameter_policy_file(root)
  cfg <- read_parameter_policy(policy)
  cfg$operations[['GET /lookup/pair']] <- list(
    parameters = list('query limit' = list(default = 7L, name = 'rows'))
  )
  cfg$operations[['GET /lookup/term']] <- list(
    parameters = list('query limit' = list(default = NULL))
  )
  yaml::write_yaml(cfg, policy)
  rules <- list(lookup_limit = lookup_default(NULL))
  global <- function(name, type, default) {
    list(
      scope = list(api = 'mesh', group = 'sparql'),
      location = 'query',
      names = list(name),
      type = type,
      default = default
    )
  }
  rules$offset <- global('offset', 'integer', 0L)
  rules$infer <- global('inference', 'boolean', FALSE)
  write_parameter_rules(root, rules)
  review <- specmill::inspect_parameters(root)
  changes <- query_defaults(review)
  expect_equal(nrow(changes), 5L)
  expect_identical(subset(changes, rule_id == 'offset')$previous, list(11L))
  expect_identical(subset(changes, rule_id == 'infer')$previous, list(TRUE))
  expect_identical(subset(changes, rule_id == 'offset')$effective, list(0L))
  expect_identical(subset(changes, rule_id == 'infer')$effective, list(FALSE))
  rows <- subset(changes, rule_id == 'lookup_limit')
  expect_true(all(rows$value_state == 'null'))
  expect_identical(rows$effective, list(NULL, 7L, NULL))
  expect_identical(rows$effective_state, c('null', 'value', 'null'))
  expect_identical(rows$status, c('inherited', 'exception', 'exception'))
  expect_identical(rows$public_name, c('limit', 'rows', 'limit'))
  expect_true(all(grepl(
    '/operations/GET ~1lookup~1',
    rows$effective_source[2:3],
    fixed = TRUE
  )))
  expect_identical(
    lookup_limits(review)$default_state,
    c('null', 'value', 'null')
  )
  expect_identical(lookup_limits(review)$default_source, rows$effective_source)
  parameter_generate(root, 'apply')
  withr::local_options(list(mesh.dry_run = TRUE))
  client <- parameter_client_env(root)
  expect_true(is.null(formals(client$lookupDescriptors)$limit))
  expect_true(is.null(formals(client$lookupTerms)$limit))
  expect_identical(formals(client$lookupPairs)$rows, 7L)
  expect_identical(formals(client$sparqlQuery)$offset, 0L)
  expect_identical(formals(client$sparqlQuery)$inference, FALSE)
  expect_match(
    client$sparqlQuery(query = 'ASK {}')$url,
    'offset=0&limit=1000&inference=false$'
  )
  expect_match(
    client$lookupPairs(label = 'A', descriptor = 'D', rows = 8L)$url,
    'limit=8$'
  )
  expect_false(grepl(
    'limit=',
    client$lookupDescriptors(label = 'A')$url,
    fixed = TRUE
  ))
  expect_match(
    client$lookupDescriptors(label = 'A', limit = 10L)$url,
    'limit=10$'
  )
  expect_true(all(
    query_defaults(parameter_generate(root, 'check'))$change == 'unchanged'
  ))
  rules$lookup_limit$default <- 22L
  write_parameter_rules(root, rules)
  changed <- subset(
    query_defaults(parameter_generate(root, 'plan')),
    rule_id == 'lookup_limit'
  )
  expect_identical(changed$previous_state, c('null', 'value', 'null'))
  expect_identical(changed$effective, list(22L, 7L, NULL))
  expect_identical(changed$change, c('changed', 'changed', 'changed'))
  rules$lookup_limit$description <- 'Optional lookup count.'
  rules$lookup_limit$default <- NULL
  write_parameter_rules(root, rules)
  parameter_generate(root, 'apply')
  clean <- parameter_client_env(root)
  expect_identical(formals(clean$lookupDescriptors)$limit, 10L)
  expect_identical(formals(clean$lookupPairs)$rows, 7L)
  expect_true(is.null(formals(clean$lookupTerms)$limit))
  parameter_generate(root, 'check')
})

test_that('replacement and removal compare the same query use across rule IDs', {
  root <- withr::local_tempdir()
  parameter_client(root)
  write_parameter_rules(root, list(lookup_limit = lookup_default()))
  parameter_generate(root, 'apply')
  old_source <- 'apis/parameters.yml#/rules/lookup_limit/default'
  replacement <- lookup_default(50L)
  write_parameter_rules(root, list(renamed = replacement))
  plan <- parameter_generate(root, 'plan')
  changes <- query_defaults(plan)
  expect_identical(nrow(changes), 6L)
  expect_true(all(changes$previous_source == old_source))
  expect_identical(changes$previous, rep(list(25L), 6L))
  expect_identical(changes$effective, rep(list(50L), 6L))
  expect_true(all(
    changes$effective_source == 'apis/parameters.yml#/rules/renamed/default'
  ))
  expect_equal(sum(changes$change == 'lost'), 3L)
  expect_equal(sum(changes$change == 'new'), 3L)
  expect_identical(
    plan$parameter_rules,
    specmill::inspect_parameters(root)$parameter_rules
  )
  broader <- lookup_default(60L)
  broader$scope <- 'project'
  write_parameter_rules(
    root,
    list(lookup_limit = lookup_default(), project = broader)
  )
  candidates <- query_defaults(specmill::inspect_parameters(root))
  shadowed <- subset(candidates, rule_id == 'project' & service == 'lookup')
  expect_identical(shadowed$status, rep('shadowed', 3L))
  expect_identical(shadowed$previous, rep(list(25L), 3L))
  expect_identical(shadowed$previous, shadowed$effective)
  write_parameter_rules(root, list(lookup_limit = lookup_rule()))
  plan <- parameter_generate(root, 'plan')
  changes <- query_defaults(plan)
  expect_identical(changes$previous, rep(list(25L), 3L))
  expect_identical(changes$effective, rep(list(10L), 3L))
  expect_true(all(changes$effective_source == 'schema'))
  expect_true(all(changes$status == 'removed'))
  expect_identical(
    plan$parameter_rules,
    specmill::inspect_client(root)$parameter_rules
  )
  expect_identical(
    plan$parameter_rules,
    specmill::inspect_parameters(root)$parameter_rules
  )
  parameter_generate(root, 'apply')
  expect_identical(formals(parameter_client_env(root)$lookupPairs)$limit, 10L)
  expect_equal(nrow(query_defaults(parameter_generate(root, 'check'))), 0L)
})

test_that('tighter constraints reject inherited values and identify the rule before any writes', {
  root <- withr::local_tempdir()
  parameter_client(root)
  write_parameter_rules(root, list(lookup_limit = lookup_default()))
  parameter_generate(root, 'apply')
  parameter_schema_edit(root, function(doc) {
    row <- doc$paths[['/lookup/pair']]$get
    row$parameters[[4L]]$maximum <- 10L
    doc$paths[['/lookup/pair']]$get <- row
    doc
  })
  hashes <- parameter_hashes(root)
  report <- specmill::inspect_parameters(root)
  entry <- subset(query_defaults(report), wrapper == 'lookupPairs')
  expect_identical(entry$status, 'invalid')
  expect_match(entry$reason, 'numeric bounds')
  expect_identical(entry$previous, list(25L))
  expect_identical(entry$effective, list(25L))
  expect_identical(entry$change, 'changed')
  row <- subset(lookup_limits(report), wrapper == 'lookupPairs')
  expect_identical(row$status, 'unsupported')
  expect_identical(row$default_source, entry$source)
  expect_match(row$default_problem, 'lookup_limit')
  expect_equal(sum(query_defaults(report)$status == 'inherited'), 2L)
  plan <- parameter_generate(root, 'plan')
  expect_identical(plan$parameter_rules, report$parameter_rules)
  expect_identical(
    specmill::inspect_client(root)$parameter_rules,
    report$parameter_rules
  )
  expect_length(plan$diagnostics, 1L)
  d <- plan$diagnostics[[1L]]
  expect_identical(d$id, 'lookup GET /lookup/pair')
  expect_identical(d$default_origin, 'catalogue')
  expect_identical(d$code, 'parameter_default_schema')
  expect_identical(
    d$configuration_setting,
    'apis/parameters.yml#/rules/lookup_limit/default'
  )
  expect_match(d$reason, 'lookup_limit')
  expect_match(d$guidance, 'lookup_limit')
  expect_false('lookupPairs' %in% names(plan$operations))
  expect_warning(
    expect_error(
      parameter_generate(root, 'check'),
      'GET /lookup/pair.*lookup_limit'
    ),
    'Schema changed'
  )
  expect_identical(parameter_hashes(root), hashes)
  expect_error(
    parameter_generate(root, 'apply'),
    'GET /lookup/pair.*lookup_limit'
  )
  expect_identical(parameter_hashes(root), hashes)
  grouped <- Filter(function(x) x$file == 'R/lookup.R', plan$files)
  expect_identical(grouped[[1L]]$action, 'protected')
  expect_match(grouped[[1L]]$reason, 'lookupPairs')
  file <- parameter_policy_file(root)
  cfg <- read_parameter_policy(file)
  cfg$operations[['GET /lookup/pair']] <- list(
    parameters = list('query limit' = list(default = 9L))
  )
  yaml::write_yaml(cfg, file)
  fixed <- parameter_generate(root, 'apply')
  expect_identical(
    subset(query_defaults(fixed), wrapper == 'lookupPairs')$status,
    'exception'
  )
  expect_length(fixed$diagnostics, 0L)
  client <- parameter_client_env(root)
  expect_identical(formals(client$lookupPairs)$limit, 9L)
  expect_identical(formals(client$lookupDescriptors)$limit, 25L)
  parameter_generate(root, 'check')
})

test_that('plans preserve a blocked operation under its last applied name', {
  root <- withr::local_tempdir()
  parameter_client(root)
  write_parameter_rules(root, list(lookup_limit = lookup_default()))
  parameter_generate(root, 'apply')
  file <- parameter_policy_file(root)
  cfg <- read_parameter_policy(file)
  route <- 'GET /lookup/term'
  cfg$operations[[route]] <- list(
    parameters = list('query limit' = list(default = '25'))
  )
  yaml::write_yaml(cfg, file)
  plan <- parameter_generate(root, 'plan')
  bad <- subset(query_defaults(plan), wrapper == 'lookupTerms')
  expect_identical(bad$status, 'invalid')
  expect_true(bad$blocked)
  expect_match(bad$effective_source, '/operations/GET ~1lookup~1term/')
  expect_identical(
    plan$parameter_rules,
    specmill::inspect_parameters(root)$parameter_rules
  )
  cfg$names[[route]] <- 'fetchTerms'
  yaml::write_yaml(cfg, file)
  before <- parameter_hashes(root)
  plan <- parameter_generate(root, 'plan')
  renamed <- subset(query_defaults(plan), wrapper == 'fetchTerms')
  expect_true(renamed$blocked)
  group <- Filter(function(x) x$file == 'R/lookup.R', plan$files)
  expect_identical(group[[1L]]$action, 'protected')
  expect_match(group[[1L]]$reason, 'lookupTerms')
  expect_error(parameter_generate(root, 'apply'), 'GET /lookup/term.*limit')
  expect_identical(before, parameter_hashes(root))
})

test_that('a newly selected route inherits while a drifted string limit needs review', {
  root <- withr::local_tempdir()
  parameter_client(root)
  file <- parameter_policy_file(root)
  cfg <- read_parameter_policy(file)
  cfg$selection <- list(exclude = list('^/sparql$'))
  yaml::write_yaml(cfg, file)
  write_parameter_rules(root, list(lookup_limit = lookup_default()))
  parameter_generate(root, 'apply')
  parameter_schema_edit(root, function(doc) {
    clone <- doc$paths[['/lookup/descriptor']]
    clone$get$operationId <- 'lookupChemicals'
    doc$paths[['/lookup/chemical']] <- clone
    doc$paths[['/lookup/pair']]$get$parameters[[4L]] <-
      list(name = 'limit', `in` = 'query', type = 'string', default = 'All')
    doc
  })
  hashes <- parameter_hashes(root)
  plan <- parameter_generate(root, 'plan')
  report <- specmill::inspect_parameters(root)
  expect_identical(plan$parameter_rules, report$parameter_rules)
  q <- query_defaults(report)
  new <- subset(q, wrapper == 'lookupChemicals')
  expect_identical(new$change, 'new')
  expect_identical(new$status, 'inherited')
  expect_identical(new$effective, list(25L))
  old <- subset(q, wrapper == 'lookupPairs')
  expect_identical(old$status, 'incompatible')
  expect_identical(old$change, 'lost')
  expect_true(old$blocked)
  expect_match(old$reason, 'integer.*string')
  expect_identical(old$previous, list(25L))
  expect_identical(old$effective, list('All'))
  expect_identical(old$effective_source, 'schema')
  expect_match(paste(capture.output(print(plan)), collapse = '\n'), 'blocked')
  expect_identical(
    subset(lookup_limits(report), wrapper == 'lookupPairs')$default,
    list('All')
  )
  expect_error(
    parameter_generate(root, 'apply'),
    'GET /lookup/pair.*lookup_limit'
  )
  expect_identical(parameter_hashes(root), hashes)
  write_parameter_rules(root, list(replacement = lookup_default(30L)))
  renamed <- query_defaults(parameter_generate(root, 'plan'))
  lost <- subset(renamed, wrapper == 'lookupPairs' & rule_id == 'replacement')
  expect_identical(lost$previous, list(25L))
  expect_identical(lost$effective, list('All'))
  expect_true(lost$blocked)
  expect_error(
    parameter_generate(root, 'apply'),
    'GET /lookup/pair.*replacement'
  )
  write_parameter_rules(root, list(lookup_limit = lookup_default()))
  cfg$operations[['GET /lookup/pair']] <- list(
    parameters = list('query limit' = list(default = 'All'))
  )
  yaml::write_yaml(cfg, file)
  fixed <- parameter_generate(root, 'apply')
  expect_false(any(query_defaults(fixed)$blocked))
  client <- parameter_client_env(root)
  expect_identical(formals(client$lookupChemicals)$limit, 25L)
  expect_identical(formals(client$lookupPairs)$limit, 'All')
  withr::local_options(list(mesh.dry_run = TRUE))
  expect_match(client$lookupChemicals(label = 'C')$url, 'limit=25$')
  expect_match(
    client$lookupPairs(label = 'C', descriptor = 'D')$url,
    'limit=All$'
  )
  parameter_generate(root, 'check')
})

test_that('required fields, environment bindings, excluded inputs and other locations keep their meaning', {
  root <- withr::local_tempdir()
  descriptor_client(root)
  parameter_schema_edit(root, function(doc) {
    get <- doc$paths[['/api/descriptors']]$get
    get$parameters <- c(
      get$parameters,
      list(
        list(
          name = 'timeout',
          `in` = 'header',
          schema = list(type = 'integer', default = 12L)
        ),
        list(name = 'handle', `in` = 'query', schema = list(type = 'string')),
        list(name = 'discard', `in` = 'query', schema = list(type = 'integer'))
      )
    )
    doc$paths[['/api/descriptors']]$get <- get
    doc
  })
  descriptor_policy(
    root,
    list(
      'GET /api/descriptors' = list(
        parameters = list(
          'query handle' = list(env = 'DESCRIPTORS_CREDS'),
          'query format' = list(required = TRUE),
          'query discard' = list(exclude = TRUE)
        )
      )
    )
  )
  withr::local_envvar(c(DESCRIPTORS_CREDS = 'environment-secret-canary'))
  rule <- function(names, type, value) {
    list(
      scope = 'project',
      location = 'query',
      names = as.list(names),
      type = type,
      default = value
    )
  }
  rules <- list(
    strings = rule(c('type', 'format'), 'string', 'rdkit'),
    environment = rule('handle', 'string', 'shared-secret-canary'),
    time = rule(c('timeout', 'discard'), 'integer', 10L)
  )
  write_parameter_rules(root, rules)
  report <- specmill::inspect_parameters(root)
  q <- query_defaults(report)
  expect_equal(nrow(q), 5L)
  expect_identical(subset(q, name == 'type')$status, 'incompatible')
  expect_identical(subset(q, name == 'format')$status, 'exception')
  expect_identical(subset(q, name == 'discard')$status, 'exception')
  expect_identical(subset(q, name == 'handle')$status, 'exception')
  expect_identical(subset(q, name == 'handle')$effective_state, 'environment')
  expect_identical(subset(q, name == 'timeout')$status, 'inherited')
  expect_true(all(
    subset(q, name %in% c('type', 'format'))$effective_state == 'required'
  ))
  expect_false(any(grepl('secret-canary', deparse(q))))
  expect_identical(subset(report$uses, location == 'header')$default, list(12L))
  expect_identical(
    subset(report$uses, location == 'body')$default_state,
    'required'
  )
  expect_identical(subset(report$uses, name == 'discard')$status, 'excluded')
  expect_identical(
    subset(report$uses, name == 'handle')$default_state,
    'environment'
  )
  expect_identical(subset(q, name == 'timeout')$previous_state, 'omitted')
  parameter_generate(root, 'apply')
  manifest <- readLines(file.path(root, '.specmill/manifest.json'))
  expect_false(any(grepl('secret-canary', manifest)))
  client <- parameter_client_env(root)
  args <- formals(client$descriptorsGet)
  expect_identical(args$type, quote(expr = ))
  expect_identical(args$format, quote(expr = ))
  expect_false('discard' %in% names(args))
  expect_true(grepl('DESCRIPTORS_CREDS', deparse(args$handle), fixed = TRUE))
  expect_identical(args[[subset(q, name == 'timeout')$public_name]], 10L)
  parameter_generate(root, 'check')
})

test_that('query defaults validate the original YAML shape, constraints and wire encoding', {
  root <- withr::local_tempdir()
  descriptor_client(root)
  parameter_schema_edit(root, function(doc) {
    doc$openapi <- '3.0.3'
    op <- doc$paths[['/api/descriptors']]$get
    op$parameters <- c(
      op$parameters,
      list(
        list(
          name = 'labels',
          `in` = 'query',
          style = 'spaceDelimited',
          explode = FALSE,
          schema = list(type = 'array', items = list(type = 'string'))
        ),
        list(
          name = 'ids',
          `in` = 'query',
          explode = TRUE,
          schema = list(
            type = 'array',
            items = list(type = 'integer', minimum = 1L, nullable = TRUE)
          )
        )
      )
    )
    doc$paths[['/api/descriptors']]$get <- op
    doc
  })
  rule <- function(name, type, value) {
    list(
      scope = 'project',
      location = 'query',
      names = list(name),
      type = type,
      default = value
    )
  }
  rules <- list(
    time = rule('timeout', 'integer', '25'),
    format = rule('format', 'string', 'PDF'),
    labels = c(
      rule('labels', 'array', list('two words', 'valid')),
      list(items = list(type = 'string'))
    ),
    ids = c(rule('ids', 'array', 1L), list(items = list(type = 'integer')))
  )
  write_parameter_rules(root, rules)
  before <- parameter_hashes(root)
  plan <- parameter_generate(root, 'plan')
  rows <- query_defaults(plan)
  expect_true(all(rows$status == 'invalid' & rows$blocked))
  expect_equal(length(plan$diagnostics), 4L)
  expect_identical(subset(rows, name == 'timeout')$effective, list('25'))
  expect_match(subset(rows, name == 'labels')$reason, 'delimiter')
  expect_match(subset(rows, name == 'format')$reason, 'enum')
  expect_match(subset(rows, name == 'ids')$reason, 'sequence')
  expect_identical(
    plan$parameter_rules,
    specmill::inspect_parameters(root)$parameter_rules
  )
  expect_error(parameter_generate(root, 'apply'), 'GET /api/descriptors.*rules')
  expect_identical(before, parameter_hashes(root))
  for (bad in list(list(), list(1L, '2'), list(0L), list(1L, NULL, 3L))) {
    rules$ids$default <- bad
    write_parameter_rules(root, rules['ids'])
    entry <- query_defaults(specmill::inspect_parameters(root))
    expect_identical(entry$status, 'invalid')
    expect_true(entry$blocked)
  }
  expect_match(entry$reason, 'null element')
  before <- parameter_hashes(root)
  expect_error(parameter_generate(root, 'apply'), 'GET /api/descriptors.*ids')
  expect_identical(parameter_hashes(root), before)
  rules$time$default <- 0L
  rules$format$default <- 'TSV'
  rules$labels$default <- list('C', 'N')
  rules$ids$default <- list(1L, 8L)
  write_parameter_rules(root, rules)
  ready <- parameter_generate(root, 'apply')
  expect_true(all(query_defaults(ready)$status == 'inherited'))
  env <- parameter_client_env(root)
  withr::local_options(list(chem.dry_run = TRUE))
  q <- env$descriptorsGet(smiles = 'CCO', type = 'rdkit')$url
  expect_match(q, 'labels=C%20N', fixed = TRUE)
  expect_match(q, 'ids=1&ids=8', fixed = TRUE)
  expect_match(q, 'timeout=0', fixed = TRUE)
  expect_match(q, 'format=TSV', fixed = TRUE)
  expect_false(grepl(
    'ids=',
    env$descriptorsGet(smiles = 'C', type = 'rdkit', ids = NULL)$url,
    fixed = TRUE
  ))
  expect_true(all(
    query_defaults(parameter_generate(root, 'check'))$change == 'unchanged'
  ))
})

test_that('an installed two-API client sends exact omitted, explicit and null queries offline', {
  root <- withr::local_tempdir()
  parameter_two_apis(root)
  rule <- lookup_default()
  rule$scope <- list(api = 'east', group = 'east_lookup')
  rule$example <- 5L
  label <- list(
    scope = rule$scope,
    location = 'query',
    names = list('label'),
    type = 'string',
    example = 'vitamin C'
  )
  write_parameter_rules(root, list(lookup_limit = rule, search_label = label))
  plan <- parameter_generate(root, 'plan')
  rows <- query_defaults(plan)
  expect_identical(rows$api, rep('east', 3L))
  expect_setequal(
    rows$wrapper,
    paste0('east_lookup', c('Descriptors', 'Pairs', 'Terms'))
  )
  parameter_generate(root, 'apply')
  hashes <- parameter_hashes(root)
  parameter_generate(root, 'apply')
  parameter_generate(root, 'check')
  expect_identical(parameter_hashes(root), hashes)
  url <- native_transport_listener()
  libs <- standalone_library(root)
  withr::defer(unlink(libs[[1L]], recursive = TRUE))
  sent <- callr::r(
    function(url) {
      stopifnot(!requireNamespace('specmill', quietly = TRUE))
      library(many)
      options(many.request = list(base_url = url), many.dry_run = TRUE)
      stopifnot(
        startsWith(east_lookupTerms('C')$url, url),
        startsWith(west_lookupTerms('C')$url, url)
      )
      options(many.dry_run = FALSE)
      list(
        defaults = c(
          formals(east_lookupDescriptors)$limit,
          formals(east_lookupTerms)$limit,
          formals(east_lookupPairs)$limit,
          formals(east_sparqlQuery)$limit,
          formals(west_lookupTerms)$limit
        ),
        wire = c(
          east_lookupDescriptors(label = 'vitamin C')$query,
          east_lookupPairs(label = 'vitamin C', descriptor = 'D000001')$query,
          east_lookupTerms(label = 'vitamin C')$query,
          east_lookupTerms(label = 'vitamin C', limit = 7L)$query,
          east_lookupTerms(label = 'vitamin C', limit = NULL)$query,
          east_sparqlQuery(query = 'ASK {}')$query,
          west_lookupTerms(label = 'vitamin C')$query
        )
      )
    },
    args = list(url),
    libpath = libs
  )
  expect_identical(sent$defaults, c(25L, 25L, 25L, 1000L, 10L))
  expect_identical(
    sent$wire,
    c(
      '?label=vitamin%20C&match=exact&year=current&limit=25',
      '?label=vitamin%20C&descriptor=D000001&match=exact&limit=25',
      '?label=vitamin%20C&match=exact&limit=25',
      '?label=vitamin%20C&match=exact&limit=7',
      '?label=vitamin%20C&match=exact',
      '?query=ASK%20%7B%7D&offset=0&limit=1000&inference=false',
      '?label=vitamin%20C&match=exact&limit=10'
    )
  )
})

test_that('a deferred lookup keeps its applied default and source until retry', {
  root <- withr::local_tempdir()
  parameter_client(root)
  write_parameter_rules(root, list(lookup_limit = lookup_default()))
  parameter_generate(root, 'apply')
  retained <- 'lookup GET /lookup/term'
  hold <- list(
    enroll = setNames(
      'Retain the last limit while reviewing the route',
      retained
    )
  )
  change <- function(deferrals) {
    specmill::generate_client(
      root,
      config = 'specmill.yml',
      mode = 'apply',
      deferrals = deferrals
    )
  }
  change(hold)
  write_parameter_rules(root, list(lookup_limit = lookup_default(NULL)))
  report <- specmill::inspect_parameters(root)
  old <- subset(lookup_limits(report), operation_id == retained)
  expect_identical(old$default, list(25L))
  expect_identical(
    old$default_source,
    'apis/parameters.yml#/rules/lookup_limit/default'
  )
  expect_identical(
    report$parameter_rules,
    parameter_generate(root, 'plan')$parameter_rules
  )
  expect_identical(
    subset(query_defaults(report), operation_id == retained)$status,
    'deferred'
  )
  parameter_generate(root, 'apply')
  client <- parameter_client_env(root)
  expect_identical(formals(client$lookupTerms)$limit, 25L)
  expect_true(is.null(formals(client$lookupPairs)$limit))
  change(list(clear = retained))
  expect_true(is.null(formals(parameter_client_env(root)$lookupTerms)$limit))
  parameter_generate(root, 'check')
})

test_that('a deferred local exception reports the value still on disk', {
  root <- withr::local_tempdir()
  parameter_client(root)
  write_parameter_rules(root, list(lookup_limit = lookup_default()))
  file <- parameter_policy_file(root)
  cfg <- read_parameter_policy(file)
  route <- 'GET /lookup/term'
  pin <- function(n) {
    cfg$operations[[route]] <- list(
      parameters = list('query limit' = list(default = n))
    )
    yaml::write_yaml(cfg, file)
  }
  pin(7L)
  parameter_generate(root, 'apply')
  specmill::generate_client(
    root,
    config = 'specmill.yml',
    mode = 'apply',
    deferrals = list(
      enroll = setNames('Keep the local limit', paste('lookup', route))
    )
  )
  pin(8L)
  review <- specmill::inspect_parameters(root)
  seen <- subset(query_defaults(review), wrapper == 'lookupTerms')
  use <- subset(lookup_limits(review), wrapper == 'lookupTerms')
  expect_identical(seen$status, 'deferred')
  expect_identical(seen$effective, list(7L))
  expect_identical(use$default, seen$effective)
  expect_identical(use$default_source, seen$effective_source)
  expect_identical(formals(parameter_client_env(root)$lookupTerms)$limit, 7L)
})

test_that('existing pagination starts and sizes remain explicit exceptions', {
  root <- withr::local_tempdir()
  parameter_client(root, companions = 'pagination')
  file <- parameter_policy_file(root, 'sparql')
  cfg <- read_parameter_policy(file)
  cfg$operations[['GET /sparql']] <- list(
    pagination = list(
      mode = 'offset',
      parameter = 'offset',
      start = 2L,
      size_parameter = 'limit',
      page_size = 12L
    )
  )
  yaml::write_yaml(cfg, file)
  rule <- lookup_default()
  rule$scope <- 'project'
  rule$names <- list('offset', 'limit')
  write_parameter_rules(root, list(paging = rule))
  review <- specmill::inspect_parameters(root)
  seen <- subset(query_defaults(review), service == 'sparql')
  expect_true(all(seen$status == 'exception'))
  expect_identical(seen$effective, list(12L, 2L))
  expect_true(all(grepl('/pagination/', seen$effective_source, fixed = TRUE)))
  expect_identical(
    subset(
      review$uses,
      service == 'sparql' & name %in% c('offset', 'limit')
    )$default,
    seen$effective
  )
  expect_identical(lookup_limits(review)$default, rep(list(25L), 3L))
  cfg$operations[['GET /sparql']]$pagination$start <- NULL
  yaml::write_yaml(cfg, file)
  updated <- parameter_generate(root, 'apply')
  inherited <- subset(query_defaults(updated), service == 'sparql')
  expect_identical(inherited$status, c('exception', 'inherited'))
  expect_identical(inherited$effective, list(12L, 25L))
  client <- parameter_client_env(root)
  expect_identical(formals(client$sparqlQuery)$limit, 12L)
  expect_identical(formals(client$sparqlQuery)$offset, 25L)
  parameter_generate(root, 'check')
  for (value in list(NULL, -1L)) {
    rule['default'] <- list(value)
    write_parameter_rules(root, list(paging = rule))
    before <- parameter_hashes(root)
    review <- specmill::inspect_parameters(root)
    plan <- parameter_generate(root, 'plan')
    expect_identical(plan$parameter_rules, review$parameter_rules)
    position <- subset(query_defaults(plan), name == 'offset')
    expect_identical(position$status, 'invalid')
    expect_true(position$blocked)
    expect_match(position$reason, 'pagination.start')
    expect_error(parameter_generate(root, 'apply'), 'GET /sparql.*paging')
    expect_identical(before, parameter_hashes(root))
  }
  write_parameter_rules(root, list(lookup_limit = lookup_rule()))
  review <- specmill::inspect_parameters(root)
  restored <- subset(query_defaults(review), service == 'sparql')
  expect_identical(restored$effective, list(12L, 0L))
  expect_identical(restored$previous, list(12L, 25L))
  expect_identical(
    review$parameter_rules,
    parameter_generate(root, 'plan')$parameter_rules
  )
  expect_identical(
    review$parameter_rules,
    specmill::inspect_client(root)$parameter_rules
  )
})

test_that('a blocked default can be planned without disturbing recorded scenarios', {
  root <- withr::local_tempdir()
  descriptor_client(root)
  tests <- list(shared = list(operation = 'GET /api/descriptors', example = 1L))
  descriptor_policy(root, scenarios = tests)
  rules <- descriptor_rules()
  rules$timeout <- list(
    scope = list(api = 'chem'),
    location = 'query',
    names = list('timeout'),
    type = 'integer',
    default = 15L
  )
  write_parameter_rules(root, rules)
  parameter_generate(root, 'apply')
  test <- file.path(root, 'tests/testthat/test-scenario-descriptors-shared.R')
  expect_true(file.exists(test))
  rules$timeout$default <- 'unsafe'
  write_parameter_rules(root, rules)
  before <- parameter_hashes(root)
  plan <- parameter_generate(root, 'plan')
  expect_identical(query_defaults(plan)$status, 'invalid')
  expect_identical(query_defaults(plan)$previous, list(15L))
  expect_true(query_defaults(plan)$blocked)
  expect_identical(parameter_hashes(root), before)
  expect_error(
    parameter_generate(root, 'apply'),
    'GET /api/descriptors.*timeout'
  )
  expect_identical(parameter_hashes(root), before)
})

test_that('retained functions and indirect mappings cannot inherit a wire default', {
  root <- withr::local_tempdir()
  descriptor_client(root, alias = TRUE)
  ops <- descriptor_mappings()['GET /api/descriptors']
  ops[[1L]]$inputs <- NULL
  ops[[1L]]$request$arguments$query$object$other <- list(
    from = list('params', 'timeout')
  )
  ops[['GET /api/lookup']] <- list(
    implementation = 'existing',
    inputs = list(timeout = list(type = 'integer', required = FALSE)),
    request = list(
      arguments = list(duration = list(from = list('params', 'timeout')))
    )
  )
  descriptor_policy(root, ops)
  rule <- list(
    names = list('timeout'),
    scope = 'project',
    location = 'query',
    type = 'integer',
    default = 7L
  )
  write_parameter_rules(root, list(timeout = rule))
  report <- specmill::inspect_parameters(root)
  matches <- query_defaults(report)
  expect_identical(nrow(matches), 2L)
  expect_true(all(matches$status == 'exception'))
  expect_match(
    subset(matches, wrapper == 'lookupDescriptors')$reason,
    '[Rr]etained'
  )
  expect_match(
    subset(matches, wrapper == 'descriptorsGet')$reason,
    '[Mm]apping'
  )
  expect_identical(
    subset(report$uses, name == 'timeout')$default_state,
    rep('omitted', 2L)
  )
  ops[[1L]]$request$arguments$query$object$other <- NULL
  ops[[1L]]$request$arguments$query$object$timeout <- list(
    from = list('params', 'timeout')
  )
  descriptor_policy(root, ops)
  after <- query_defaults(specmill::inspect_parameters(root))
  expect_identical(
    subset(after, wrapper == 'descriptorsGet')$effective,
    list(7L)
  )
  expect_identical(
    subset(after, wrapper == 'descriptorsGet')$status,
    'inherited'
  )
})

test_that('same-scope defaults win ties, narrower approvals override broader policy', {
  root <- withr::local_tempdir()
  dir.create(file.path(root, 'apis'))
  file.copy(
    test_path('fixtures', 'parameters', 'mesh.swagger.json'),
    file.path(root, 'mesh.json')
  )
  writeLines(
    c(
      'config_version: 1',
      'package: demo',
      'services: [apis/mesh.yml]',
      'helper: send',
      'defaults:',
      '  parameters:',
      '    query limit: {default: 6}'
    ),
    file.path(root, 'specmill.yml')
  )
  file <- parameter_policy_file(root, 'mesh')
  writeLines(
    c(
      'api: mesh',
      'schemas: {files: [mesh.json]}',
      'groups:',
      '  lookup:',
      '    selection: {include: [GET /lookup/descriptor, GET /lookup/term]}',
      '    operations:',
      '      GET /lookup/term: {parameters: {query limit: {default: null}}}'
    ),
    file
  )
  rules <- list(
    project = lookup_default(8L),
    api = lookup_default(12L),
    group = lookup_default(25L)
  )
  rules$project$scope <- 'project'
  rules$api$scope <- list(api = 'mesh')
  limits <- function(take) {
    write_parameter_rules(root, rules[seq_len(take)])
    lookup_limits(specmill::inspect_parameters(root))
  }
  expect_identical(limits(1L)$default, list(6L, NULL))
  expect_identical(limits(2L)$default, list(12L, NULL))
  cfg <- read_parameter_policy(file)
  cfg$defaults$parameters[['query limit']] <- list(default = 14L)
  yaml::write_yaml(cfg, file)
  expect_identical(limits(2L)$default, list(14L, NULL))
  expect_identical(limits(3L)$default, list(25L, NULL))
  cfg$groups$lookup$defaults$parameters[['query limit']] <- list(default = 16L)
  yaml::write_yaml(cfg, file)
  actual <- limits(3L)
  expect_identical(actual$default, list(16L, NULL))
  expect_match(
    actual$default_source[[1L]],
    '/groups/lookup/defaults/parameters/query limit/default',
    fixed = TRUE
  )
  expect_match(
    actual$default_source[[2L]],
    '/operations/GET ~1lookup~1term/parameters/query limit/default',
    fixed = TRUE
  )
  for (invalid in list(
    list(location = 'header'),
    list(location = 'path'),
    list(location = 'cookie'),
    list(required = TRUE)
  )) {
    rule <- lookup_default()
    rule[names(invalid)] <- invalid
    write_parameter_rules(root, list(wrong = rule))
    expect_error(specmill::inspect_parameters(root), 'rules/wrong/default')
  }
})
