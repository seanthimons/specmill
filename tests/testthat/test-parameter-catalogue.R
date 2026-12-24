test_that('approved lookup descriptions inherit by original field with operation exceptions', {
  root <- withr::local_tempdir()
  parameter_client(root)
  policy <- parameter_policy_file(root)
  settings <- read_parameter_policy(policy)
  settings$operations[['GET /lookup/pair']] <- list(
    parameters = list('query limit' = list(name = 'rows'))
  )
  settings$operations[['GET /lookup/term']] <- list(
    parameters = list('query limit' = list(description = 'Limit for terms.'))
  )
  yaml::write_yaml(settings, policy)
  original <- specmill::inspect_parameters(root)$uses
  rule <- lookup_rule()
  write_parameter_rules(root, list(lookup_limit = rule))
  before <- parameter_hashes(root)
  result <- specmill::inspect_parameters(root)
  expect_identical(before, parameter_hashes(root))
  limits <- subset(result$uses, name == 'limit')
  inherited <- subset(
    limits,
    wrapper %in% c('lookupDescriptors', 'lookupPairs')
  )
  expect_identical(nrow(inherited), 2L)
  expect_true(all(inherited$description == rule$description))
  expect_true(all(
    inherited$description_source ==
      'apis/parameters.yml#/rules/lookup_limit/description'
  ))
  expect_identical(
    subset(inherited, wrapper == 'lookupPairs')$public_name,
    'rows'
  )
  expect_identical(
    subset(limits, wrapper == 'lookupTerms')$description,
    'Limit for terms.'
  )
  expect_identical(
    subset(limits, service == 'sparql')$description,
    subset(original, wrapper == 'sparqlQuery' & name == 'limit')$description
  )
  changes <- result$parameter_rules
  expect_setequal(changes$status, c('inherited', 'exception'))
  expect_true(all(changes$rule_id == 'lookup_limit'))
  expect_true(all(changes$change == 'new'))
  expect_setequal(changes$use_id, subset(limits, service == 'lookup')$use_id)
  expect_match(
    subset(changes, status == 'exception')$effective_source,
    'GET ~1lookup~1term/parameters/query limit/description',
    fixed = TRUE
  )
  expect_identical(result, specmill::inspect_parameters(root))
})

test_that('a description edit updates help and rule history without changing request behavior', {
  root <- withr::local_tempdir()
  parameter_client(root)
  parameter_generate(root, 'apply')
  withr::local_options(list(
    mesh.dry_run = TRUE,
    mesh.request = list(base_url = 'http://127.0.0.1:1/offline')
  ))
  inspect <- function() {
    client <- parameter_client_env(root)
    call <- function(f, ...) {
      request <- f(...)
      expect_s3_class(request, 'httr2_request')
      list(
        formals = formals(f),
        method = request$method,
        url = request$url,
        body = request$body
      )
    }
    list(
      call(client$lookupDescriptors, label = 'vitamin C'),
      call(
        client$lookupPairs,
        label = 'vitamin C',
        descriptor = 'D000001',
        limit = 8L
      ),
      call(client$lookupTerms, label = 'vitamin C'),
      call(client$sparqlQuery, query = 'ASK {}')
    )
  }
  original <- inspect()
  file <- function(path) file.path(root, path)
  helper <- list.files(file('R'), pattern = 'request[.]R$', full.names = TRUE)
  expect_true(length(helper) > 0L)
  protected <- c(
    helper,
    file('schema/openapi.json'),
    file('man/sparqlQuery.Rd')
  )
  unchanged <- tools::md5sum(protected)
  rule <- lookup_rule()
  write_parameter_rules(root, list(lookup_limit = rule))
  hashes <- parameter_hashes(root)
  plan <- parameter_generate(root, 'plan')
  expect_identical(parameter_hashes(root), hashes)
  expect_identical(
    plan$parameter_rules,
    specmill::inspect_parameters(root)$parameter_rules
  )
  expect_identical(
    plan$parameter_rules,
    specmill::inspect_client(root)$parameter_rules
  )
  expect_true(all(plan$parameter_rules$change == 'new'))
  expect_equal(nrow(plan$parameter_rules), 3L)
  expect_match(
    paste(capture.output(print(plan)), collapse = '\n'),
    'lookup_limit'
  )
  expect_error(parameter_generate(root, 'check'), 'stale')
  expect_identical(parameter_hashes(root), hashes)
  parameter_generate(root, 'apply')
  expect_identical(inspect(), original)
  expect_identical(tools::md5sum(protected), unchanged)
  for (name in c('lookupDescriptors', 'lookupPairs', 'lookupTerms')) {
    expect_true(any(grepl(
      rule$description,
      readLines(file(paste0('man/', name, '.Rd'))),
      fixed = TRUE
    )))
  }
  manifest <- jsonlite::read_json(file('.specmill/manifest.json'))
  expect_true('apis/parameters.yml' %in% names(manifest$inputs))
  expect_length(manifest$parameter_rules, 3L)
  hashes <- parameter_hashes(root)
  repeat_plan <- parameter_generate(root, 'apply')
  expect_identical(hashes, parameter_hashes(root))
  expect_identical(repeat_plan$parameter_rules$change, rep('unchanged', 3L))
  parameter_generate(root, 'check')
  rule$description <- 'Number of matching records to return.'
  write_parameter_rules(root, list(lookup_limit = rule))
  edited <- parameter_generate(root, 'plan')$parameter_rules
  expect_identical(edited$change, rep('changed', 3L))
  expect_identical(edited$previous[[1L]], lookup_rule()$description)
  expect_identical(edited$effective[[1L]], rule$description)
  expect_identical(tools::md5sum(protected), unchanged)
})

