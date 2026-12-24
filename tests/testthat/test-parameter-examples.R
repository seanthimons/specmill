test_that('reviewed examples follow the wrapper arguments without setting real defaults', {
  root <- withr::local_tempdir()
  descriptor_client(root, alias = TRUE)
  before <- specmill::inspect_parameters(root)
  rules <- descriptor_rules()
  rules$engine$description <- 'The descriptor engine.'
  write_parameter_rules(root, rules)
  hashes <- parameter_hashes(root)
  after <- specmill::inspect_parameters(root)
  plan <- parameter_generate(root, 'plan')
  expect_identical(parameter_hashes(root), hashes)
  expect_identical(plan$parameter_rules, after$parameter_rules)
  expect_identical(
    specmill::inspect_client(root)$parameter_rules,
    after$parameter_rules
  )
  examples <- subset(plan$parameter_rules, field == 'example')
  expect_equal(nrow(examples), 4L)
  expect_true(all(examples$status == 'inherited' & examples$change == 'new'))
  expect_setequal(examples$public_name, c('smiles', 'query', 'type'))
  expect_setequal(unlist(examples$effective), c('CCO', 'rdkit'))
  expect_equal(sum(plan$parameter_rules$field == 'description'), 2L)
  expect_identical(after$uses$default, before$uses$default)
  expect_identical(after$uses$default_state, before$uses$default_state)
  fields <- subset(after$uses, name %in% c('query', 'smiles', 'type'))
  expect_true(all(fields$has_example))
  expect_true(all(grepl(
    'parameters.yml#/rules/.*/example$',
    fields$reviewed_examples_source
  )))
  for (i in seq_len(nrow(fields))) {
    expect_identical(
      fields$example_evidence[[i]][[1L]]$evidence_source,
      fields$reviewed_examples_source[[i]]
    )
    expect_identical(
      names(fields$reviewed_examples[[i]][[1L]]),
      fields$public_name[[i]]
    )
  }
  expect_true(all(
    subset(fields, name == 'type')$description == 'The descriptor engine.'
  ))
  expect_false(any(
    subset(after$missing, field == 'example')$use_id %in% fields$use_id
  ))
  parameter_generate(root, 'apply')
  first <- descriptor_help(root, 'descriptorsGet')
  second <- descriptor_help(root, 'lookupDescriptors')
  expect_true(any(grepl('\\dontrun{', first, fixed = TRUE)))
  expect_true(any(grepl(
    'descriptorsGet(smiles = "CCO", type = "rdkit")',
    first,
    fixed = TRUE
  )))
  expect_true(any(grepl(
    'lookupDescriptors(query = "CCO", type = "rdkit")',
    second,
    fixed = TRUE
  )))
  expect_false(any(grepl('CCO', descriptor_help(root, 'descriptorsPost'))))
  stable <- parameter_hashes(root)
  again <- parameter_generate(root, 'apply')
  expect_true(all(again$parameter_rules$change == 'unchanged'))
  parameter_generate(root, 'check')
  expect_identical(parameter_hashes(root), stable)
})

test_that('reviewed calls keep their order and existing tests retain explicit inputs', {
  root <- withr::local_tempdir()
  descriptor_client(root, alias = TRUE)
  calls <- list(
    list(smiles = 'CC', type = 'padel'),
    list(type = 'mordred', smiles = 'C')
  )
  ops <- list(
    'GET /api/descriptors' = list(docs = list(examples = calls)),
    'GET /api/lookup' = list(
      parameters = list('query query' = list(name = 'structure'))
    )
  )
  tests <- list(
    old = list(operation = 'GET /api/descriptors', example = 2L),
    manual = list(
      operation = 'GET /api/lookup',
      inputs = list(structure = 'CN', type = 'padel')
    ),
    shared = list(operation = 'GET /api/lookup', example = 1L),
    bare = list(operation = 'GET /api/lookup')
  )
  descriptor_policy(root, ops, tests)
  write_parameter_rules(root, descriptor_rules())
  current <- specmill::inspect_parameters(root)
  old <- subset(current$parameter_rules, wrapper == 'descriptorsGet')
  expect_true(all(old$status == 'exception'))
  expect_true(all(grepl('docs.examples', old$reason, fixed = TRUE)))
  expect_true(all(grepl('/docs/examples$', old$effective_source)))
  declared <- specmill::inspect_client(root)$testing$descriptors$scenarios
  expect_identical(
    declared$old$input_values,
    list(smiles = 'C', type = 'mordred')
  )
  expect_identical(declared$manual$input_values, tests$manual$inputs)
  expect_identical(declared$manual$inputs, 'scenario')
  expect_identical(
    declared$shared$input_values,
    list(structure = 'CCO', type = 'rdkit')
  )
  expect_identical(declared$shared$inputs, 'docs_example')
  expect_identical(declared$shared$input_sources[['structure']], 'docs_example')
  expect_match(declared$bare$blocked, 'missing example')
  expect_message(parameter_generate(root, 'apply'), 'bare is blocked')
  first <- descriptor_help(root, 'descriptorsGet')
  lines <- grep('^descriptorsGet[(]', first, value = TRUE)
  expect_identical(
    tail(lines, 2L),
    c(
      'descriptorsGet(smiles = "CC", type = "padel")',
      'descriptorsGet(type = "mordred", smiles = "C")'
    )
  )
  expect_false(any(grepl('CCO', first)))
  second <- descriptor_help(root, 'lookupDescriptors')
  expect_true(any(grepl(
    'lookupDescriptors(structure = "CCO", type = "rdkit")',
    second,
    fixed = TRUE
  )))
  generated <- function(id) {
    file.path(
      root,
      'tests/testthat',
      paste0('test-scenario-descriptors-', id, '.R')
    )
  }
  expect_true(any(grepl(
    'structure = "CCO"',
    readLines(generated('shared')),
    fixed = TRUE
  )))
  expect_true(any(grepl(
    'structure = "CN"',
    readLines(generated('manual')),
    fixed = TRUE
  )))
  saved <- tools::md5sum(c(generated('manual'), generated('old')))
  rules <- descriptor_rules()
  rules$structure$example <- 'CO'
  write_parameter_rules(root, rules)
  expect_message(parameter_generate(root, 'apply'), 'bare is blocked')
  expect_identical(tools::md5sum(names(saved)), saved)
  expect_true(any(grepl(
    'structure = "CO"',
    readLines(generated('shared')),
    fixed = TRUE
  )))
  expect_identical(descriptor_help(root, 'descriptorsGet'), first)
})

