lookup_policy <- function(root, value = 25L, pin = 7L) {
  file <- parameter_policy_file(root)
  cfg <- read_parameter_policy(file)
  cfg$selection <- list(exclude = list('^/sparql$'))
  cfg$operations[['GET /lookup/term']] <- list(
    parameters = list('query limit' = list(default = pin))
  )
  yaml::write_yaml(cfg, file)
  write_parameter_rules(root, list(lookup_limit = lookup_default(value)))
}

test_that('masked upstream values and bounds survive a pin and a second apply', {
  root <- withr::local_tempdir()
  parameter_client(root)
  lookup_policy(root)
  parameter_generate(root, 'apply')
  parameter_schema_edit(root, function(doc) {
    doc$paths[['/lookup/term']]$get$parameters[[3L]]$default <- 12L
    doc$paths[['/lookup/descriptor']]$get$parameters[[4L]]$default <- 15L
    doc$paths[['/lookup/descriptor']]$get$parameters[[4L]]$maximum <- 35L
    doc
  })
  before <- parameter_hashes(root)
  plan <- parameter_generate(root, 'plan')
  rows <- query_defaults(plan)
  expect_identical(
    plan$parameter_rules,
    specmill::inspect_parameters(root)$parameter_rules
  )
  expect_identical(
    plan$parameter_rules,
    specmill::inspect_client(root)$parameter_rules
  )
  expect_identical(rows, query_defaults(parameter_generate(root, 'plan')))
  expect_identical(parameter_hashes(root), before)
  expect_equal(nrow(rows), 3L)
  expect_identical(rows$change, c('changed', 'unchanged', 'changed'))
  expect_identical(rows$masked, c(TRUE, FALSE, TRUE))
  expect_identical(rows$impact, rep('unchanged', 3L))
  expect_identical(rows$previous_schema_default, rep(list(10L), 3L))
  expect_identical(rows$schema_default, list(15L, 10L, 12L))
  expect_identical(rows$previous_constraints[[1L]]$maximum, 50L)
  expect_identical(rows$constraints[[1L]]$maximum, 35L)
  expect_setequal(rows$causes[[1L]], c('schema default', 'constraints'))
  expect_identical(rows$causes[[3L]], 'schema default')
  expect_identical(rows$status, c('inherited', 'inherited', 'exception'))
  expect_identical(rows$previous, list(25L, 25L, 7L))
  expect_identical(rows$effective, rows$previous)
  expect_identical(rows$previous_source, rows$effective_source)
  expect_false(any(rows$blocked))
  printed <- paste(capture.output(print(plan)), collapse = '\n')
  expect_match(printed, 'masked.*10L.*12L')
  expect_match(printed, 'maximum.*50L.*35L')
  expect_warning(
    expect_error(parameter_generate(root, 'check'), 'stale'),
    'Schema changed'
  )
  expect_identical(parameter_hashes(root), before)
  parameter_generate(root, 'apply')
  clean <- parameter_hashes(root)
  again <- query_defaults(parameter_generate(root, 'apply'))
  expect_true(all(again$change == 'unchanged'))
  expect_false(any(again$masked))
  expect_true(all(lengths(again$causes) == 0L))
  parameter_generate(root, 'check')
  expect_identical(parameter_hashes(root), clean)
})