test_that('a refreshed schema shows new, removed, incompatible and unmatched uses without policy edits', {
  root <- withr::local_tempdir()
  parameter_client(root)
  file <- parameter_policy_file(root)
  settings <- read_parameter_policy(file)
  settings$selection <- list(exclude = list('^/sparql$'))
  settings$names[['GET /lookup/term']] <- NULL
  yaml::write_yaml(settings, file)
  rule <- lookup_rule()
  unused <- lookup_rule('An unused policy.')
  unused$names <- list('missing')
  write_parameter_rules(root, list(lookup_limit = rule, unused = unused))
  parameter_generate(root, 'apply')
  parameter_schema_edit(root, function(doc) {
    routes <- doc$paths
    new <- routes[['/lookup/descriptor']]
    new$get$operationId <- 'lookupChemicals'
    routes[['/lookup/chemical']] <- new
    routes[['/lookup/term']] <- NULL
    pair <- routes[['/lookup/pair']]$get
    i <- match('limit', vapply(pair$parameters, `[[`, character(1), 'name'))
    pair$parameters[[i]] <- list(
      name = 'limit',
      `in` = 'query',
      type = 'string',
      default = 'All'
    )
    routes[['/lookup/pair']]$get <- pair
    doc$paths <- routes
    doc
  })
  before <- parameter_hashes(root)
  review <- specmill::inspect_parameters(root)
  changes <- review$parameter_rules
  expect_identical(subset(changes, rule_id == 'unused')$status, 'unmatched')
  expect_identical(subset(changes, wrapper == 'lookupTerms')$status, 'removed')
  expect_identical(subset(changes, wrapper == 'lookupTerms')$change, 'lost')
  expect_identical(subset(changes, wrapper == 'lookupChemicals')$change, 'new')
  expect_identical(
    subset(changes, wrapper == 'lookupPairs')$status,
    'incompatible'
  )
  expect_identical(subset(changes, wrapper == 'lookupPairs')$change, 'lost')
  expect_identical(
    subset(changes, wrapper == 'lookupDescriptors')$change,
    'unchanged'
  )
  expect_identical(
    subset(
      review$uses,
      wrapper == 'lookupChemicals' & name == 'limit'
    )$description,
    rule$description
  )
  expect_identical(
    subset(review$uses, wrapper == 'lookupPairs' & name == 'limit')$default[[
      1L
    ]],
    'All'
  )
  plan <- parameter_generate(root, 'plan')
  expect_true('lookupTerms' %in% plan$schema_changes[[1L]]$affected_functions)
  expect_warning(
    expect_error(parameter_generate(root, 'check'), 'Mixed file'),
    'Schema changed'
  )
  expect_identical(changes, plan$parameter_rules)
  grouped <- Filter(function(x) x$file == 'R/lookup.R', plan$files)
  expect_identical(grouped[[1L]]$action, 'protected')
  expect_match(grouped[[1L]]$reason, 'lookupTerms')
  expect_error(
    suppressWarnings(parameter_generate(root, 'apply')),
    'Mixed file'
  )
  expect_identical(before, parameter_hashes(root))
  cat('# User edit\n', file = file.path(root, 'R/lookup.R'), append = TRUE)
  edited <- parameter_hashes(root)
  expect_error(suppressWarnings(parameter_generate(root, 'plan')), 'Mixed file')
  expect_identical(edited, parameter_hashes(root))
})