test_that('an empty docs examples sequence is an explicit opt-out', {
  root <- withr::local_tempdir()
  descriptor_client(root)
  descriptor_policy(
    root,
    list('GET /api/descriptors' = list(docs = list(examples = list())))
  )
  write_parameter_rules(root, descriptor_rules())
  report <- specmill::inspect_parameters(root)
  expect_true(all(report$parameter_rules$status == 'exception'))
  expect_true(all(grepl(
    'opt-out',
    report$parameter_rules$reason,
    fixed = TRUE
  )))
  expect_false(any(report$uses$has_example))
  parameter_generate(root, 'apply')
  expect_false(any(grepl('CCO', descriptor_help(root, 'descriptorsGet'))))
})

test_that('only a single valid inline example can complete a shared call', {
  root <- withr::local_tempdir()
  descriptor_client(root)
  write_parameter_rules(root, descriptor_rules()['structure'])
  edit_engine <- function(change) {
    parameter_schema_edit(root, function(doc) {
      op <- doc$paths[['/api/descriptors']]$get
      op$parameters[[2L]] <- c(
        list(name = 'type', `in` = 'query', required = TRUE),
        change
      )
      doc$paths[['/api/descriptors']]$get <- op
      doc
    })
  }
  review <- function() specmill::inspect_parameters(root)
  verify <- function(pattern) {
    r <- review()
    expect_identical(r$parameter_rules$status, 'incomplete')
    expect_match(r$parameter_rules$reason, pattern)
    expect_match(r$parameter_rules$reason, 'type')
    expect_false(subset(r$uses, name == 'smiles')$has_example)
  }
  verify('missing')
  edit_engine(list(
    schema = list(
      type = 'string',
      enum = list('rdkit', 'mordred'),
      default = 'rdkit'
    )
  ))
  verify('missing')
  edit_engine(list(
    example = 'string',
    schema = list(type = 'string', example = 'rdkit')
  ))
  verify('placeholder')
  edit_engine(list(
    examples = list(a = list(value = 'rdkit'), b = list(value = 'mordred')),
    schema = list(type = 'string')
  ))
  verify('ambiguous')
  edit_engine(list(
    example = 'bad',
    schema = list(type = 'string', enum = list('rdkit', 'mordred'))
  ))
  verify('invalid')
  edit_engine(list(schema = list(type = 'string', example = 'rdkit')))
  valid <- subset(review()$uses, name == 'type')
  expect_identical(valid$reviewed_examples[[1L]][[1L]], list(type = 'rdkit'))
  expect_identical(valid$reviewed_examples_source, 'schema_example')
  edit_engine(list(
    example = 'padel',
    schema = list(type = 'string', example = 'rdkit')
  ))
  valid <- review()
  engine <- subset(valid$uses, name == 'type')
  expect_identical(engine$reviewed_examples[[1L]][[1L]], list(type = 'padel'))
  expect_identical(engine$reviewed_examples_source, 'parameter_example')
  expect_identical(valid$parameter_rules$status, 'inherited')
  parameter_generate(root, 'apply')
  expect_true(any(grepl(
    'type = "padel"',
    descriptor_help(root, 'descriptorsGet'),
    fixed = TRUE
  )))
  write_parameter_rules(root, descriptor_rules())
  parameter_generate(root, 'apply')
  expect_true(any(grepl(
    'type = "rdkit"',
    descriptor_help(root, 'descriptorsGet'),
    fixed = TRUE
  )))
})

