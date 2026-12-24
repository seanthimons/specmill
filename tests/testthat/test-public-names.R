test_that('public name preview distinguishes existing named calls and new wrappers', {
  root <- withr::local_tempdir()
  chemical_client(root)
  chemical_pin(root)
  initial <- parameter_generate(root, 'apply')
  expect_equal(nrow(initial$public_renames), 0L)
  rule <- chemical_rule()
  rule$description <- 'Identifier for a registered substance.'
  rule$default <- 'DTXSID0000001'
  write_parameter_rules(root, list(substance_id = rule))
  path <- parameter_policy_file(root, 'chemicals')
  cfg <- read_parameter_policy(path)
  cfg$selection <- list(exclude = list('^/unrelated$'))
  yaml::write_yaml(cfg, path)
  parameter_schema_edit(root, function(doc) {
    more <- doc$paths[['/chemicals/detail']]
    more$get$operationId <- 'lookupCurrent'
    doc$paths[['/chemicals/current']] <- more
    doc
  })
  before <- parameter_hashes(root)
  report <- specmill::inspect_parameters(root)
  plan <- parameter_generate(root, 'plan')
  names <- plan$public_renames
  expect_identical(names, report$public_renames)
  expect_identical(names, specmill::inspect_client(root)$public_renames)
  expect_identical(names, parameter_generate(root, 'plan')$public_renames)
  expect_equal(nrow(names), 5L)
  expect_setequal(plan$parameter_rules$field, c('default', 'description'))
  expect_true(all(names$rule_id == 'substance_id'))
  expect_true(all(
    names$source == 'apis/parameters.yml#/rules/substance_id/public_name'
  ))
  expect_true(all(names$location == 'query' & names$service == 'chemicals'))
  expect_identical(names$wire_name, names$name)
  expect_identical(
    names$use_id,
    paste(names$operation_id, names$location, names$name)
  )
  change <- subset(names, impact == 'breaking')
  expect_identical(change$wrapper, c('lookupDetail', 'lookupProperties'))
  expect_identical(change$wire_name, c('DTXSID', 'dtxs_id'))
  expect_identical(change$dependencies, list('help', 'help'))
  expect_identical(change$previous_name, change$wire_name)
  expect_identical(change$proposed_name, c('dtxsid', 'dtxsid'))
  expect_identical(change$previous_formals, list('DTXSID', 'dtxs_id'))
  expect_identical(change$proposed_formals, list('dtxsid', 'dtxsid'))
  expect_false(any(names$blocked))
  expect_match(
    change$migration[1L],
    'lookupDetail[(]DTXSID = value[)].*lookupDetail[(]dtxsid = value[)]'
  )
  current <- subset(names, wrapper == 'lookupCurrent')
  expect_identical(current$impact, 'new')
  expect_true(is.na(current$previous_name))
  expect_identical(current$proposed_name, 'dtxsid')
  same <- subset(names, wrapper == 'lookupAlias')
  expect_identical(same$impact, 'unchanged')
  pin <- subset(names, wrapper == 'lookupPinned')
  expect_identical(pin$status, 'exception')
  expect_identical(pin$previous_name, 'substance')
  expect_identical(pin$proposed_name, 'substance')
  expect_match(
    pin$effective_source,
    '/operations/GET ~1chemicals~1pinned/parameters/query DTXSID/name'
  )
  printed <- paste(capture.output(print(plan)), collapse = '\n')
  expect_match(printed, 'Public argument names')
  expect_match(printed, 'lookupDetail.*DTXSID.*dtxsid')
  expect_match(printed, 'breaking')
  expect_identical(parameter_hashes(root), before)
  expect_warning(
    expect_error(parameter_generate(root, 'check'), 'stale'),
    'Schema changed'
  )
  expect_identical(parameter_hashes(root), before)
  client <- parameter_client_env(root)
  expect_identical(names(formals(client$lookupDetail)), 'DTXSID')
  expect_false(exists('lookupCurrent', envir = client, inherits = FALSE))
  expect_identical(parameter_generate(root, 'apply')$public_renames, names)
  client <- parameter_client_env(root)
  expect_identical(names(formals(client$lookupDetail)), 'dtxsid')
  expect_identical(formals(client$lookupCurrent), formals(client$lookupDetail))
  parameter_generate(root, 'check')
})