test_that('conflicting winners are visible together and never reach the client', {
  root <- withr::local_tempdir()
  parameter_client(root)
  lookup_policy(root)
  parameter_generate(root, 'apply')
  rules <- list(zero = lookup_default(NULL), first = lookup_default(25L))
  write_parameter_rules(root, rules)
  before <- parameter_hashes(root)
  plan <- parameter_generate(root, 'plan')
  rows <- query_defaults(plan)
  expect_identical(
    plan$parameter_rules,
    specmill::inspect_client(root)$parameter_rules
  )
  expect_identical(
    plan$parameter_rules,
    specmill::inspect_parameters(root)$parameter_rules
  )
  competing <- subset(rows, status == 'ambiguous')
  expect_identical(competing$rule_id, c('first', 'first', 'zero', 'zero'))
  expect_true(all(competing$blocked))
  expect_true(all(competing$impact == 'blocked'))
  expect_true(all(competing$effective_state == 'ambiguous'))
  expect_true(all(grepl('first/default.*zero/default', competing$reason)))
  expect_true(all(vapply(competing$effective, is.null, logical(1))))
  expect_identical(competing$previous, rep(list(25L), 4L))
  local <- subset(rows, wrapper == 'lookupTerms' & status != 'removed')
  expect_true(all(local$status == 'exception' & !local$blocked))
  expect_identical(local$effective, list(7L, 7L))
  for (mode in c('check', 'apply')) {
    expect_error(
      parameter_generate(root, mode),
      'GET /lookup/descriptor.*first/default.*zero/default'
    )
  }
  expect_identical(before, parameter_hashes(root))
  write_parameter_rules(root, rev(rules))
  expect_identical(
    plan$parameter_rules,
    parameter_generate(root, 'plan')$parameter_rules
  )
  rules$zero <- rules$first
  write_parameter_rules(root, rules)
  fixed <- query_defaults(parameter_generate(root, 'apply'))
  expect_false(any(fixed$blocked))
  expect_identical(
    subset(fixed, status == 'inherited')$rule_id,
    rep('first', 2L)
  )
  parameter_generate(root, 'check')
})

test_that('losing a query to another location or required input differs from a new incompatible use', {
  root <- withr::local_tempdir()
  parameter_client(root)
  lookup_policy(root)
  parameter_generate(root, 'apply')
  parameter_schema_edit(root, function(doc) {
    fresh <- doc$paths[['/lookup/descriptor']]
    fresh$get$operationId <- 'lookupUnrelated'
    fresh$get$parameters[[4L]] <- list(
      name = 'limit',
      `in` = 'query',
      type = 'string',
      default = 'All'
    )
    doc$paths[['/lookup/unrelated']] <- fresh
    doc$paths[['/lookup/descriptor']]$get$parameters[[4L]][['in']] <- 'header'
    doc$paths[['/lookup/pair']]$get$parameters[[4L]]$required <- TRUE
    doc$paths[['/lookup/pair']]$get$parameters[[4L]]$default <- NULL
    doc
  })
  before <- parameter_hashes(root)
  plan <- parameter_generate(root, 'plan')
  rows <- query_defaults(plan)
  expect_identical(
    plan$parameter_rules,
    specmill::inspect_parameters(root)$parameter_rules
  )
  expect_identical(
    plan$parameter_rules,
    specmill::inspect_client(root)$parameter_rules
  )
  expect_false('sparqlQuery' %in% rows$wrapper)
  moved <- subset(rows, wrapper == 'lookupDescriptors')
  expect_true(moved$blocked)
  expect_identical(moved$change, 'lost')
  expect_true('location' %in% moved$causes[[1L]])
  expect_match(moved$reason, 'query.*header')
  expect_identical(moved$previous, list(25L))
  expect_identical(moved$effective_state, 'unavailable')
  required <- subset(rows, wrapper == 'lookupPairs')
  expect_true(required$blocked)
  expect_true('requiredness' %in% required$causes[[1L]])
  expect_false(required$previous_required)
  expect_true(required$required)
  expect_identical(required$effective_state, 'required')
  new <- subset(rows, wrapper == 'lookupUnrelated')
  expect_false(new$blocked)
  expect_identical(new$change, 'incompatible')
  expect_identical(new$effective, list('All'))
  expect_error(
    parameter_generate(root, 'apply'),
    'GET /lookup/descriptor.*lookup_limit.*header'
  )
  expect_identical(before, parameter_hashes(root))
  expect_identical(formals(parameter_client_env(root)$lookupPairs)$limit, 25L)
  write_parameter_rules(root, list(replacement = lookup_default()))
  renamed <- subset(
    query_defaults(specmill::inspect_parameters(root)),
    wrapper == 'lookupDescriptors'
  )
  expect_true(renamed$blocked)
  expect_match(renamed$reason, 'replacement/default')
  write_parameter_rules(root, list(replacement = lookup_rule()))
  retired <- subset(
    query_defaults(specmill::inspect_parameters(root)),
    wrapper == 'lookupDescriptors'
  )
  expect_false(retired$blocked)
})