test_that('project, API, group and local policy have explicit precedence without crossing API boundaries', {
  root <- withr::local_tempdir()
  parameter_two_apis(root)
  project <- lookup_rule('All services.')
  project$scope <- 'project'
  api <- lookup_rule('East only.')
  api$scope <- list(api = 'east')
  group <- lookup_rule('East lookup only.')
  group$scope <- list(api = 'east', group = 'east_lookup')
  write_parameter_rules(root, list(whole = project, api = api, group = group))
  file <- parameter_policy_file(root, 'east')
  policy <- read_parameter_policy(file)
  policy$groups$east_lookup$operations[['GET /lookup/pair']] <- list(
    docs = list(parameters = list(limit = 'Exception on pairs.'))
  )
  yaml::write_yaml(policy, file)
  before <- parameter_hashes(root)
  review <- specmill::inspect_parameters(root)
  limits <- subset(review$uses, name == 'limit')
  expect_true(all(
    subset(limits, api == 'west')$description == project$description
  ))
  expect_identical(
    subset(limits, wrapper == 'east_sparqlQuery')$description,
    api$description
  )
  expect_identical(
    subset(limits, wrapper == 'east_lookupTerms')$description,
    group$description
  )
  expect_identical(
    subset(limits, wrapper == 'east_lookupPairs')$description,
    'Exception on pairs.'
  )
  expect_true(all(
    subset(review$parameter_rules, rule_id == 'api')$api == 'east'
  ))
  expect_true(any(review$parameter_rules$status == 'shadowed'))
  expect_identical(before, parameter_hashes(root))
  policy$groups$east_lookup$operations[['GET /lookup/pair']] <- list(
    parameters = list('query limti' = list(description = 'A typo.'))
  )
  yaml::write_yaml(policy, file)
  expect_error(
    specmill::inspect_parameters(root),
    'Unknown parameter override.*query limti'
  )
})

test_that('ambiguous policy and malformed scopes fail before a write and identify the rule', {
  root <- withr::local_tempdir()
  parameter_client(root)
  rules <- list(z_rule = lookup_rule('Two.'), a_rule = lookup_rule('One.'))
  write_parameter_rules(root, rules)
  hashes <- parameter_hashes(root)
  why <- 'lookup.*query limit.*parameters.yml#/rules/a_rule/description.*parameters.yml#/rules/z_rule/description'
  expect_error(specmill::inspect_parameters(root), why)
  expect_error(parameter_generate(root, 'apply'), why)
  expect_identical(parameter_hashes(root), hashes)
  write_parameter_rules(root, rev(rules))
  expect_error(specmill::inspect_parameters(root), why)
  invalid <- list(
    list(scope = list(group = 'lookup')),
    list(names = list('limit', 'limit')),
    list(type = 'object'),
    list(type = 'array'),
    list(location = 'client'),
    list(required = 'sometimes'),
    list(description = '   '),
    list(misspelling = 'typo')
  )
  for (change in invalid) {
    rule <- lookup_rule()
    rule[names(change)] <- change
    write_parameter_rules(root, list(bad = rule))
    expect_error(
      specmill::inspect_parameters(root),
      'parameters.yml#/rules/bad'
    )
  }
  project <- file.path(root, 'specmill.yml')
  writeLines(
    sub(
      '^parameters_file:.*',
      'parameters_file: ../parameters.yml',
      readLines(project)
    ),
    project
  )
  expect_error(specmill::load_project(root), 'Unsafe project path')
})