test_that('unsafe public names do not disappear behind generated suffixes', {
  root <- withr::local_tempdir()
  d <- chemical_routes()
  param <- function(name, location = 'query', type = 'string') {
    list(
      name = name,
      `in` = location,
      required = location == 'path',
      schema = list(type = type)
    )
  }
  add <- function(id, name, extra = NULL) {
    op <- d$paths[['/chemicals/detail']]$get
    op$operationId <- id
    op$parameters <- list(param(name))
    if (length(extra)) {
      op$parameters <- c(op$parameters, list(extra))
    }
    op
  }
  d$paths <- list(
    '/duplicate' = list(get = add('twoQueries', 'DTXSID', param('dtxs_id'))),
    '/same' = list(
      get = add('twoLocations', 'DTXSID', param('DTXSID', 'header'))
    ),
    '/path/{dtxsid}' = list(
      get = add('byPath', 'DTXSID', param('dtxsid', 'path'))
    ),
    '/extra' = list(get = add('withExtra', 'DTXSID')),
    '/lookup' = list(
      get = add('withPages', 'control', param('page', type = 'integer'))
    ),
    '/submit' = list(post = add('withBody', 'payload'))
  )
  d$paths[['/submit']]$post$requestBody <- list(
    required = TRUE,
    content = list('application/json' = list(schema = list(type = 'string')))
  )
  chemical_client(root, d, companions = 'pagination')
  file <- parameter_policy_file(root, 'chemicals')
  policy <- read_parameter_policy(file)
  policy$operations[['GET /extra']] <- list(
    extra_parameters = list(dtxsid = list(type = 'character'))
  )
  policy$operations[['GET /lookup']] <- list(
    pagination = list(mode = 'page', parameter = 'page', start = 1L)
  )
  yaml::write_yaml(policy, file)
  parameter_generate(root, 'apply')
  rule <- function(name, to) {
    x <- chemical_rule(to)
    x$names <- list(name)
    x
  }
  rules <- list(
    substance_id = chemical_rule(),
    body = rule('payload', 'body'),
    page = rule('control', 'max_pages')
  )
  write_parameter_rules(root, rules)
  before <- parameter_hashes(root)
  plan <- parameter_generate(root, 'plan')
  rows <- plan$public_renames
  expect_identical(rows, specmill::inspect_parameters(root)$public_renames)
  expect_identical(rows, specmill::inspect_client(root)$public_renames)
  expect_equal(nrow(rows), 7L)
  blocked <- subset(rows, blocked)
  expect_equal(nrow(blocked), 6L)
  expect_true(all(blocked$status == 'collision'))
  expect_true(all(grepl('collision', blocked$reason, fixed = TRUE)))
  expect_setequal(
    blocked$wrapper,
    c('twoQueries', 'byPath', 'withExtra', 'withPages', 'withBody')
  )
  expect_identical(
    subset(blocked, wrapper == 'twoQueries')$proposed_formals[[1L]],
    c('dtxsid', 'dtxsid')
  )
  expect_match(subset(blocked, wrapper == 'withExtra')$reason, 'client')
  expect_match(subset(blocked, wrapper == 'withBody')$reason, 'body')
  expect_match(subset(blocked, wrapper == 'byPath')$reason, 'path')
  expect_match(subset(blocked, wrapper == 'withPages')$reason, 'max_pages')
  same <- subset(rows, wrapper == 'twoLocations')
  expect_identical(same$other_locations, list('header'))
  expect_identical(same$proposed_formals, list(c('dtxsid', 'DTXSID.1')))
  expect_false(same$blocked)
  expect_match(paste(capture.output(print(plan)), collapse = '\n'), 'collision')
  for (mode in c('apply', 'check')) {
    expect_error(parameter_generate(root, mode), 'public_name.*collision')
  }
  expect_identical(parameter_hashes(root), before)
})