test_that('a MeSH refresh adds, retires, masks and narrows in one read-only plan', {
  root <- withr::local_tempdir()
  parameter_client(root)
  lookup_policy(root)
  file <- parameter_policy_file(root)
  cfg <- read_parameter_policy(file)
  # Keep one file per operation so the author can explicitly retire just one.
  cfg$defaults$file <- NULL
  cfg$names[['GET /lookup/descriptor']] <- NULL
  yaml::write_yaml(cfg, file)
  parameter_generate(root, 'apply')
  leftovers <- c(
    'R/local.R',
    'tests/testthat/fixtures/independent.yml',
    'tests/testthat/fixtures/cassettes/before.json'
  )
  dir.create(
    file.path(root, 'tests/testthat/fixtures/cassettes'),
    recursive = TRUE,
    showWarnings = FALSE
  )
  writeLines(
    "independent <- function() 'owned by the maintainer'",
    file.path(root, leftovers[[1L]])
  )
  writeLines('expected: {query: {limit: 25}}', file.path(root, leftovers[[2L]]))
  writeLines('{"body":{"count":25}}', file.path(root, leftovers[[3L]]))
  keep <- tools::md5sum(file.path(root, leftovers))
  parameter_schema_edit(root, function(doc) {
    fresh <- doc$paths[['/lookup/descriptor']]
    fresh$get$operationId <- 'lookupChemicals'
    doc$paths[['/lookup/chemical']] <- fresh
    doc$paths[['/lookup/descriptor']] <- NULL
    doc$paths[['/lookup/term']]$get$parameters[[3L]]$default <- 12L
    doc$paths[['/lookup/pair']]$get$parameters[[4L]]$maximum <- 10L
    doc
  })
  before <- parameter_hashes(root)
  plan <- parameter_generate(root, 'plan')
  expect_identical(
    plan$parameter_rules,
    specmill::inspect_parameters(root)$parameter_rules
  )
  expect_identical(
    plan$parameter_rules,
    specmill::inspect_client(root)$parameter_rules
  )
  rows <- query_defaults(plan)
  expect_equal(nrow(rows), 4L)
  added <- subset(rows, wrapper == 'lookupChemicals')
  expect_identical(added$change, 'new')
  expect_identical(added$impact, 'request')
  expect_identical(added$previous, list(10L))
  expect_identical(added$effective, list(25L))
  gone <- subset(rows, wrapper == 'lookupDescriptors')
  expect_identical(gone$change, 'lost')
  expect_identical(gone$impact, 'removed')
  expect_identical(gone$previous, list(25L))
  expect_true('route removed' %in% gone$causes[[1L]])
  expect_true(
    'lookupDescriptors' %in% plan$schema_changes[[1L]]$affected_functions
  )
  narrowed <- subset(rows, wrapper == 'lookupPairs')
  expect_identical(narrowed$impact, 'blocked')
  expect_identical(narrowed$constraints[[1L]]$maximum, 10L)
  expect_true('constraints' %in% narrowed$causes[[1L]])
  expect_true(subset(rows, wrapper == 'lookupTerms')$masked)
  expect_error(parameter_generate(root, 'apply'), 'lookup/pair.*lookup_limit')
  expect_identical(parameter_hashes(root), before)
  cfg$operations[['GET /lookup/pair']] <- list(
    parameters = list('query limit' = list(default = 9L))
  )
  yaml::write_yaml(cfg, file)
  before <- parameter_hashes(root)
  regenerate <- function(mode) {
    specmill::generate_client(
      root,
      config = 'specmill.yml',
      mode = mode,
      prune = 'lookup GET /lookup/descriptor'
    )
  }
  fixed <- query_defaults(regenerate('plan'))
  expect_false(any(fixed$blocked))
  exception <- subset(fixed, wrapper == 'lookupPairs')
  expect_identical(exception$status, 'exception')
  expect_identical(exception$impact, 'request')
  expect_identical(exception$previous, list(25L))
  expect_identical(exception$effective, list(9L))
  expect_true('local exception' %in% exception$causes[[1L]])
  expect_warning(expect_error(regenerate('check'), 'stale'), 'Schema changed')
  expect_identical(before, parameter_hashes(root))
  regenerate('apply')
  expect_identical(keep, tools::md5sum(file.path(root, leftovers)))
  stable <- parameter_hashes(root)
  again <- query_defaults(parameter_generate(root, 'apply'))
  expect_identical(again$change, rep('unchanged', 3L))
  parameter_generate(root, 'check')
  expect_identical(stable, parameter_hashes(root))
  url <- native_transport_listener()
  libs <- standalone_library(root)
  withr::defer(unlink(libs[[1L]], recursive = TRUE))
  sent <- callr::r(
    function(url) {
      stopifnot(!requireNamespace('specmill', quietly = TRUE))
      library(mesh)
      options(mesh.request = list(base_url = url), mesh.dry_run = TRUE)
      stopifnot(
        !'lookupDescriptors' %in% getNamespaceExports('mesh'),
        startsWith(lookupChemicals('C')$url, url)
      )
      options(mesh.dry_run = FALSE)
      c(
        lookupChemicals('vitamin C')$query,
        lookupPairs(label = 'C', descriptor = 'D000001')$query,
        lookupTerms('C')$query,
        lookupTerms('C', limit = NULL)$query,
        lookupPairs(label = 'C', descriptor = 'D000001', limit = 6L)$query,
        sparqlQuery(query = 'ASK {}')$query
      )
    },
    args = list(url),
    libpath = libs
  )
  expect_identical(
    sent,
    c(
      '?label=vitamin%20C&match=exact&year=current&limit=25',
      '?label=C&descriptor=D000001&match=exact&limit=9',
      '?label=C&match=exact&limit=7',
      '?label=C&match=exact',
      '?label=C&descriptor=D000001&match=exact&limit=6',
      '?query=ASK%20%7B%7D&offset=0&limit=1000&inference=false'
    )
  )
})