test_that('only exact names, locations, requiredness and compatible array items inherit', {
  root <- withr::local_tempdir()
  schema <- withr::local_tempfile(fileext = '.yaml')
  writeLines(
    c(
      'openapi: 3.0.3',
      'info: {title: Arrays, version: "1"}',
      'paths:',
      '  /items:',
      '    get:',
      '      operationId: listItems',
      '      parameters:',
      '      - {in: query, name: ids, schema: {type: array, items: {type: integer}}}',
      '      - {in: header, name: ids, schema: {type: array, items: {type: integer}}}',
      '      - {in: query, name: IDS, schema: {type: array, items: {type: integer}}}',
      '      - {in: query, name: other, schema: {type: array, items: {type: string}}}',
      '      - {in: query, name: cases, required: true, schema: {type: array, items: {type: integer}}}',
      '      - {in: query, name: keys, schema: {type: array, items: {type: integer}}}',
      '      responses: {"200": {description: OK}}'
    ),
    schema
  )
  parameter_client(root, schema, 'items')
  rule <- list(
    scope = list(api = 'items'),
    names = list('ids', 'keys', 'other', 'cases'),
    location = 'query',
    type = 'array',
    items = list(type = 'integer'),
    required = FALSE,
    description = 'One or more record IDs.'
  )
  write_parameter_rules(root, list(record_ids = rule))
  result <- specmill::inspect_parameters(root)
  inherited <- subset(result$uses, description == 'One or more record IDs.')
  expect_identical(inherited$name, c('ids', 'keys'))
  expect_true(all(inherited$location == 'query'))
  expect_setequal(
    subset(result$parameter_rules, status == 'incompatible')$name,
    c('other', 'cases')
  )
  expect_identical(nrow(result$parameter_rules), 4L)
})

test_that('local defaults win ties while narrower rules outrank broader defaults', {
  root <- withr::local_tempdir()
  dir.create(file.path(root, 'apis'))
  file.copy(
    test_path('fixtures', 'parameters', 'mesh.swagger.json'),
    file.path(root, 'mesh.json')
  )
  writeLines(
    c(
      'config_version: 1',
      'package: example',
      'services: [apis/mesh.yml]',
      'helper: send',
      'defaults:',
      '  docs: {parameters: {limit: Project defaults.}}'
    ),
    file.path(root, 'specmill.yml')
  )
  file <- parameter_policy_file(root, 'mesh')
  writeLines(
    c(
      'api: mesh',
      'schemas: {files: [mesh.json]}',
      'defaults: {}',
      'groups:',
      '  lookup:',
      '    selection: {include: [GET /lookup/descriptor, GET /lookup/term]}',
      '    operations:',
      '      GET /lookup/term: {parameters: {query limit: {description: Term exception.}}}'
    ),
    file
  )
  project <- lookup_rule('Shared at project level.')
  project$scope <- 'project'
  api <- lookup_rule('Shared at API level.')
  api$scope <- list(api = 'mesh')
  group <- lookup_rule('Shared at group level.')
  read <- function() {
    uses <- specmill::inspect_parameters(root)$uses
    subset(uses, name == 'limit')
  }
  write_parameter_rules(root, list(global = project))
  expect_identical(
    read()$description,
    c('Project defaults.', 'Term exception.')
  )
  write_parameter_rules(root, list(global = project, api = api))
  expect_identical(read()$description, c(api$description, 'Term exception.'))
  service <- read_parameter_policy(file)
  service$defaults$parameters[['query limit']] <- list(
    description = 'API defaults.'
  )
  yaml::write_yaml(service, file)
  expect_identical(read()$description, c('API defaults.', 'Term exception.'))
  write_parameter_rules(root, list(global = project, api = api, scoped = group))
  expect_identical(read()$description, c(group$description, 'Term exception.'))
  service$groups$lookup$defaults$docs$parameters$limit <- 'Group defaults.'
  yaml::write_yaml(service, file)
  x <- read()
  expect_identical(x$description, c('Group defaults.', 'Term exception.'))
  expect_match(
    x$description_source[[1]],
    '/groups/lookup/defaults/docs/parameters/limit',
    fixed = TRUE
  )
  expect_match(
    x$description_source[[2]],
    '/operations/GET ~1lookup~1term/parameters/query limit/description',
    fixed = TRUE
  )
})