test_that('invalid names and competing scoped proposals remain inspectable', {
  root <- withr::local_tempdir()
  chemical_client(root)
  chemical_pin(root)
  parameter_generate(root, 'apply')
  for (bad in c('1id', 'bad name', 'if', '...', '..1', '')) {
    write_parameter_rules(root, list(bad = chemical_rule(bad)))
    before <- parameter_hashes(root)
    rows <- specmill::inspect_parameters(root)$public_renames
    unsafe <- subset(rows, wrapper != 'lookupPinned')
    expect_true(all(unsafe$blocked))
    expect_true(all(unsafe$status == 'invalid'))
    expect_true(all(grepl('valid R argument', unsafe$reason, fixed = TRUE)))
    expect_identical(parameter_hashes(root), before)
  }
  rules <- list(second = chemical_rule('substance_id'), first = chemical_rule())
  write_parameter_rules(root, rules)
  plan <- parameter_generate(root, 'plan')
  rows <- plan$public_renames
  pins <- subset(rows, wrapper == 'lookupPinned')
  expect_true(all(pins$status == 'exception' & !pins$blocked))
  conflict <- subset(rows, wrapper != 'lookupPinned')
  expect_equal(nrow(conflict), 6L)
  expect_true(all(conflict$blocked & conflict$status == 'ambiguous'))
  expect_true(all(grepl(
    'first/public_name.*second/public_name',
    conflict$reason
  )))
  expect_true(all(is.na(conflict$proposed_name)))
  write_parameter_rules(root, rev(rules))
  before <- parameter_hashes(root)
  again <- parameter_generate(root, 'plan')
  expect_identical(again$public_renames, rows)
  expect_identical(
    again$public_renames,
    specmill::inspect_parameters(root)$public_renames
  )
  expect_identical(parameter_hashes(root), before)
})

test_that('preview lists dependent calls and flags client-owned and dynamic references', {
  root <- withr::local_tempdir()
  chemical_references(root)
  write_parameter_rules(root, list(substance_id = chemical_rule()))
  writeLines(
    "by_id <- function(id) lookupProperties(dtxs_id = id, all_pages = FALSE)",
    file.path(root, 'R/by_id.R')
  )
  writeLines(
    "test_that('example', { do.call(chem::lookupProperties, args) })",
    file.path(root, 'tests/testthat/test-manual.R')
  )
  before <- parameter_hashes(root)
  plan <- parameter_generate(root, 'plan')
  rows <- plan$public_renames
  expect_identical(rows, specmill::inspect_parameters(root)$public_renames)
  expect_identical(rows, specmill::inspect_client(root)$public_renames)
  expect_equal(nrow(rows), 4L)
  detail <- subset(rows, wrapper == 'lookupDetail')
  expect_true(all(
    c('examples', 'batching', 'hooks', 'scenarios') %in%
      detail$dependencies[[1L]]
  ))
  expect_true(detail$blocked)
  expect_match(detail$reason, 'check_id')
  expect_match(detail$reason, 'DTXSID')
  page <- subset(rows, wrapper == 'lookupProperties')
  expect_true(all(
    c('pagination', 'parameter_order', 'manual callers', 'tests') %in%
      page$dependencies[[1L]]
  ))
  expect_identical(
    page$previous_formals,
    list(c('page', 'dtxs_id', 'all_pages', 'max_pages'))
  )
  expect_identical(
    page$proposed_formals,
    list(c('page', 'dtxsid', 'all_pages', 'max_pages'))
  )
  expect_true(page$blocked)
  expect_match(page$reason, 'R/by_id.R', fixed = TRUE)
  expect_match(page$reason, 'tests/testthat/test-manual.R', fixed = TRUE)
  expect_match(page$reason, 'dynamic')
  request <- subset(rows, wrapper == 'lookupPinned')
  expect_true(all(
    c('request mapping', 'fixed contract') %in% request$dependencies[[1L]]
  ))
  expect_identical(request$bindings, list('query.DTXSID'))
  expect_identical(request$wire_name, 'DTXSID')
  expect_identical(request$wire_location, 'query')
  expect_false(request$blocked)
  text <- paste(capture.output(print(plan)), collapse = '\n')
  expect_match(text, 'request mapping')
  expect_match(text, 'fixed contract')
  expect_match(text, 'check_id')
  for (mode in c('apply', 'check')) {
    expect_error(
      parameter_generate(root, mode),
      'check_id.*DTXSID.*lookupDetail.*dtxsid'
    )
  }
  expect_identical(parameter_hashes(root), before)
})