test_that('scope changes and local exceptions are independent of documentation edits', {
  root <- withr::local_tempdir()
  parameter_client(root)
  limit <- lookup_default()
  limit$scope <- list(api = 'mesh')
  limit$description <- 'First description.'
  limit$example <- 5L
  write_parameter_rules(root, list(lookup_limit = limit))
  parameter_generate(root, 'apply')
  limit$description <- 'Clarified description.'
  limit$example <- 6L
  write_parameter_rules(root, list(lookup_limit = limit))
  rows <- parameter_generate(root, 'plan')$parameter_rules
  expect_true(all(
    subset(rows, field == 'description')$impact == 'documentation'
  ))
  expect_true(all(subset(rows, field == 'example')$impact == 'example'))
  expect_true(all(subset(rows, field == 'default')$impact == 'unchanged'))
  limit$scope$group <- 'lookup'
  limit$default <- 20L
  write_parameter_rules(root, list(lookup_limit = limit))
  before <- parameter_hashes(root)
  plan <- parameter_generate(root, 'plan')
  expect_identical(
    plan$parameter_rules,
    specmill::inspect_parameters(root)$parameter_rules
  )
  rows <- query_defaults(plan)
  kept <- subset(rows, service == 'lookup')
  expect_true(all(kept$impact == 'request'))
  expect_setequal(kept$causes[[1L]], c('catalogue default', 'scope'))
  lost <- subset(rows, service == 'sparql')
  expect_identical(lost$change, 'lost')
  expect_identical(lost$previous_scope, 'mesh')
  expect_identical(lost$scope, 'mesh/lookup')
  expect_identical(lost$previous, list(25L))
  expect_identical(lost$effective, list(1000L))
  expect_identical(lost$effective_source, 'schema')
  expect_true('scope' %in% lost$causes[[1L]])
  expect_false(any(rows$blocked))
  expect_identical(parameter_hashes(root), before)
  parameter_generate(root, 'apply')
  limit$scope$group <- 'nonexistent'
  write_parameter_rules(root, list(lookup_limit = limit))
  rows <- parameter_generate(root, 'plan')$parameter_rules
  expect_setequal(
    subset(rows, status == 'unmatched')$field,
    c('default', 'description', 'example')
  )
  expect_identical(sum(rows$change == 'lost'), 9L)
})