test_that('unsafe shared values never appear as runnable examples or override earlier scenarios', {
  root <- withr::local_tempdir()
  descriptor_client(root)
  parameter_schema_edit(root, function(doc) {
    doc$paths[['/api/descriptors']]$get$parameters[[
      1L
    ]]$schema$pattern <- '^[CON]+$'
    doc
  })
  tests <- list(shared = list(operation = 'GET /api/descriptors', example = 1L))
  descriptor_policy(root, scenarios = tests)
  rules <- descriptor_rules()
  write_parameter_rules(root, rules)
  parameter_generate(root, 'apply')
  old <- file.path(root, 'tests/testthat/test-scenario-descriptors-shared.R')
  expect_true(file.exists(old))
  before <- tools::md5sum(old)
  for (failure in c('invalid', 'placeholder', 'missing', 'ambiguous')) {
    broken <- rules
    if (failure == 'invalid') {
      broken$structure$example <- 'X'
    }
    if (failure == 'placeholder') {
      broken$structure$example <- 'string'
    }
    if (failure == 'missing') {
      broken$structure['example'] <- list(NULL)
    }
    if (failure == 'ambiguous') {
      broken$duplicate <- broken$structure
      broken$duplicate$example <- 'CO'
    }
    write_parameter_rules(root, broken)
    hashes <- parameter_hashes(root)
    review <- specmill::inspect_parameters(root)
    entry <- subset(review$parameter_rules, rule_id == 'structure')
    expect_identical(entry$status, failure)
    expect_true(is.null(entry$effective[[1L]]))
    expect_match(entry$reason, 'smiles')
    expect_identical(
      subset(review$parameter_rules, rule_id == 'engine')$status,
      'incomplete'
    )
    expect_true(any(
      review$missing$problem == failure & review$missing$name == 'smiles'
    ))
    expect_false(any(subset(review$uses, location == 'query')$has_example))
    plan <- suppressMessages(parameter_generate(root, 'plan'))
    expect_identical(plan$parameter_rules, review$parameter_rules)
    case <- specmill::inspect_client(root)$testing$descriptors$scenarios$shared
    expect_identical(case$inputs, 'blocked')
    expect_match(case$blocked, failure)
    expect_identical(parameter_hashes(root), hashes)
    expect_message(parameter_generate(root, 'apply'), 'shared is blocked')
    expect_identical(tools::md5sum(old), before)
    expect_false(any(grepl(
      '\\examples{',
      descriptor_help(root, 'descriptorsGet'),
      fixed = TRUE
    )))
  }
})

test_that('the mapped descriptor body needs an explicit client example rule', {
  root <- withr::local_tempdir()
  descriptor_client(root)
  ops <- descriptor_mappings()
  descriptor_policy(root, ops)
  write_parameter_rules(root, descriptor_rules())
  native <- specmill::inspect_parameters(root)
  expect_true(all(native$parameter_rules$status == 'exception'))
  expect_false(any(native$uses$has_example))
  write_parameter_rules(root, descriptor_rules('client'))
  review <- specmill::inspect_parameters(root)
  expect_equal(nrow(review$parameter_rules), 4L)
  expect_true(all(review$parameter_rules$status == 'inherited'))
  expect_setequal(review$parameter_rules$use_id, review$uses$use_id)
  expect_true(all(review$parameter_rules$required))
  expect_true(all(review$uses$has_example))
  expect_identical(
    subset(review$uses, public_name == 'query')$bindings[[1L]],
    'body.chemicals.1'
  )
  expect_identical(
    subset(review$uses, public_name == 'smiles')$wire_name,
    'smiles'
  )
  expect_true(is.na(subset(review$uses, public_name == 'query')$wire_name))
  parameter_generate(root, 'apply')
  expect_true(any(grepl(
    'descriptorsGet(smiles = "CCO", type = "rdkit")',
    descriptor_help(root, 'descriptorsGet'),
    fixed = TRUE
  )))
  expect_true(any(grepl(
    'descriptorsPost(query = "CCO", type = "rdkit")',
    descriptor_help(root, 'descriptorsPost'),
    fixed = TRUE
  )))
  offered <- specmill::propose_testing(root)$services$descriptors
  expect_length(offered$scenarios, 0L)
  expect_match(offered$blocked[['GET /api/descriptors']], 'mapped')
  client <- parameter_client_env(root)
  withr::local_options(list(chem.dry_run = TRUE))
  get <- client$descriptorsGet(smiles = 'CCO', type = 'rdkit')
  post <- client$descriptorsPost(query = 'CCO', type = 'rdkit')
  expect_match(get$url, '/api/descriptors?smiles=CCO&type=rdkit', fixed = TRUE)
  expect_false(grepl('query=', post$url, fixed = TRUE))
  expect_identical(
    post$body$data,
    list(chemicals = list('CCO'), type = 'rdkit')
  )
  parameter_generate(root, 'check')
})