test_that('the applied API, group and route identify a previous wrapper after a local rename', {
  root <- withr::local_tempdir()
  chemical_apis(root)
  parameter_generate(root, 'apply')
  path <- parameter_policy_file(root, 'east')
  policy <- read_parameter_policy(path)
  group <- policy$groups$east_chemicals
  group$names[['GET /chemicals/detail']] <- 'getEastDetail'
  group$operations[['GET /chemicals/pinned']] <- list(
    parameters = list('query DTXSID' = list(name = 'local_id'))
  )
  policy$groups$east_chemicals <- group
  yaml::write_yaml(policy, path)
  broad <- chemical_rule('chemical_id')
  broad$scope <- list(api = 'east')
  narrow <- chemical_rule()
  narrow$scope <- list(api = 'east', group = 'east_chemicals')
  write_parameter_rules(root, list(broad = broad, selected = narrow))
  before <- parameter_hashes(root)
  plan <- parameter_generate(root, 'plan')
  rows <- plan$public_renames
  expect_identical(rows, specmill::inspect_client(root)$public_renames)
  expect_identical(rows, specmill::inspect_parameters(root)$public_renames)
  expect_true(all(rows$api == 'east' & rows$service == 'east_chemicals'))
  expect_equal(nrow(rows), 8L)
  selected <- subset(rows, rule_id == 'selected')
  expect_equal(sum(rows$status == 'shadowed'), 3L)
  current <- subset(selected, wrapper == 'getEastDetail')
  expect_identical(current$previous_wrapper, 'east_lookupDetail')
  expect_identical(current$previous_name, 'DTXSID')
  expect_identical(current$impact, 'breaking')
  expect_match(
    current$migration,
    'east_lookupDetail.*DTXSID.*getEastDetail.*dtxsid'
  )
  pin <- subset(selected, wrapper == 'east_lookupPinned')
  expect_identical(pin$status, 'exception')
  expect_identical(pin$previous_name, 'DTXSID')
  expect_identical(pin$proposed_name, 'local_id')
  expect_identical(pin$impact, 'breaking')
  expect_false(any(rows$blocked))
  expect_identical(parameter_hashes(root), before)
})

test_that('dynamic and edited client sources are marked for individual review', {
  root <- withr::local_tempdir()
  chemical_references(root)
  write_parameter_rules(root, list(substance_id = chemical_rule()))
  hook <- file.path(root, 'R/chemical_hooks.R')
  writeLines(
    c(
      "check_id <- function(state) { key <- 'DTXSID'; state$params[[key]]; state }",
      'run_hook <- function(fn_name, hook_type, state) check_id(state)'
    ),
    hook
  )
  script <- file.path(root, 'tests/testthat/test-indirect.R')
  writeLines(
    c(
      "stop('must never execute a local test during preview')",
      "fn <- get('lookupProperties')",
      "fn(dtxs_id = 'DTXSID0000001')"
    ),
    script
  )
  before <- parameter_hashes(root)
  rows <- parameter_generate(root, 'plan')$public_renames
  detail <- subset(rows, wrapper == 'lookupDetail')
  expect_true(detail$blocked)
  expect_match(detail$reason, 'check_id.*dynamic')
  page <- subset(rows, wrapper == 'lookupProperties')
  expect_true(page$blocked)
  expect_match(page$reason, 'test-indirect.R.*dynamic')
  expect_identical(before, parameter_hashes(root))
  source <- file.path(root, 'R/chemicals.R')
  cat('\n# Client edit\n', file = source, append = TRUE)
  before <- parameter_hashes(root)
  rows <- specmill::inspect_parameters(root)$public_renames
  changed <- subset(rows, wrapper == 'lookupPinned')
  expect_true(changed$blocked)
  expect_match(changed$reason, 'R/chemicals.R.*edited')
  expect_identical(rows, parameter_generate(root, 'plan')$public_renames)
  expect_identical(before, parameter_hashes(root))
})