test_that('moved groups preserve the prior use without following another API or an excluded route', {
  root <- withr::local_tempdir()
  parameter_client(root)
  write_parameter_rules(root, list(lookup_limit = lookup_default()))
  parameter_generate(root, 'apply')
  file <- parameter_policy_file(root)
  original <- cfg <- read_parameter_policy(file)
  cfg$id <- 'chemistry'
  yaml::write_yaml(cfg, file)
  before <- parameter_hashes(root)
  plan <- parameter_generate(root, 'plan')
  rows <- query_defaults(plan)
  expect_identical(
    plan$parameter_rules,
    specmill::inspect_client(root)$parameter_rules
  )
  expect_identical(
    plan$parameter_rules,
    specmill::inspect_parameters(root)$parameter_rules
  )
  expect_identical(rows$change, rep('lost', 3L))
  expect_true(all(vapply(rows$causes, function(x) 'scope' %in% x, logical(1))))
  expect_true(all(grepl('lookup.*chemistry', rows$reason)))
  expect_identical(rows$previous, rep(list(25L), 3L))
  expect_identical(rows$effective, rep(list(10L), 3L))
  expect_identical(rows$effective_source, rep('schema', 3L))
  expect_false(any(rows$blocked))
  expect_identical(before, parameter_hashes(root))
  next_rule <- lookup_default(30L)
  next_rule$scope$group <- 'chemistry'
  write_parameter_rules(root, list(lookup_limit = next_rule))
  switched <- query_defaults(specmill::inspect_parameters(root))
  current <- subset(switched, change == 'new')
  expect_identical(current$previous, rep(list(25L), 3L))
  expect_identical(current$effective, rep(list(30L), 3L))
  expect_identical(
    subset(switched, change == 'lost')$effective,
    rep(list(30L), 3L)
  )
  write_parameter_rules(root, list(lookup_limit = lookup_default()))
  original$selection$exclude <- list('^/lookup/descriptor$')
  yaml::write_yaml(original, file)
  excluded <- subset(
    query_defaults(specmill::inspect_parameters(root)),
    wrapper == 'lookupDescriptors'
  )
  expect_identical(excluded$change, 'lost')
  expect_true('excluded' %in% excluded$causes[[1L]])
  expect_false('route removed' %in% excluded$causes[[1L]])
})

test_that('each field can become unmatched while other fields of a rule apply', {
  root <- withr::local_tempdir()
  parameter_client(root)
  rule <- lookup_default()
  rule$description <- 'An input label.'
  rule$names <- list('label')
  rule$type <- 'string'
  rule$required <- NULL
  rule$default <- 'ignored'
  write_parameter_rules(root, list(label = rule))
  plan <- parameter_generate(root, 'plan')
  rows <- plan$parameter_rules
  expect_identical(subset(rows, status == 'unmatched')$field, 'default')
  expect_true(all(subset(rows, field == 'description')$status == 'inherited'))
  expect_true(all(query_defaults(plan)$status == 'incompatible'))
  expect_false(any(rows$blocked))
  expect_identical(rows, specmill::inspect_client(root)$parameter_rules)
  expect_identical(rows, specmill::inspect_parameters(root)$parameter_rules)
})