test_that('environment and credential values are never copied into shared calls or history', {
  root <- withr::local_tempdir()
  descriptor_client(root)
  parameter_schema_edit(root, function(doc) {
    for (key in c('handle', 'X-Api-Key')) {
      doc$paths[['/api/descriptors']]$get$parameters[[
        length(doc$paths[['/api/descriptors']]$get$parameters) + 1L
      ]] <-
        list(
          name = key,
          `in` = 'header',
          required = FALSE,
          schema = list(type = 'string')
        )
    }
    doc
  })
  withr::local_envvar(c(SPECMILL_DESCRIPTORS_KEY = 'env-secret-canary'))
  descriptor_policy(
    root,
    list(
      'GET /api/descriptors' = list(
        parameters = list(
          'header handle' = list(env = 'SPECMILL_DESCRIPTORS_KEY')
        )
      )
    )
  )
  rules <- descriptor_rules()
  credential <- function(name) {
    list(
      scope = list(api = 'chem'),
      location = 'header',
      type = 'string',
      names = list(name),
      example = 'catalogue-secret-canary'
    )
  }
  rules$token <- credential('handle')
  rules$key <- credential('X-Api-Key')
  rules$missing <- credential('password')
  write_parameter_rules(root, rules)
  inventory <- specmill::inspect_parameters(root)
  credentials <- subset(inventory$parameter_rules, location == 'header')
  expect_true(all(vapply(credentials$value, is.null, logical(1))))
  expect_true(all(grepl(
    'credential',
    credentials$reason[credentials$status != 'unmatched'],
    ignore.case = TRUE
  )))
  expect_false(any(subset(inventory$uses, location == 'header')$has_example))
  expect_false(any(grepl('secret-canary', deparse(inventory))))
  plan <- parameter_generate(root, 'plan')
  expect_false(any(grepl('secret-canary', capture.output(print(plan)))))
  expect_false(any(grepl('secret-canary', deparse(plan$parameter_rules))))
  parameter_generate(root, 'apply')
  expect_true(any(grepl(
    'smiles = "CCO", type = "rdkit"',
    descriptor_help(root, 'descriptorsGet'),
    fixed = TRUE
  )))
  for (file in c(
    file.path(root, '.specmill/manifest.json'),
    list.files(file.path(root, c('man', 'R')), full.names = TRUE)
  )) {
    expect_false(any(grepl('secret-canary', readLines(file, warn = FALSE))))
  }
})

test_that('example-only edits keep real requests, inherit on new routes and never approve probes', {
  root <- withr::local_tempdir()
  descriptor_client(root)
  file <- parameter_policy_file(root, 'descriptors')
  cfg <- read_parameter_policy(file)
  cfg$selection <- list(exclude = list('^/skip$'))
  yaml::write_yaml(cfg, file)
  parameter_generate(root, 'apply')
  withr::local_options(list(
    chem.dry_run = TRUE,
    chem.request = list(base_url = 'http://127.0.0.1:1/offline')
  ))
  signature <- function() {
    client <- parameter_client_env(root)
    call <- client$descriptorsGet
    list(
      args = formals(call),
      missing = call(smiles = 'CCN', type = 'padel')$url,
      provided = call(
        smiles = 'CCN',
        type = 'padel',
        format = 'CSV',
        headers = TRUE,
        timeout = 0L
      )$url,
      omitted = call(
        smiles = 'CCN',
        type = 'rdkit',
        format = NULL,
        headers = NULL
      )$url
    )
  }
  original <- signature()
  proposals <- parameter_generate(root, 'plan')$probe_candidates
  rules <- descriptor_rules()
  rules$format <- list(
    scope = 'project',
    names = list('format'),
    location = 'query',
    type = 'string',
    example = 'TSV'
  )
  rules$timeout <- list(
    scope = 'project',
    names = list('timeout'),
    location = 'query',
    type = 'integer',
    example = 0L
  )
  rules$headers <- list(
    scope = 'project',
    names = list('headers'),
    location = 'query',
    type = 'boolean',
    example = FALSE
  )
  write_parameter_rules(root, rules)
  expect_error(parameter_generate(root, 'check'), 'stale')
  plan <- parameter_generate(root, 'plan')
  expect_identical(plan$probe_candidates, proposals)
  expect_length(specmill::load_project(root)$sitrep$probes, 0L)
  parameter_generate(root, 'apply')
  expect_identical(original, signature())
  help <- paste(descriptor_help(root, 'descriptorsGet'), collapse = ' ')
  expect_match(help, 'format = "TSV"', fixed = TRUE)
  expect_match(help, 'timeout = 0L', fixed = TRUE)
  expect_match(help, 'headers = FALSE', fixed = TRUE)
  expect_match(original$missing, 'format=JSON', fixed = TRUE)
  expect_false(grepl('timeout=', original$missing, fixed = TRUE))
  expect_false(grepl('format=', original$omitted, fixed = TRUE))
  rules$format$example <- 'CSV'
  write_parameter_rules(root, rules)
  changed <- parameter_generate(root, 'plan')$parameter_rules
  expect_identical(subset(changed, change == 'changed')$rule_id, 'format')
  expect_identical(subset(changed, rule_id == 'format')$previous, list('TSV'))
  parameter_generate(root, 'apply')
  expect_identical(original, signature())
  parameter_schema_edit(root, function(doc) {
    clone <- doc$paths[['/api/descriptors']]$get
    clone$operationId <- 'anotherLookup'
    clone$parameters[[1L]]$name <- 'query'
    doc$paths[['/api/another']] <- list(get = clone)
    doc
  })
  inherited <- parameter_generate(root, 'plan')$parameter_rules
  expect_equal(
    sum(inherited$wrapper == 'anotherLookup' & inherited$change == 'new'),
    5L
  )
  parameter_generate(root, 'apply')
  help <- paste(descriptor_help(root, 'anotherLookup'), collapse = ' ')
  expect_match(help, 'query = "CCO"', fixed = TRUE)
  expect_match(help, 'format = "CSV"', fixed = TRUE)
  stable <- parameter_hashes(root)
  parameter_generate(root, 'apply')
  parameter_generate(root, 'check')
  expect_identical(parameter_hashes(root), stable)
})