test_that('retained implementations and indirect bindings cannot be certified as simple renames', {
  root <- withr::local_tempdir()
  chemical_client(root)
  path <- parameter_policy_file(root, 'chemicals')
  policy <- read_parameter_policy(path)
  call <- function(route) {
    list(
      arguments = list(
        method = list(value = 'GET'),
        path = list(value = route),
        path_params = list(value = setNames(list(), character())),
        query = list(object = list(id = list(from = list('params', 'DTXSID')))),
        body = list(value = NULL)
      )
    )
  }
  policy$operations <- list(
    'GET /chemicals/detail' = list(request = call('/chemicals/detail')),
    'GET /chemicals/pinned' = list(
      implementation = 'existing',
      inputs = list(DTXSID = list(type = 'character', required = FALSE)),
      request = call('/chemicals/pinned')
    )
  )
  yaml::write_yaml(policy, path)
  writeLines(
    'lookupPinned <- function(DTXSID = NULL) DTXSID',
    file.path(root, 'R/pinned.R')
  )
  write_parameter_rules(root, list(shared = chemical_rule()))
  before <- parameter_hashes(root)
  report <- specmill::inspect_parameters(root)
  rows <- report$public_renames
  expect_identical(rows, specmill::inspect_client(root)$public_renames)
  unsafe <- subset(rows, wrapper %in% c('lookupDetail', 'lookupPinned'))
  expect_equal(nrow(unsafe), 2L)
  expect_true(all(unsafe$blocked))
  expect_true(all(unsafe$status == 'unsupported'))
  expect_match(subset(unsafe, wrapper == 'lookupDetail')$reason, 'mapping')
  expect_match(subset(unsafe, wrapper == 'lookupPinned')$reason, 'Retained')
  expect_identical(
    subset(unsafe, wrapper == 'lookupDetail')$bindings,
    list('query.id')
  )
  expect_identical(parameter_hashes(root), before)
})

test_that('partial named calls and nested string subscripts require review without executing code', {
  root <- withr::local_tempdir()
  chemical_references(root)
  write_parameter_rules(root, list(shared = chemical_rule()))
  writeLines(
    c(
      "check_id <- function(state) { state[['params']][['DTXSID']]; state }",
      'run_hook <- function(fn_name, hook_type, state) check_id(state)'
    ),
    file.path(root, 'R/chemical_hooks.R')
  )
  writeLines(
    "by_id <- function(id) chem::lookupProperties(dtxs_ = id, all_pages = FALSE)",
    file.path(root, 'R/by_id.R')
  )
  writeLines(
    "lookupPinned(DTXSID =",
    file.path(root, 'tests/testthat/test-broken.R')
  )
  before <- parameter_hashes(root)
  rows <- specmill::inspect_parameters(root)$public_renames
  expect_true(all(subset(rows, wrapper != 'lookupAlias')$blocked))
  expect_match(subset(rows, wrapper == 'lookupProperties')$reason, 'partial')
  expect_match(subset(rows, wrapper == 'lookupDetail')$reason, 'check_id')
  expect_match(
    subset(rows, wrapper == 'lookupPinned')$reason,
    'test-broken.R.*parse'
  )
  expect_identical(parameter_hashes(root), before)
})