test_that('fixed requests and recorded responses stay independent of approved defaults', {
  root <- withr::local_tempdir()
  chemical_references(root)
  fixture <- file.path(root, 'tests/testthat/fixtures/fixed.yml')
  baseline <- read_parameter_policy(fixture)
  endpoint <- 'GET /chemicals/pinned'
  baseline[[endpoint]]$inputs <- setNames(list(), character())
  yaml::write_yaml(baseline, fixture)
  rule <- chemical_rule()
  rule$public_name <- NULL
  rule$default <- 'DTXSID0000001'
  write_parameter_rules(root, list(substance = rule))
  parameter_generate(root, 'apply')
  independent <- file.path(
    root,
    c(
      'tests/testthat/fixtures/fixed.yml',
      'tests/testthat/fixtures/testing.yml',
      'tests/testthat/test-contract-lookupPinned.R',
      'R/chemical_hooks.R'
    )
  )
  expect_true(all(file.exists(independent)))
  original <- tools::md5sum(independent)
  request <- function() {
    client <- parameter_client_env(root)
    client$api_request <- function(...) list(...)
    client$lookupPinned()$query
  }
  expected <- baseline[[endpoint]]$calls[[1L]]$arguments$query
  expect_identical(request(), expected)
  rule$default <- 'DTXSID0000002'
  write_parameter_rules(root, list(substance = rule))
  before <- parameter_hashes(root)
  changes <- query_defaults(parameter_generate(root, 'plan'))
  affected <- subset(changes, wrapper == 'lookupPinned')
  expect_identical(affected$impact, 'request')
  expect_identical(affected$causes, list('catalogue default'))
  expect_error(parameter_generate(root, 'check'), 'stale')
  expect_identical(parameter_hashes(root), before)
  parameter_generate(root, 'apply')
  expect_identical(request(), list(DTXSID = 'DTXSID0000002'))
  expect_false(identical(request(), expected))
  expect_identical(tools::md5sum(independent), original)
  expect_identical(
    read_parameter_policy(fixture)[[endpoint]]$calls,
    baseline[[endpoint]]$calls
  )
  parameter_generate(root, 'check')
})

test_that('unavailable prior declarations are never guessed from a pinned fallback', {
  root <- withr::local_tempdir()
  parameter_client(root)
  lookup_policy(root)
  parameter_generate(root, 'apply')
  manifest <- file.path(root, '.specmill/manifest.json')
  saved <- jsonlite::read_json(manifest)
  saved$parameter_rules <- lapply(saved$parameter_rules, function(x) {
    x$contract <- NULL
    x
  })
  jsonlite::write_json(
    saved,
    manifest,
    auto_unbox = TRUE,
    null = 'null',
    pretty = TRUE
  )
  rows <- query_defaults(parameter_generate(root, 'plan'))
  expect_identical(rows$change, rep('unchanged', 3L))
  expect_identical(rows$previous_schema_default, list(10L, 10L, NULL))
  expect_identical(
    rows$previous_schema_default_state,
    c('value', 'value', NA_character_)
  )
  expect_false(any(rows$masked))
  expect_true(all(rows$impact == 'unchanged'))
  parameter_generate(root, 'apply')
  current <- query_defaults(parameter_generate(root, 'check'))
  expect_identical(current$previous_schema_default, rep(list(10L), 3L))
})

test_that('a null fallback and omitted key can change source without changing a request', {
  root <- withr::local_tempdir()
  parameter_client(root)
  parameter_schema_edit(root, function(doc) {
    doc$paths[['/lookup/pair']]$get$parameters[[4L]]$default <- NULL
    doc
  })
  write_parameter_rules(root, list(limit = lookup_default(NULL)))
  plan <- query_defaults(parameter_generate(root, 'plan'))
  pair <- subset(plan, wrapper == 'lookupPairs')
  expect_identical(pair$previous_state, 'omitted')
  expect_identical(pair$effective_state, 'null')
  expect_identical(pair$impact, 'unchanged')
  expect_identical(sum(plan$impact == 'request'), 2L)
  parameter_generate(root, 'apply')
  write_parameter_rules(root, list(limit = lookup_rule()))
  rows <- query_defaults(parameter_generate(root, 'plan'))
  expect_identical(subset(rows, wrapper == 'lookupPairs')$impact, 'unchanged')
  expect_identical(
    subset(rows, wrapper == 'lookupPairs')$effective_state,
    'omitted'
  )
  expect_identical(sum(rows$impact == 'request'), 2L)
})

query_drift_plan <- function(root) {
  before <- parameter_hashes(root)
  plan <- parameter_generate(root, 'plan')
  expect_identical(
    plan$parameter_rules,
    specmill::inspect_parameters(root)$parameter_rules
  )
  expect_identical(
    plan$parameter_rules,
    specmill::inspect_client(root)$parameter_rules
  )
  expect_identical(parameter_hashes(root), before)
  query_defaults(plan)
}