test_that('only valid typed example sequences survive into documentation and scenarios', {
  root <- withr::local_tempdir()
  descriptor_client(root)
  parameter_schema_edit(root, function(doc) {
    doc$paths[['/api/descriptors']]$get$parameters[[1L]]$schema <-
      list(
        type = 'array',
        minItems = 2L,
        items = list(type = 'string', minLength = 2L)
      )
    doc
  })
  rules <- descriptor_rules()
  rules$structure$type <- 'array'
  rules$structure$items <- list(type = 'string')
  rules$structure$example <- list('CCO', 'CCC')
  write_parameter_rules(root, rules)
  descriptor_policy(
    root,
    scenarios = list(
      many = list(operation = 'GET /api/descriptors', example = 1L)
    )
  )
  summary <- specmill::inspect_client(root)
  expect_identical(
    summary$testing$descriptors$scenarios$many$input_values$smiles,
    c('CCO', 'CCC')
  )
  parameter_generate(root, 'apply')
  help <- descriptor_help(root, 'descriptorsGet')
  expect_true(any(grepl('smiles = c("CCO", "CCC")', help, fixed = TRUE)))
  expect_true(all(
    parameter_generate(root, 'check')$parameter_rules$change == 'unchanged'
  ))
  for (bad in list(list('C', 'CC'), list('CCO'), list('CCO', 1L))) {
    rules$structure$example <- bad
    write_parameter_rules(root, rules)
    result <- specmill::inspect_parameters(root)
    expect_identical(
      subset(result$parameter_rules, rule_id == 'structure')$status,
      'invalid'
    )
  }
})

test_that('mapped examples validate the original direct binding and omit ambiguous explicit inputs', {
  root <- withr::local_tempdir()
  descriptor_client(root)
  descriptor_policy(root, descriptor_mappings())
  parameter_schema_edit(root, function(doc) {
    doc$paths[['/api/descriptors']]$get$parameters[[1L]]$schema$maxLength <- 2L
    doc
  })
  rules <- descriptor_rules('client')
  write_parameter_rules(root, rules)
  p <- specmill::inspect_parameters(root)$parameter_rules
  expect_identical(
    subset(p, wrapper == 'descriptorsGet' & name == 'smiles')$status,
    'invalid'
  )
  expect_true(all(
    subset(p, wrapper == 'descriptorsPost')$status == 'inherited'
  ))
  rules$structure$example <- list('CC')
  write_parameter_rules(root, rules)
  q <- specmill::inspect_parameters(root)$parameter_rules
  expect_true(all(subset(q, rule_id == 'structure')$status == 'invalid'))
})

test_that('deferral retains the complete applied example and provenance until retry', {
  root <- withr::local_tempdir()
  descriptor_client(root, alias = TRUE)
  rules <- descriptor_rules()
  parameter_schema_edit(root, function(doc) {
    doc$paths[['/api/descriptors']]$get$parameters[[2L]]$example <- 'rdkit'
    doc$paths[['/api/lookup']]$get$parameters[[2L]]$example <- 'rdkit'
    doc
  })
  write_parameter_rules(root, rules['structure'])
  parameter_generate(root, 'apply')
  retained <- 'descriptors GET /api/descriptors'
  enroll <- list(enroll = setNames('Review before changing examples', retained))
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
  rules$structure$example <- 'CCN'
  write_parameter_rules(root, rules['structure'])
  review <- specmill::inspect_parameters(root)
  held <- subset(
    review$uses,
    operation_id == retained & name %in% c('smiles', 'type')
  )
  expect_true(all(held$has_example))
  expect_identical(
    held$reviewed_examples,
    list(list(list(smiles = 'CCO')), list(list(type = 'rdkit')))
  )
  expect_identical(
    held$reviewed_examples_source,
    c('apis/parameters.yml#/rules/structure/example', 'parameter_example')
  )
  expect_identical(
    subset(review$uses, name == 'query')$reviewed_examples[[1L]],
    list(list(query = 'CCN'))
  )
  plan <- parameter_generate(root, 'plan')
  expect_identical(plan$parameter_rules, review$parameter_rules)
  expect_identical(
    subset(plan$parameter_rules, status == 'deferred')$effective,
    list('CCO')
  )
  clear <- specmill::generate_client(
    root,
    config = 'specmill.yml',
    mode = 'plan',
    deferrals = list(clear = retained)
  )
  expect_identical(
    subset(clear$parameter_rules, operation_id == retained)$effective,
    list('CCN')
  )
})

test_that('author examples complete scenario proposals without sending requests', {
  root <- withr::local_tempdir()
  descriptor_client(root)
  write_parameter_rules(root, descriptor_rules())
  calls <- 0L
  block <- function(...) {
    calls <<- calls + 1L
    stop('HTTP is disabled')
  }
  testthat::local_mocked_bindings(req_perform = block, .package = 'httr2')
  testthat::local_mocked_bindings(new_handle = block, .package = 'curl')
  before <- parameter_hashes(root)
  proposed <- specmill::propose_testing(root)$services$descriptors
  expect_identical(parameter_hashes(root), before)
  expect_length(proposed$scenarios, 1L)
  expect_identical(proposed$scenarios[[1L]]$example, 1L)
  expect_length(proposed$operations, 0L)
  parameter_generate(root, 'apply')
  expect_identical(calls, 0L)
  rules <- descriptor_rules()
  rules$structure$example <- 'string'
  write_parameter_rules(root, rules)
  blocked <- specmill::propose_testing(root)$services$descriptors
  expect_length(blocked$scenarios, 0L)
  expect_match(blocked$blocked[['GET /api/descriptors']], 'placeholder')
  expect_identical(calls, 0L)
})