test_that('unchanged, excluded, unmatched and incompatible names keep distinct decisions', {
  root <- withr::local_tempdir()
  chemical_client(root)
  path <- parameter_policy_file(root, 'chemicals')
  cfg <- read_parameter_policy(path)
  cfg$operations[['GET /chemicals/detail']] <- list(
    parameters = list('query DTXSID' = list(exclude = TRUE))
  )
  yaml::write_yaml(cfg, path)
  parameter_generate(root, 'apply')
  other <- chemical_rule('code')
  other$names <- list('unknown_id')
  shape <- chemical_rule('record_id')
  shape$type <- 'integer'
  shape$names <- list('dtxs_id')
  write_parameter_rules(
    root,
    list(shared = chemical_rule(), missing = other, different = shape)
  )
  before <- parameter_hashes(root)
  plan <- parameter_generate(root, 'plan')
  rows <- plan$public_renames
  expect_identical(rows, specmill::inspect_parameters(root)$public_renames)
  expect_identical(subset(rows, wrapper == 'lookupAlias')$impact, 'unchanged')
  excluded <- subset(rows, wrapper == 'lookupDetail')
  expect_identical(excluded$status, 'exception')
  expect_identical(excluded$impact, 'unavailable')
  expect_match(excluded$reason, 'Excluded input')
  expect_true(is.na(excluded$proposed_name))
  expect_identical(subset(rows, rule_id == 'missing')$status, 'unmatched')
  expect_identical(
    subset(rows, rule_id == 'different' & !is.na(wrapper))$status,
    'incompatible'
  )
  expect_false(any(rows$blocked))
  text <- paste(capture.output(print(plan)), collapse = '\n')
  expect_match(text, 'missing.*unmatched')
  expect_false(grepl('NA -> NA', text, fixed = TRUE))
  expect_identical(parameter_hashes(root), before)
})

test_that('a removed alias and a newly ambiguous prefix keep their old callers visible', {
  root <- withr::local_tempdir()
  doc <- chemical_routes()
  doc$paths[['/chemicals/detail']]$get$parameters[[2L]] <- list(
    name = 'dtxs_code',
    `in` = 'query',
    schema = list(type = 'string')
  )
  chemical_client(root, doc)
  chemical_pin(root)
  parameter_generate(root, 'apply')
  file <- parameter_policy_file(root, 'chemicals')
  cfg <- read_parameter_policy(file)
  cfg$operations <- NULL
  yaml::write_yaml(cfg, file)
  writeLines(
    c(
      'by_substance <- function(x) lookupPinned(substance = x)',
      'by_prefix <- function(x) lookupDetail(dtxs = x)'
    ),
    file.path(root, 'R/by_id.R')
  )
  write_parameter_rules(root, list(shared = chemical_rule()))
  before <- parameter_hashes(root)
  rows <- parameter_generate(root, 'plan')$public_renames
  pin <- subset(rows, wrapper == 'lookupPinned')
  expect_identical(pin$previous_name, 'substance')
  expect_match(pin$migration, 'substance = value.*dtxsid = value')
  expect_true(pin$blocked)
  expect_match(pin$reason, 'by_id.R.*substance')
  other <- subset(rows, wrapper == 'lookupDetail')
  expect_true(other$blocked)
  expect_match(other$reason, 'by_id.R.*partial')
  expect_identical(before, parameter_hashes(root))
})