test_that('two rules cannot conflict when explicit operation descriptions settle every match', {
  root <- withr::local_tempdir()
  parameter_client(root)
  path <- parameter_policy_file(root)
  service <- read_parameter_policy(path)
  for (route in c('descriptor', 'pair', 'term')) {
    service$operations[[paste0('GET /lookup/', route)]] <- list(
      parameters = list('query limit' = list(description = 'Explicit wording.'))
    )
  }
  yaml::write_yaml(service, path)
  write_parameter_rules(
    root,
    list(second = lookup_rule('Second.'), first = lookup_rule('First.'))
  )
  before <- parameter_hashes(root)
  review <- specmill::inspect_parameters(root)
  expect_identical(review$parameter_rules$status, rep('exception', 6L))
  expect_identical(
    unlist(review$parameter_rules$effective),
    rep('Explicit wording.', 6L)
  )
  expect_identical(
    parameter_generate(root, 'plan')$parameter_rules,
    review$parameter_rules
  )
  expect_identical(before, parameter_hashes(root))
})

test_that('both ways of excluding an input are visible and invalid local docs are diagnosed', {
  root <- withr::local_tempdir()
  parameter_client(root)
  write_parameter_rules(root, list(lookup_limit = lookup_rule()))
  path <- parameter_policy_file(root)
  service <- read_parameter_policy(path)
  service$operations <- list(
    'GET /lookup/term' = list(exclude_parameters = list('limit')),
    'GET /lookup/descriptor' = list(
      parameters = list('query limit' = list(exclude = TRUE))
    )
  )
  yaml::write_yaml(service, path)
  report <- specmill::inspect_parameters(root)
  excluded <- subset(report$parameter_rules, status == 'exception')
  expect_setequal(excluded$wrapper, c('lookupDescriptors', 'lookupTerms'))
  expect_true(all(is.na(excluded$public_name)))
  expect_setequal(
    excluded$use_id,
    subset(report$uses, status == 'excluded')$use_id
  )
  expect_identical(
    parameter_generate(root, 'plan')$parameter_rules,
    report$parameter_rules
  )
  service$operations[['GET /lookup/pair']] <- list(
    docs = list(parameters = list(limti = 'Mistake.'))
  )
  yaml::write_yaml(service, path)
  expect_error(specmill::inspect_parameters(root), 'GET /lookup/pair.*limti')
  expect_error(parameter_generate(root, 'plan'), 'GET /lookup/pair.*limti')
  service$operations[['GET /lookup/pair']] <- list(
    docs = list(parameters = list(limit = 'Local text.'))
  )
  yaml::write_yaml(service, path)
  rule <- lookup_rule()
  rule$type <- 'string'
  write_parameter_rules(root, list(lookup_limit = rule))
  report <- specmill::inspect_parameters(root)
  pair <- subset(report$parameter_rules, wrapper == 'lookupPairs')
  expect_identical(pair$status, 'incompatible')
  expect_identical(pair$effective, list('Local text.'))
  expect_identical(
    pair$effective_source,
    subset(
      report$uses,
      name == 'limit' & wrapper == 'lookupPairs'
    )$description_source
  )
})