test_that('only the competing example rules are ambiguous at the winning scope', {
  root <- withr::local_tempdir()
  descriptor_client(root)
  rules <- descriptor_rules()
  rules$other <- rules$structure
  rules$other$example <- 'CC'
  rules$broad <- rules$structure
  rules$broad$scope <- 'project'
  rules$broad$example <- 'C'
  write_parameter_rules(root, rules)
  report <- specmill::inspect_parameters(root)$parameter_rules
  expect_true(all(
    subset(report, rule_id %in% c('structure', 'other'))$status == 'ambiguous'
  ))
  expect_identical(subset(report, rule_id == 'broad')$status, 'shadowed')
  expect_identical(subset(report, rule_id == 'engine')$status, 'incomplete')
  rules$other$example <- 'CCO'
  write_parameter_rules(root, rules)
  done <- specmill::inspect_parameters(root)$parameter_rules
  expect_equal(sum(done$status == 'inherited'), 2L)
  expect_equal(sum(done$status == 'shadowed'), 2L)
})

test_that('body examples with nested credentials are not promoted to calls', {
  root <- withr::local_tempdir()
  descriptor_client(root)
  parameter_schema_edit(root, function(doc) {
    op <- doc$paths[['/api/descriptors']]$post
    op$parameters <- list(list(
      name = 'format',
      `in` = 'query',
      schema = list(type = 'string')
    ))
    op$requestBody$content[['application/json']]$example <- list(
      chemicals = list('CCO'),
      options = list(info = list(accessToken = 'body-credential-canary'))
    )
    doc$paths[['/api/descriptors']]$post <- op
    doc
  })
  rules <- list(
    output = list(
      scope = 'project',
      names = list('format'),
      location = 'query',
      type = 'string',
      example = 'CSV'
    )
  )
  write_parameter_rules(root, rules)
  report <- specmill::inspect_parameters(root)
  post <- subset(report$parameter_rules, method == 'POST')
  expect_identical(post$status, 'incomplete')
  expect_match(post$reason, 'credential')
  expect_false(any(grepl('body-credential-canary', deparse(post))))
  parameter_generate(root, 'apply')
  expect_false(any(grepl(
    'body-credential-canary',
    descriptor_help(root, 'descriptorsPost')
  )))
  expect_false(any(grepl(
    'body-credential-canary',
    readLines(file.path(root, '.specmill/manifest.json'))
  )))
})

test_that('credential bindings are withheld even with an innocuous public name', {
  root <- withr::local_tempdir()
  descriptor_client(root)
  ops <- descriptor_mappings()
  path <- ops[['POST /api/descriptors']]$request$arguments$body
  path$object$options <- list(
    object = list(passwd = list(from = list('params', 'query')))
  )
  ops[['POST /api/descriptors']]$request$arguments$body <- path
  descriptor_policy(root, ops)
  rules <- descriptor_rules('client')
  rules$structure$names <- list('query')
  rules$structure$example <- 'binding-credential-canary'
  write_parameter_rules(root, rules)
  report <- specmill::inspect_parameters(root)
  record <- subset(report$parameter_rules, public_name == 'query')
  expect_identical(record$status, 'exception')
  expect_match(record$reason, 'credential', ignore.case = TRUE)
  expect_true(is.null(record$value[[1L]]))
  expect_false(any(grepl('binding-credential-canary', deparse(report))))
  parameter_generate(root, 'apply')
  expect_false(any(grepl(
    'binding-credential-canary',
    descriptor_help(root, 'descriptorsPost')
  )))
  expect_false(any(grepl(
    'binding-credential-canary',
    readLines(file.path(root, '.specmill/manifest.json'))
  )))
})

test_that('shared calls respect the native encoder as well as schema constraints', {
  root <- withr::local_tempdir()
  descriptor_client(root)
  parameter_schema_edit(root, function(doc) {
    op <- doc$paths[['/api/descriptors']]$get
    op$parameters <- c(
      op$parameters,
      list(
        list(name = 'X-Trace', `in` = 'header', schema = list(type = 'string')),
        list(
          name = 'labels',
          `in` = 'query',
          style = 'spaceDelimited',
          explode = FALSE,
          schema = list(type = 'array', items = list(type = 'string'))
        )
      )
    )
    doc$paths[['/api/descriptors']]$get <- op
    doc
  })
  rules <- descriptor_rules()
  rules$trace <- list(
    scope = 'project',
    location = 'header',
    names = list('X-Trace'),
    type = 'string',
    example = 'unexpected\nline'
  )
  rules$labels <- list(
    scope = 'project',
    location = 'query',
    names = list('labels'),
    type = 'array',
    items = list(type = 'string'),
    example = list('two words', 'last')
  )
  write_parameter_rules(root, rules)
  plan <- parameter_generate(root, 'plan')$parameter_rules
  expect_identical(subset(plan, rule_id == 'trace')$status, 'invalid')
  expect_match(subset(plan, rule_id == 'trace')$reason, 'Newlines')
  expect_identical(subset(plan, rule_id == 'labels')$status, 'invalid')
  expect_match(subset(plan, rule_id == 'labels')$reason, 'delimiter')
  expect_true(all(
    subset(plan, rule_id %in% c('engine', 'structure'))$status == 'incomplete'
  ))
  rules$trace$example <- 'trace'
  rules$labels$example <- list('two', 'last')
  write_parameter_rules(root, rules)
  report <- specmill::inspect_parameters(root)
  expect_true(all(report$parameter_rules$status == 'inherited'))
})