test_that('new matches compare with the wrapper applied before a simultaneous upstream edit', {
  root <- withr::local_tempdir()
  parameter_client(root)
  write_parameter_rules(root, list(lookup_limit = lookup_rule()))
  parameter_generate(root, 'apply')
  expect_identical(formals(parameter_client_env(root)$lookupPairs)$limit, 10L)
  parameter_schema_edit(root, function(doc) {
    doc$paths[['/lookup/pair']]$get$parameters[[4L]]$default <- 25L
    doc
  })
  write_parameter_rules(root, list(lookup_limit = lookup_default()))
  row <- subset(query_drift_plan(root), wrapper == 'lookupPairs')
  expect_identical(row$change, 'new')
  expect_identical(row$previous, list(10L))
  expect_identical(row$previous_source, 'schema')
  expect_identical(row$effective, list(25L))
  expect_identical(row$impact, 'request')
  expect_setequal(row$causes[[1L]], c('schema default', 'new match'))
  parameter_generate(root, 'apply')
  expect_identical(formals(parameter_client_env(root)$lookupPairs)$limit, 25L)
  parameter_generate(root, 'check')
})

test_that('serialization changes reflect the actual query for an inherited array', {
  root <- withr::local_tempdir()
  parameter_client(root)
  withr::local_options(list(
    mesh.dry_run = TRUE,
    mesh.request = list(base_url = 'http://127.0.0.1:1/mesh')
  ))
  url <- function() {
    parameter_client_env(root)$lookupPairs(
      label = 'C',
      descriptor = 'D000001'
    )$url
  }
  set_encoding <- function(format) {
    parameter_schema_edit(root, function(doc) {
      doc$paths[['/lookup/pair']]$get$parameters[[4L]] <- list(
        name = 'limit',
        `in` = 'query',
        type = 'array',
        items = list(type = 'integer'),
        collectionFormat = format
      )
      doc
    })
  }
  set_encoding('multi')
  rule <- lookup_default(list(4L, 5L))
  rule$type <- 'array'
  rule$items <- list(type = 'integer')
  write_parameter_rules(root, list(ids = rule))
  parameter_generate(root, 'apply')
  expect_match(url(), '&limit=4&limit=5$')
  set_encoding('csv')
  row <- subset(query_drift_plan(root), wrapper == 'lookupPairs')
  expect_identical(row$change, 'changed')
  expect_identical(row$previous, row$effective)
  expect_identical(row$causes[[1L]], 'serialization')
  expect_identical(row$impact, 'request')
  parameter_generate(root, 'apply')
  expect_match(url(), '&limit=4,5$')
  parameter_generate(root, 'check')
  rule$default <- list(4L)
  write_parameter_rules(root, list(ids = rule))
  parameter_generate(root, 'apply')
  first <- url()
  set_encoding('multi')
  row <- subset(query_drift_plan(root), wrapper == 'lookupPairs')
  expect_identical(row$causes[[1L]], 'serialization')
  expect_identical(row$impact, 'unchanged')
  parameter_generate(root, 'apply')
  expect_identical(url(), first)
})

test_that('retiring an approval exposes invalid fallback values as blocked', {
  root <- withr::local_tempdir()
  parameter_client(root)
  write_parameter_rules(root, list(lookup_limit = lookup_default()))
  parameter_generate(root, 'apply')
  write_parameter_rules(root, list(lookup_limit = lookup_rule()))
  parameter_schema_edit(root, function(doc) {
    doc$paths[['/lookup/pair']]$get$parameters[[4L]]$default <- 99L
    doc
  })
  before <- parameter_hashes(root)
  rows <- query_drift_plan(root)
  row <- subset(rows, wrapper == 'lookupPairs')
  expect_identical(row$previous, list(25L))
  expect_identical(row$effective, list(99L))
  expect_identical(row$change, 'lost')
  expect_true(row$blocked)
  expect_identical(row$impact, 'blocked')
  expect_match(row$reason, '99L.*bounds')
  expect_identical(row$constraints[[1L]]$maximum, 50L)
  expect_equal(sum(rows$blocked), 1L)
  expect_error(parameter_generate(root, 'apply'), 'GET /lookup/pair')
  expect_identical(before, parameter_hashes(root))
})