test_that('deferred wrappers keep their last applied rule and history until a reviewed retry', {
  root <- withr::local_tempdir()
  parameter_client(root)
  write_parameter_rules(root, list(lookup_limit = lookup_rule()))
  parameter_generate(root, 'apply')
  retained <- 'lookup GET /lookup/term'
  enroll <- list(enroll = setNames('Review this endpoint', retained))
  applied <- specmill::generate_client(
    root,
    config = 'specmill.yml',
    mode = 'apply',
    deferrals = enroll
  )
  expect_identical(
    subset(applied$parameter_rules, operation_id == retained)$status,
    'deferred'
  )
  prior <- jsonlite::read_json(file.path(
    root,
    '.specmill/manifest.json'
  ))$parameter_rules
  expect_length(prior, 3L)
  write_parameter_rules(root, list(lookup_limit = lookup_rule('Updated text.')))
  before <- parameter_hashes(root)
  review <- specmill::inspect_parameters(root)
  plan <- parameter_generate(root, 'plan')
  expect_identical(plan$parameter_rules, review$parameter_rules)
  expect_identical(
    specmill::inspect_client(root)$parameter_rules,
    review$parameter_rules
  )
  held <- subset(review$parameter_rules, operation_id == retained)
  expect_identical(held$status, 'deferred')
  expect_identical(held$change, 'unchanged')
  expect_identical(held$effective, list(lookup_rule()$description))
  expect_identical(
    subset(review$uses, operation_id == retained & name == 'limit')$description,
    lookup_rule()$description
  )
  expect_identical(
    subset(review$parameter_rules, operation_id != retained)$change,
    rep('changed', 2L)
  )
  expect_identical(before, parameter_hashes(root))
  cleared <- specmill::generate_client(
    root,
    config = 'specmill.yml',
    mode = 'plan',
    deferrals = list(clear = retained)
  )
  expect_identical(
    subset(cleared$parameter_rules, operation_id == retained)$change,
    'changed'
  )
  expect_identical(before, parameter_hashes(root))

  # The schema no longer has this route. Its old deferral must not turn a
  # lost match into a claim that the current schema still contains it.
  file <- parameter_policy_file(root)
  policy <- read_parameter_policy(file)
  policy$selection$include <- setdiff(
    policy$selection$include,
    'GET /lookup/term'
  )
  policy$names[['GET /lookup/term']] <- NULL
  yaml::write_yaml(policy, file)
  parameter_schema_edit(root, function(doc) {
    doc$paths[['/lookup/term']] <- NULL
    doc
  })
  before <- parameter_hashes(root)
  removed <- parameter_generate(root, 'plan')$parameter_rules
  expect_identical(subset(removed, operation_id == retained)$status, 'removed')
  expect_identical(removed, specmill::inspect_parameters(root)$parameter_rules)
  expect_identical(removed, specmill::inspect_client(root)$parameter_rules)
  expect_identical(before, parameter_hashes(root))
})

test_that('a new catalogue cannot enroll a previously deferred wrapper', {
  root <- withr::local_tempdir()
  parameter_client(root)
  parameter_generate(root, 'apply')
  retained <- 'lookup GET /lookup/term'
  original <- subset(
    specmill::inspect_parameters(root)$uses,
    operation_id == retained & name == 'limit'
  )$description
  specmill::generate_client(
    root,
    config = 'specmill.yml',
    mode = 'apply',
    deferrals = list(enroll = setNames('Hold this revision', retained))
  )
  write_parameter_rules(root, list(lookup_limit = lookup_rule()))
  before <- parameter_hashes(root)
  plan <- parameter_generate(root, 'plan')
  review <- specmill::inspect_parameters(root)
  expect_equal(nrow(plan$parameter_rules), 2L)
  expect_false(retained %in% plan$parameter_rules$operation_id)
  expect_identical(review$parameter_rules, plan$parameter_rules)
  expect_identical(
    specmill::inspect_client(root)$parameter_rules,
    plan$parameter_rules
  )
  expect_identical(
    subset(review$uses, operation_id == retained & name == 'limit')$description,
    original
  )
  retry <- specmill::generate_client(
    root,
    config = 'specmill.yml',
    mode = 'plan',
    deferrals = list(clear = retained)
  )
  expect_identical(
    subset(retry$parameter_rules, operation_id == retained)$change,
    'new'
  )
  expect_identical(before, parameter_hashes(root))
})