test_that('example history preserves fractional values without reporting spurious drift', {
  root <- withr::local_tempdir()
  descriptor_client(root)
  parameter_schema_edit(root, function(doc) {
    op <- doc$paths[['/api/descriptors']]$get
    op$parameters[[5L]]$schema <- list(type = 'number')
    doc$paths[['/api/descriptors']]$get <- op
    doc
  })
  rules <- descriptor_rules()
  rules$deadline <- list(
    scope = 'project',
    location = 'query',
    names = list('timeout'),
    type = 'number',
    example = 0.1234567
  )
  write_parameter_rules(root, rules)
  parameter_generate(root, 'apply')
  current <- function(mode) {
    subset(
      parameter_generate(root, mode)$parameter_rules,
      rule_id == 'deadline'
    )
  }
  baseline <- current('check')
  expect_identical(baseline$change, 'unchanged')
  expect_identical(baseline$previous, baseline$effective)
  rules$deadline$example <- 0.1234568
  write_parameter_rules(root, rules)
  changed <- current('plan')
  expect_identical(changed$change, 'changed')
  expect_identical(changed$previous, list(0.1234567))
  expect_identical(changed$effective, list(0.1234568))
  rules$deadline$example <- 5.0
  write_parameter_rules(root, rules)
  parameter_generate(root, 'apply')
  expect_identical(current('check')$change, 'unchanged')
})

test_that('inline fillers follow credential bindings even when only another argument has a rule', {
  root <- withr::local_tempdir()
  descriptor_client(root)
  parameter_schema_edit(root, function(doc) {
    doc$paths[['/api/descriptors']]$get$parameters[[
      1L
    ]]$example <- 'mapped-test-canary'
    doc
  })
  ops <- descriptor_mappings()['GET /api/descriptors']
  ops[[1L]]$inputs <- NULL
  ops[[1L]]$request$arguments$query$object$smiles <- NULL
  ops[[1L]]$request$arguments$headers <- list(
    object = list(Authorization = list(from = list('params', 'smiles')))
  )
  descriptor_policy(root, ops)
  write_parameter_rules(root, descriptor_rules()['engine'])
  report <- specmill::inspect_parameters(root)
  expect_identical(report$parameter_rules$status, 'incomplete')
  expect_match(report$parameter_rules$reason, 'credential example for smiles')
  expect_false(any(grepl(
    'mapped-test-canary',
    deparse(report$uses$reviewed_examples)
  )))
  parameter_generate(root, 'apply')
  expect_false(any(grepl(
    'mapped-test-canary',
    descriptor_help(root, 'descriptorsGet')
  )))
  expect_false(any(grepl(
    'mapped-test-canary',
    readLines(file.path(root, '.specmill/manifest.json'))
  )))
})

test_that('direct request body bindings check their original schema before accepting examples', {
  root <- withr::local_tempdir()
  descriptor_client(root)
  parameter_schema_edit(root, function(doc) {
    doc$paths[['/api/descriptors']]$post$requestBody$content[[
      'application/json'
    ]]$schema <-
      list(type = 'string', maxLength = 2L)
    doc
  })
  ops <- descriptor_mappings()
  ops[[2L]]$inputs <- list(query = list(type = 'character', required = TRUE))
  ops[[2L]]$request$arguments$body <- list(from = list('params', 'query'))
  descriptor_policy(root, ops)
  rules <- descriptor_rules('client')
  write_parameter_rules(root, rules)
  inventory <- specmill::inspect_parameters(root)
  post <- subset(inventory$parameter_rules, method == 'POST')
  expect_identical(post$status, 'invalid')
  expect_match(post$reason, 'query')
  expect_false(subset(inventory$uses, method == 'POST')$has_example)
  expect_true(all(
    subset(inventory$parameter_rules, method == 'GET')$status == 'inherited'
  ))
  rules$structure$example <- 'CC'
  write_parameter_rules(root, rules)
  done <- specmill::inspect_parameters(root)
  expect_true(all(done$parameter_rules$status == 'inherited'))
  expect_true(subset(done$uses, method == 'POST')$has_example)
})