test_that('a conflicting initial offset reports both sources before pagination checks', {
  root <- withr::local_tempdir()
  parameter_client(root, companions = 'pagination')
  file <- parameter_policy_file(root, 'sparql')
  cfg <- read_parameter_policy(file)
  cfg$operations[['GET /sparql']] <- list(
    pagination = list(
      mode = 'offset',
      parameter = 'offset',
      size_parameter = 'limit',
      page_size = 12L
    )
  )
  yaml::write_yaml(cfg, file)
  parameter_schema_edit(root, function(doc) {
    doc$paths[['/sparql']]$get$parameters[[4L]]$default <- NULL
    doc
  })
  alpha <- lookup_default()
  alpha$scope <- list(api = 'mesh', group = 'sparql')
  alpha$names <- list('offset')
  beta <- alpha
  beta$default <- 2L
  write_parameter_rules(root, list(beta = beta, alpha = alpha))
  before <- parameter_hashes(root)
  rows <- query_drift_plan(root)
  expect_identical(rows$rule_id, c('alpha', 'beta'))
  expect_identical(rows$status, rep('ambiguous', 2L))
  expect_true(all(rows$blocked))
  expect_true(all(grepl('alpha/default.*beta/default', rows$reason)))
  expect_error(parameter_generate(root, 'apply'), 'alpha/default.*beta/default')
  expect_identical(before, parameter_hashes(root))
  write_parameter_rules(root, list(lookup_limit = lookup_rule()))
  expect_error(parameter_generate(root, 'plan'), 'pagination.start is required')
})

test_that('renaming the group and wrapper together preserves the original API and route', {
  root <- withr::local_tempdir()
  parameter_client(root)
  file <- parameter_policy_file(root)
  cfg <- read_parameter_policy(file)
  cfg$defaults$file <- NULL
  yaml::write_yaml(cfg, file)
  rule <- lookup_default()
  write_parameter_rules(root, list(lookup_limit = rule))
  parameter_generate(root, 'apply')
  rule$scope$group <- cfg$id <- 'chemistry'
  cfg$names[['GET /lookup/pair']] <- 'lookupPairAfterMove'
  yaml::write_yaml(cfg, file)
  write_parameter_rules(root, list(lookup_limit = rule))
  parameter_schema_edit(root, function(doc) {
    doc$paths[['/lookup/pair']]$get$parameters[[4L]] <- list(
      name = 'limit',
      `in` = 'query',
      type = 'string',
      default = 'All'
    )
    doc
  })
  before <- parameter_hashes(root)
  rows <- query_drift_plan(root)
  row <- subset(
    rows,
    wrapper == 'lookupPairAfterMove' & status == 'incompatible'
  )
  expect_identical(row$previous, list(25L))
  expect_true(row$blocked)
  expect_true(all(c('scope', 'type') %in% row$causes[[1L]]))
  expect_error(parameter_generate(root, 'apply'), 'GET /lookup/pair')
  expect_identical(before, parameter_hashes(root))
})

test_that('the first catalogue retains earlier defaults on identical routes in two APIs', {
  root <- withr::local_tempdir()
  parameter_two_apis(root)
  edit <- function(api, value) {
    file <- file.path(root, 'schema', paste0(api, '.json'))
    doc <- jsonlite::read_json(file)
    doc$paths[['/lookup/pair']]$get$parameters[[4L]]$default <- value
    jsonlite::write_json(doc, file, auto_unbox = TRUE, null = 'null')
  }
  edit('east', NULL)
  edit('west', 13L)
  before <- parameter_generate(root, 'apply')
  expect_equal(nrow(before$parameter_rules), 0L)
  edit('east', 25L)
  edit('west', 25L)
  rule <- lookup_default()
  rule$scope <- 'project'
  write_parameter_rules(root, list(shared = rule))
  rows <- subset(query_drift_plan(root), path == '/lookup/pair')
  expect_identical(rows$api, c('east', 'west'))
  expect_identical(rows$previous, list(NULL, 13L))
  expect_identical(rows$previous_state, c('omitted', 'value'))
  expect_identical(rows$previous_source, c('none', 'schema'))
  expect_true(all(rows$impact == 'request' & rows$change == 'new'))
  expect_identical(rows$effective, list(25L, 25L))
  parameter_generate(root, 'apply')
  expect_true(all(
    query_defaults(parameter_generate(root, 'check'))$change == 'unchanged'
  ))
})