test_that('private hook fields and missing subscripts remain visible in the plan', {
  root <- withr::local_tempdir()
  chemical_references(root)
  file <- parameter_policy_file(root, 'chemicals')
  cfg <- read_parameter_policy(file)
  cfg$operations[['GET /chemicals/detail']]$private_params <- list(
    dtxsid = NULL
  )
  yaml::write_yaml(cfg, file)
  hook <- file.path(root, 'R/chemical_hooks.R')
  writeLines(
    c(
      'check_id <- function(state) state',
      'run_hook <- function(fn_name, hook_type, state) check_id(state)'
    ),
    hook
  )
  write_parameter_rules(root, list(shared = chemical_rule()))
  plan <- parameter_generate(root, 'plan')
  detail <- subset(plan$public_renames, wrapper == 'lookupDetail')
  expect_true(detail$blocked)
  expect_identical(detail$status, 'collision')
  expect_match(detail$reason, 'private.*dtxsid')
  cfg$operations[['GET /chemicals/detail']]$private_params <- NULL
  yaml::write_yaml(cfg, file)
  writeLines(
    c(
      'check_id <- function(state) { state$params[]; state }',
      'run_hook <- function(fn_name, hook_type, state) check_id(state)'
    ),
    hook
  )
  before <- parameter_hashes(root)
  inspection <- specmill::inspect_parameters(root)
  detail <- subset(inspection$public_renames, wrapper == 'lookupDetail')
  expect_true(detail$blocked)
  expect_match(detail$reason, 'check_id.*dynamic')
  expect_identical(
    inspection$public_renames,
    parameter_generate(root, 'plan')$public_renames
  )
  expect_identical(
    inspection$public_renames,
    specmill::inspect_client(root)$public_renames
  )
  expect_identical(parameter_hashes(root), before)
})

test_that('existing callers in defaults, computed call heads and missing sources are reviewed', {
  root <- withr::local_tempdir()
  chemical_client(root)
  parameter_generate(root, 'apply')
  write_parameter_rules(root, list(shared = chemical_rule()))
  writeLines(
    c(
      "f <- function(x = lookupDetail(DTXSID = 'abc')) x",
      "g <- function(x) get('lookupProperties')(dtxs_id = x)"
    ),
    file.path(root, 'R/legacy.R')
  )
  before <- parameter_hashes(root)
  rows <- parameter_generate(root, 'plan')$public_renames
  expect_true(all(
    subset(rows, wrapper %in% c('lookupDetail', 'lookupProperties'))$blocked
  ))
  expect_match(
    subset(rows, wrapper == 'lookupDetail')$reason,
    'legacy.R.*named'
  )
  expect_match(
    subset(rows, wrapper == 'lookupProperties')$reason,
    'legacy.R.*dynamic'
  )
  expect_identical(before, parameter_hashes(root))
  source <- file.path(root, 'R/chemicals.R')
  expect_true(file.rename(source, file.path(root, 'chemicals.old')))
  before <- parameter_hashes(root)
  plan <- parameter_generate(root, 'plan')
  rows <- plan$public_renames
  expect_false(any(rows$impact == 'new'))
  expect_true(all(rows$blocked))
  expect_true(all(grepl('missing', rows$reason)))
  expect_match(subset(rows, wrapper == 'lookupDetail')$reason, 'legacy.R')
  expect_identical(rows, specmill::inspect_parameters(root)$public_renames)
  expect_identical(rows, specmill::inspect_client(root)$public_renames)
  expect_identical(before, parameter_hashes(root))
})

test_that('new wrappers can already have local callers written against the original spelling', {
  root <- withr::local_tempdir()
  chemical_client(root)
  writeLines(
    "helper <- function(x) lookupDetail(DTXSID = x)",
    file.path(root, 'R/helper.R')
  )
  write_parameter_rules(root, list(shared = chemical_rule()))
  before <- parameter_hashes(root)
  names <- specmill::inspect_parameters(root)$public_renames
  item <- subset(names, wrapper == 'lookupDetail')
  expect_identical(item$impact, 'new')
  expect_true(item$blocked)
  expect_match(item$reason, 'helper.R.*named')
  expect_true('manual callers' %in% item$dependencies[[1L]])
  expect_identical(names, parameter_generate(root, 'plan')$public_renames)
  expect_identical(parameter_hashes(root), before)
})