test_that('named media examples stay distinct and nested placeholders do not complete a call', {
  root <- withr::local_tempdir()
  descriptor_client(root)
  write_parameter_rules(
    root,
    list(
      output = list(
        scope = 'project',
        names = list('format'),
        location = 'query',
        type = 'string',
        example = 'CSV'
      )
    )
  )
  change <- function(evidence) {
    parameter_schema_edit(root, function(doc) {
      doc$paths[['/api/descriptors']]$post$parameters <-
        list(list(
          name = 'format',
          `in` = 'query',
          schema = list(type = 'string')
        ))
      media <- doc$paths[['/api/descriptors']]$post$requestBody$content[[
        'application/json'
      ]]
      doc$paths[['/api/descriptors']]$post$requestBody$content[[
        'application/json'
      ]] <-
        c(media['schema'], evidence)
      doc
    })
    specmill::inspect_parameters(root)
  }
  no <- change(list(example = list(chemicals = list('string'))))
  expect_identical(
    subset(no$parameter_rules, method == 'POST')$status,
    'incomplete'
  )
  expect_match(
    subset(no$parameter_rules, method == 'POST')$reason,
    'placeholder'
  )
  named <- list(
    a = list(value = list(chemicals = list('C'))),
    other = list(value = list(chemicals = list('CCO')))
  )
  two <- change(list(examples = named))
  expect_match(
    subset(two$parameter_rules, method == 'POST')$reason,
    'ambiguous'
  )
  evidence <- subset(two$uses, location == 'body')$example_evidence[[1L]]
  expect_identical(
    unname(vapply(evidence, `[[`, character(1), 'evidence_source')),
    c('media_example/a', 'media_example/other')
  )
  external <- change(list(
    examples = list(
      other = list(externalValue = 'https://chem.example.invalid/sample')
    )
  ))
  expect_match(
    subset(external$parameter_rules, method == 'POST')$reason,
    'missing'
  )
  one <- change(list(examples = named['other']))
  expect_identical(
    subset(one$parameter_rules, method == 'POST')$status,
    'inherited'
  )
  expect_identical(
    subset(one$uses, location == 'body')$reviewed_examples_source,
    'media_example/other'
  )
  parameter_generate(root, 'apply')
  expect_true(any(grepl(
    'chemicals = list("CCO")',
    descriptor_help(root, 'descriptorsPost'),
    fixed = TRUE
  )))
})

test_that('incompatible shared examples keep a selected scenario blocked for review', {
  root <- withr::local_tempdir()
  descriptor_client(root)
  parameter_schema_edit(root, function(doc) {
    doc$paths[['/api/descriptors']]$get$parameters[[2L]]$example <- 'rdkit'
    doc
  })
  write_parameter_rules(root, descriptor_rules()['structure'])
  descriptor_policy(
    root,
    scenarios = list(
      shared = list(operation = 'GET /api/descriptors', example = 1L)
    )
  )
  parameter_generate(root, 'apply')
  test <- file.path(root, 'tests/testthat/test-scenario-descriptors-shared.R')
  before <- tools::md5sum(test)
  parameter_schema_edit(root, function(doc) {
    doc$paths[['/api/descriptors']]$get$parameters[[1L]]$schema <- list(
      type = 'integer'
    )
    doc
  })
  x <- specmill::inspect_client(root)
  scenario <- x$testing$descriptors$scenarios$shared
  expect_identical(scenario$inputs, 'blocked')
  expect_match(scenario$blocked, 'smiles')
  expect_match(scenario$blocked, 'integer')
  expect_message(plan <- parameter_generate(root, 'plan'), 'shared is blocked')
  expect_identical(
    subset(plan$parameter_rules, method == 'GET')$status,
    'incompatible'
  )
  expect_message(parameter_generate(root, 'apply'), 'shared is blocked')
  expect_identical(tools::md5sum(test), before)
  descriptor_policy(
    root,
    scenarios = list(
      other = list(operation = 'GET /api/descriptors', example = 2L)
    )
  )
  expect_error(specmill::inspect_client(root), 'docs example 2 does not exist')
})

test_that('an inline filler bound to another query must satisfy that destination', {
  root <- withr::local_tempdir()
  descriptor_client(root)
  parameter_schema_edit(root, function(doc) {
    doc$paths[['/api/descriptors']]$get$parameters[[1L]]$example <- 'CCO'
    doc
  })
  ops <- descriptor_mappings()['GET /api/descriptors']
  ops[[1L]]$inputs <- NULL
  names(ops[[1L]]$request$arguments$query$object)[1L] <- 'format'
  descriptor_policy(root, ops)
  write_parameter_rules(root, descriptor_rules()['engine'])
  report <- specmill::inspect_parameters(root)$parameter_rules
  expect_identical(report$status, 'incomplete')
  expect_match(report$reason, 'invalid example for smiles')
})

test_that('inspection also identifies the nested source of a rejected placeholder', {
  root <- withr::local_tempdir()
  descriptor_client(root)
  parameter_schema_edit(root, function(doc) {
    doc$paths[['/api/descriptors']]$post$requestBody$content[[
      'application/json'
    ]]$examples <-
      list(draft = list(value = list(chemicals = list('CCO'), type = 'TODO')))
    doc
  })
  report <- specmill::inspect_parameters(root)
  expect_false(subset(report$uses, location == 'body')$has_example)
  missing <- subset(report$missing, location == 'body' & field == 'example')
  expect_identical(missing$problem, 'placeholder')
  expect_identical(missing$evidence_source, 'media_example/draft')
})
