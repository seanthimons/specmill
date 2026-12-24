test_that('reviewed names change only the selected R arguments and preserve distinct fields', {
  root <- withr::local_tempdir()
  doc <- chemical_routes()
  both <- doc$paths[['/chemicals/detail']]
  both$get$operationId <- 'lookupBoth'
  header <- both$get$parameters[[1L]]
  header[['in']] <- 'header'
  both$get$parameters[[2L]] <- header
  doc$paths[['/chemicals/both']] <- both
  chemical_client(root, doc)
  chemical_pin(root)
  rule <- chemical_rule()
  rule$public_name <- NULL
  rule$description <- 'Identifier for a registered substance.'
  rule$example <- 'DTXSID0000005'
  rule$default <- 'DTXSID0000001'
  write_parameter_rules(root, list(substance = rule))
  parameter_generate(root, 'apply')
  original <- parameter_client_env(root)
  expect_identical(names(formals(original$lookupBoth)), c('DTXSID', 'DTXSID.1'))
  rule$public_name <- 'dtxsid'
  write_parameter_rules(root, list(substance = rule))
  before <- parameter_hashes(root)
  plan <- parameter_generate(root, 'plan')
  preview <- plan$public_renames
  inventory <- specmill::inspect_parameters(root)
  expect_identical(preview, inventory$public_renames)
  expect_identical(preview, specmill::inspect_client(root)$public_renames)
  expect_false(any(preview$blocked))
  expect_equal(sum(preview$impact == 'breaking'), 3L)
  expect_true(all(plan$parameter_rules$change == 'unchanged'))
  expect_true(all(plan$parameter_rules$impact == 'unchanged'))
  expect_identical(before, parameter_hashes(root))
  applied <- parameter_generate(root, 'apply')
  expect_identical(preview, applied$public_renames)
  inputs <- subset(
    inventory$uses,
    location == 'query' & wrapper != 'lookupPinned'
  )
  expect_identical(inputs$public_name, rep('dtxsid', 4L))
  expect_true(all(
    inputs$public_name_source ==
      'apis/parameters.yml#/rules/substance/public_name'
  ))
  expect_identical(inputs$name, inputs$wire_name)
  expect_identical(
    subset(inventory$uses, location == 'header')$public_name,
    'DTXSID.1'
  )
  expect_identical(
    subset(inventory$uses, wrapper == 'lookupPinned')$public_name,
    'substance'
  )
  client <- parameter_client_env(root)
  withr::local_options(list(
    chem.dry_run = TRUE,
    chem.request = list(base_url = 'http://127.0.0.1:1')
  ))
  expect_identical(names(formals(client$lookupBoth)), c('dtxsid', 'DTXSID.1'))
  expect_identical(formals(client$lookupBoth)$dtxsid, 'DTXSID0000001')
  expect_identical(formals(client$lookupPinned), formals(original$lookupPinned))
  for (row in seq_len(nrow(preview))) {
    wrapper <- preview$wrapper[row]
    old <- original[[wrapper]]
    new <- client[[wrapper]]
    arg <- preview$proposed_name[row]
    wire <- preview$wire_name[row]
    expect_identical(names(formals(new)), preview$proposed_formals[[row]])
    expect_identical(new()$url, old()$url)
    expect_true(endsWith(new()$url, paste0('?', wire, '=DTXSID0000001')))
    expect_false(grepl(
      '?',
      do.call(new, setNames(list(NULL), arg))$url,
      fixed = TRUE
    ))
    expect_error(do.call(new, setNames(list(42L), arg)), arg)
    page <- readLines(file.path(root, 'man', paste0(wrapper, '.Rd')))
    expect_true(any(grepl(
      paste0(arg, ' = "DTXSID0000005"'),
      page,
      fixed = TRUE
    )))
    expect_true(any(grepl(
      'Identifier for a registered substance.',
      page,
      fixed = TRUE
    )))
  }
  request <- client$lookupBoth(dtxsid = 'A+ B/1', DTXSID.1 = 'HEADER')
  expect_identical(
    request$url,
    original$lookupBoth(DTXSID = 'A+ B/1', DTXSID.1 = 'HEADER')$url
  )
  expect_identical(request$headers[['DTXSID']], 'HEADER')
  hashes <- parameter_hashes(root)
  again <- parameter_generate(root, 'apply')
  expect_true(all(again$public_renames$impact == 'unchanged'))
  expect_false(any(again$public_renames$blocked))
  expect_true(all(again$parameter_rules$change == 'unchanged'))
  parameter_generate(root, 'check')
  expect_identical(parameter_hashes(root), hashes)
})

test_that('generated callers follow a reviewed rename without rewriting author files', {
  root <- withr::local_tempdir()
  chemical_references(root)
  file <- parameter_policy_file(root, 'chemicals')
  cfg <- read_parameter_policy(file)
  cfg$operations[['GET /chemicals/detail']]$pre_params <- list('DTXSID')
  cfg$operations[['GET /chemicals/properties']]$normalize_inputs <- list(
    dtxs_id = 'normalize_id'
  )
  yaml::write_yaml(cfg, file)
  hooks <- file.path(root, 'R/chemical_hooks.R')
  cat(
    '\nnormalize_id <- function(id) base::toupper(id)\n',
    file = hooks,
    append = TRUE
  )
  page <- chemical_rule('page_number')
  page$type <- 'integer'
  page$names <- list('page')
  write_parameter_rules(root, list(substance = chemical_rule(), pages = page))
  before <- parameter_hashes(root)
  blocked <- subset(parameter_generate(root, 'plan')$public_renames, blocked)
  expect_identical(blocked$wrapper, 'lookupDetail')
  expect_match(blocked$reason, 'check_id')
  expect_match(blocked$migration, 'DTXSID = value.*dtxsid = value')
  expect_error(
    parameter_generate(root, 'apply'),
    'check_id.*DTXSID.*lookupDetail.*dtxsid'
  )
  expect_identical(before, parameter_hashes(root))

  # The author migrates the hook manually. Keep fixtures in their original spelling.
  writeLines(
    c(
      'check_id <- function(state) {',
      '  id <- state$params$dtxsid',
      '  stopifnot(is.character(id))',
      '  if (identical(id, "local")) return(list(skip_request = TRUE, result = list("saved")))',
      '  state',
      '}',
      'run_hook <- function(fn_name, hook_type, state) check_id(state)',
      'normalize_id <- function(id) base::toupper(id)'
    ),
    hooks
  )
  testing <- file.path(root, cfg$testing$file)
  tests <- read_parameter_policy(testing)
  tests$scenarios$manual <- list(
    operation = 'lookupProperties',
    inputs = list(page = 2L, dtxs_id = 'id', all_pages = FALSE)
  )
  state <- list(params = list(DTXSID = 'a'))
  tests$hook_cases <- list(
    chain = list(
      chain = 'lookupDetail',
      stage = 'pre_request',
      state = state,
      expect = list(state = state)
    )
  )
  tests$hook_integrations <- list(
    local = list(
      operation = 'GET /chemicals/detail',
      inputs = list(DTXSID = 'local'),
      calls = list(),
      result = list('saved'),
      sequence = list('check_id')
    )
  )
  yaml::write_yaml(tests, testing)
  recorded <- file.path(root, 'tests/testthat/_vcr/chemicals/detail.yml')
  dir.create(dirname(recorded), recursive = TRUE, showWarnings = FALSE)
  writeLines('http_interactions: []', recorded)
  preserved <- c(
    hooks,
    file,
    testing,
    recorded,
    file.path(root, cfg$contracts_file)
  )
  hashes <- tools::md5sum(preserved)
  plan <- parameter_generate(root, 'plan')
  expect_false(any(plan$public_renames$blocked))
  info <- specmill::inspect_client(root)
  expect_identical(info$public_renames, plan$public_renames)
  scenarios <- info$testing$chemicals$scenarios
  expect_identical(
    scenarios$detail$input_values,
    list(dtxsid = 'DTXSID0000001')
  )
  expect_identical(
    scenarios$manual$input_values,
    list(page_number = 2L, dtxsid = 'id', all_pages = FALSE)
  )
  parameter_generate(root, 'apply')
  expect_identical(tools::md5sum(preserved), hashes)
  client <- parameter_client_env(root)
  expect_identical(
    names(formals(client$lookupProperties)),
    c('page_number', 'dtxsid', 'all_pages', 'max_pages')
  )
  sent <- list()
  client$api_request <- function(...) {
    sent[[length(sent) + 1L]] <<- list(...)$query
    list()
  }
  invisible(client$lookupDetail(dtxsid = c('A', 'B')))
  invisible(client$lookupProperties(
    page_number = 3L,
    dtxsid = 'test',
    all_pages = FALSE
  ))
  invisible(client$lookupPinned(dtxsid = 'C'))
  expect_identical(
    sent,
    list(
      list(DTXSID = 'A'),
      list(DTXSID = 'B'),
      list(page = 3L, dtxs_id = 'TEST'),
      list(DTXSID = 'C')
    )
  )
  code <- function(id) {
    paste(
      readLines(file.path(
        root,
        'tests/testthat',
        paste0('test-scenario-chemicals-', id, '.R')
      )),
      collapse = '\n'
    )
  }
  expect_match(code('detail'), 'dtxsid = "DTXSID0000001"', fixed = TRUE)
  expect_match(code('manual'), 'page_number = 2L', fixed = TRUE)
  expect_match(code('manual'), 'dtxsid = "id"', fixed = TRUE)
  stable <- parameter_hashes(root)
  parameter_generate(root, 'apply')
  parameter_generate(root, 'check')
  expect_identical(parameter_hashes(root), stable)
  libs <- standalone_library(root)
  withr::defer(unlink(libs[[1L]], recursive = TRUE))
  results <- callr::r(
    function(root) {
      tests <- testthat::test_local(
        root,
        filter = 'contract|hook',
        load_package = 'installed',
        reporter = 'silent',
        stop_on_failure = TRUE
      )
      stopifnot(!'specmill' %in% loadedNamespaces())
      as.data.frame(tests)$file
    },
    list(root = root),
    libpath = c(libs[[1L]], .libPaths())
  )
  expect_length(results, 3L)
  expect_identical(tools::md5sum(preserved), hashes)
})

test_that('installed clients keep case, location, order and serialization on the wire', {
  root <- withr::local_tempdir()
  doc <- chemical_routes()
  extra <- doc$paths[['/chemicals/detail']]
  extra$get$operationId <- 'lookupBoth'
  header <- extra$get$parameters[[1L]]
  header[['in']] <- 'header'
  extra$get$parameters[[1L]]$schema$default <- 'ID'
  extra$get$parameters[[2L]] <- header
  extra$get$parameters[[3L]] <- list(
    name = 'ids',
    `in` = 'query',
    style = 'form',
    explode = TRUE,
    schema = list(type = 'array', items = list(type = 'integer'))
  )
  doc$paths[['/chemicals/both']] <- extra
  chemical_apis(root, doc)
  url <- native_transport_listener(header = 'HTTP_DTXSID')
  exercise <- function(after) {
    libs <- standalone_library(root)
    on.exit(unlink(libs[[1L]], recursive = TRUE))
    callr::r(
      function(url, after) {
        stopifnot(!requireNamespace('specmill', quietly = TRUE))
        library(many)
        options(many.request = list(base_url = url), many.dry_run = TRUE)
        stopifnot(
          startsWith(east_lookupBoth()$url, url),
          startsWith(west_lookupBoth()$url, url)
        )
        options(many.dry_run = FALSE)
        incoming <- 'ID +/2'
        detail <- if (after) {
          east_lookupDetail(dtxsid = incoming)
        } else {
          east_lookupDetail(DTXSID = incoming)
        }
        property <- if (after) {
          east_lookupProperties(dtxsid = incoming)
        } else {
          east_lookupProperties(dtxs_id = incoming)
        }
        both <- if (after) {
          east_lookupBoth(
            dtxsid = incoming,
            DTXSID.1 = 'HEADER',
            codes = c(5L, 7L)
          )
        } else {
          east_lookupBoth(
            DTXSID = incoming,
            DTXSID.1 = 'HEADER',
            ids = c(5L, 7L)
          )
        }
        omitted <- if (after) {
          east_lookupBoth(dtxsid = NULL)
        } else {
          east_lookupBoth(DTXSID = NULL)
        }
        failed <- tryCatch(
          {
            east_lookupBoth(15L)
            FALSE
          },
          error = function(e) TRUE
        )
        stopifnot(
          failed,
          identical(formals(east_lookupBoth)[[1L]], 'ID'),
          identical(
            names(formals(west_lookupBoth)),
            c('DTXSID', 'DTXSID.1', 'ids')
          )
        )
        list(
          detail = detail$query,
          property = property$query,
          alias = east_lookupAlias(dtxsid = incoming)$query,
          query = both$query,
          header = both$parameter_header,
          omitted = omitted$query,
          default = east_lookupBoth()$query,
          west = west_lookupBoth(DTXSID = incoming, ids = c(5L, 7L))$query
        )
      },
      list(url, after),
      libpath = libs
    )
  }
  parameter_generate(root, 'apply')
  before <- exercise(FALSE)
  expect_identical(
    before,
    list(
      detail = '?DTXSID=ID%20%2B%2F2',
      property = '?dtxs_id=ID%20%2B%2F2',
      alias = '?dtxsid=ID%20%2B%2F2',
      query = '?DTXSID=ID%20%2B%2F2&ids=5&ids=7',
      header = 'HEADER',
      omitted = '',
      default = '?DTXSID=ID',
      west = '?DTXSID=ID%20%2B%2F2&ids=5&ids=7'
    )
  )
  rule <- chemical_rule()
  rule$scope <- list(api = 'east')
  ids <- rule
  ids$public_name <- 'codes'
  ids$names <- list('ids')
  ids$type <- 'array'
  ids$items <- list(type = 'integer')
  write_parameter_rules(root, list(identifier = rule, labels = ids))
  changes <- parameter_generate(root, 'apply')$public_renames
  expect_identical(unique(changes$api), 'east')
  expect_false(any(changes$blocked))
  expect_identical(exercise(TRUE), before)
  again <- parameter_generate(root, 'check')$public_renames
  expect_true(all(again$impact == 'unchanged'))
  expect_identical(again$previous_name, again$proposed_name)
})

test_that('withdrawing a reviewed name protects callers of the applied interface', {
  root <- withr::local_tempdir()
  chemical_client(root)
  rule <- chemical_rule()
  rule$description <- 'A registered substance identifier.'
  write_parameter_rules(root, list(substance = rule))
  parameter_generate(root, 'apply')
  manual <- file.path(root, 'R/by_id.R')
  writeLines('by_id <- function(x) lookupDetail(dtxsid = x)', manual)
  rule$public_name <- NULL
  write_parameter_rules(root, list(substance = rule))
  before <- parameter_hashes(root)
  plan <- parameter_generate(root, 'plan')
  rows <- plan$public_renames
  expect_identical(rows, specmill::inspect_parameters(root)$public_renames)
  expect_identical(rows, specmill::inspect_client(root)$public_renames)
  detail <- subset(rows, wrapper == 'lookupDetail')
  expect_identical(detail$status, 'removed')
  expect_identical(detail$impact, 'breaking')
  expect_identical(detail$previous_name, 'dtxsid')
  expect_identical(detail$proposed_name, 'DTXSID')
  expect_identical(detail$effective_source, 'generated')
  expect_match(
    detail$migration,
    'lookupDetail[(]dtxsid = value[)].*lookupDetail[(]DTXSID = value[)]'
  )
  expect_true(detail$blocked)
  expect_match(detail$reason, 'R/by_id.R', fixed = TRUE)
  for (mode in c('check', 'apply')) {
    expect_error(
      parameter_generate(root, mode),
      'by_id.R.*dtxsid.*lookupDetail.*DTXSID'
    )
  }
  expect_identical(before, parameter_hashes(root))
  writeLines('by_id <- function(x) lookupDetail(DTXSID = x)', manual)
  result <- parameter_generate(root, 'apply')
  expect_false(any(result$public_renames$blocked))
  expect_identical(
    names(formals(parameter_client_env(root)$lookupDetail)),
    'DTXSID'
  )
  expect_equal(nrow(parameter_generate(root, 'check')$public_renames), 0L)
})

test_that('one rule covers new and existing routes and respects a deferred interface', {
  root <- withr::local_tempdir()
  chemical_client(root)
  path <- parameter_policy_file(root, 'chemicals')
  cfg <- read_parameter_policy(path)
  cfg$selection <- list(exclude = list('^/other$'))
  cfg$defaults$file <- NULL
  yaml::write_yaml(cfg, path)
  parameter_generate(root, 'apply')
  parameter_schema_edit(root, function(doc) {
    added <- doc$paths[['/chemicals/properties']]
    added$get$operationId <- 'lookupCurrent'
    doc$paths[['/chemicals/current']] <- added
    doc
  })
  rule <- chemical_rule('substance_id')
  rule$description <- 'Identifier for the requested chemical.'
  rule$example <- 'EXAMPLE'
  rule$default <- 'DEFAULT'
  write_parameter_rules(root, list(substance = rule))
  plan <- parameter_generate(root, 'plan')
  expect_equal(sum(plan$public_renames$impact == 'breaking'), 4L)
  expect_identical(
    subset(plan$public_renames, impact == 'new')$wrapper,
    'lookupCurrent'
  )
  expect_setequal(
    plan$parameter_rules$impact,
    c('request', 'documentation', 'example')
  )
  expect_true(all(plan$parameter_rules$public_name == 'substance_id'))
  expect_true(all(plan$parameter_rules$change == 'new'))
  parameter_generate(root, 'apply')
  expect_identical(
    formals(parameter_client_env(root)$lookupCurrent)$substance_id,
    'DEFAULT'
  )
  held <- 'chemicals GET /chemicals/detail'
  change <- function(defer) {
    invisible(specmill::generate_client(
      root,
      config = 'specmill.yml',
      mode = 'apply',
      deferrals = defer
    ))
  }
  change(list(
    enroll = setNames('Keep the released interface during review', held)
  ))
  rule$public_name <- 'chemical_id'
  rule$example <- 'SECOND'
  rule$default <- 'UPDATED'
  write_parameter_rules(root, list(substance = rule))
  old <- specmill::inspect_parameters(root)
  use <- subset(old$uses, operation_id == held)
  expect_identical(use$public_name, 'substance_id')
  expect_identical(use$default, list('DEFAULT'))
  expect_identical(
    use$reviewed_examples,
    list(list(list(substance_id = 'EXAMPLE')))
  )
  expect_match(use$public_name_source, 'substance/public_name')
  plan <- parameter_generate(root, 'plan')
  expect_identical(plan$public_renames, old$public_renames)
  kept <- subset(plan$public_renames, operation_id == held)
  expect_identical(kept$status, 'deferred')
  expect_identical(kept$impact, 'unchanged')
  expect_identical(kept$proposed_name, 'substance_id')
  parameter_generate(root, 'apply')
  client <- parameter_client_env(root)
  expect_identical(formals(client$lookupCurrent)$chemical_id, 'UPDATED')
  expect_identical(formals(client$lookupDetail)$substance_id, 'DEFAULT')
  change(list(clear = held))
  expect_identical(
    formals(parameter_client_env(root)$lookupDetail)$chemical_id,
    'UPDATED'
  )
  parameter_generate(root, 'check')
})

test_that('the final argument name drives evidence, documentation and authored references', {
  root <- withr::local_tempdir()
  doc <- chemical_routes()
  doc$paths[['/chemicals/detail']]$get$parameters[[2L]] <- list(
    name = 'year',
    `in` = 'query',
    schema = list(type = 'integer', default = 2020L)
  )
  chemical_client(root, doc)
  file <- parameter_policy_file(root, 'chemicals')
  cfg <- read_parameter_policy(file)
  cfg$operations[['GET /chemicals/detail']] <- list(
    parameter_order = list('year', 'dtxsid'),
    docs = list(parameters = list(dtxsid = 'A local explanation.'))
  )
  cfg$operations[['GET /chemicals/alias']] <- list(
    request = list(
      arguments = list(
        method = list(value = 'GET'),
        path = list(value = '/chemicals/alias'),
        path_params = list(value = setNames(list(), character())),
        query = list(
          compact_object = list(dtxsid = list(from = list('params', 'id')))
        ),
        body = list(value = NULL)
      )
    )
  )
  yaml::write_yaml(cfg, file)
  rule <- chemical_rule()
  rule$names <- list('DTXSID', 'dtxs_id')
  rule$example <- 'EXAMPLE'
  rule$description <- 'Identifier for a chemical.'
  other <- chemical_rule('id')
  other$names <- list('dtxsid')
  write_parameter_rules(root, list(shared = rule, mapped = other))
  plan <- parameter_generate(root, 'plan')
  expect_false(any(plan$public_renames$blocked))
  detail <- subset(plan$public_renames, wrapper == 'lookupDetail')
  expect_identical(detail$proposed_formals, list(c('year', 'dtxsid')))
  expect_identical(
    subset(plan$public_renames, wrapper == 'lookupAlias')$wire_name,
    'dtxsid'
  )
  info <- specmill::inspect_parameters(root)
  use <- subset(info$uses, wrapper == 'lookupDetail' & name == 'DTXSID')
  expect_identical(use$description, 'A local explanation.')
  expect_match(use$description_source, '/docs/parameters/dtxsid')
  parameter_generate(root, 'apply')
  client <- parameter_client_env(root)
  expect_identical(names(formals(client$lookupDetail)), c('year', 'dtxsid'))
  client$api_request <- function(...) list(...)
  expect_identical(client$lookupAlias(id = 'A')$query, list(dtxsid = 'A'))
  expect_identical(
    client$lookupDetail(dtxsid = 'B')$query,
    list(year = 2020L, DTXSID = 'B')
  )
  parameter_generate(root, 'check')
})

test_that('credential-like public names cannot publish shared examples', {
  root <- withr::local_tempdir()
  chemical_client(root)
  rule <- chemical_rule('api_key')
  rule$example <- 'credential-example-canary'
  write_parameter_rules(root, list(shared = rule))
  plan <- parameter_generate(root, 'plan')
  rows <- subset(plan$parameter_rules, field == 'example')
  expect_true(all(rows$status == 'exception'))
  expect_true(all(grepl('Credential', rows$reason)))
  expect_false(any(grepl(rule$example, deparse(rows), fixed = TRUE)))
  parameter_generate(root, 'apply')
  saved <- c(
    readLines(file.path(root, '.specmill/manifest.json')),
    unlist(lapply(
      list.files(file.path(root, 'man'), full.names = TRUE),
      readLines
    ))
  )
  expect_false(any(grepl(rule$example, saved, fixed = TRUE)))
})

test_that('renaming an inline example input leaves the reviewed example unchanged', {
  root <- withr::local_tempdir()
  descriptor_client(root)
  parameter_schema_edit(root, function(doc) {
    doc$paths[['/api/descriptors']]$get$parameters[[2L]]$example <- 'rdkit'
    doc
  })
  rules <- descriptor_rules()
  write_parameter_rules(root, rules['structure'])
  parameter_generate(root, 'apply')
  rules$engine$example <- NULL
  rules$engine$public_name <- 'engine'
  write_parameter_rules(root, rules)
  plan <- parameter_generate(root, 'plan')
  expect_identical(plan$public_renames$impact, 'breaking')
  expect_identical(plan$parameter_rules$change, 'unchanged')
  parameter_generate(root, 'apply')
  expect_true(any(grepl(
    'descriptorsGet(smiles = "CCO", engine = "rdkit")',
    descriptor_help(root, 'descriptorsGet'),
    fixed = TRUE
  )))
  parameter_schema_edit(root, function(doc) {
    doc$paths[['/api/descriptors']]$get$parameters[[2L]]$example <- 'padel'
    doc
  })
  expect_identical(
    parameter_generate(root, 'plan')$parameter_rules$change,
    'changed'
  )
})

test_that('generated validation and client validators cannot silently lose an input', {
  root <- withr::local_tempdir()
  chemical_client(root)
  file <- parameter_policy_file(root, 'chemicals')
  cfg <- read_parameter_policy(file)
  cfg$operations[['GET /chemicals/detail']] <- list(
    validate_inputs = 'check_id'
  )
  yaml::write_yaml(cfg, file)
  validator <- file.path(root, 'R/check-id.R')
  writeLines(
    "check_id <- function(values) stopifnot(is.character(values[['DTXSID']]))",
    validator
  )
  parameter_generate(root, 'apply')
  write_parameter_rules(root, list(identifier = chemical_rule()))
  before <- parameter_hashes(root)
  planned <- parameter_generate(root, 'plan')$public_renames
  expect_identical(planned$wrapper[planned$blocked], 'lookupDetail')
  expect_match(planned$reason[planned$blocked], 'check_id.*DTXSID')
  expect_error(parameter_generate(root, 'apply'), 'check_id.*DTXSID')
  expect_identical(parameter_hashes(root), before)
  writeLines(
    'check_id <- function(values) { inputs <- values; stopifnot(is.character(inputs$DTX)) }',
    validator
  )
  before <- parameter_hashes(root)
  partial <- specmill::inspect_parameters(root)$public_renames
  expect_identical(partial$wrapper[partial$blocked], 'lookupDetail')
  expect_match(partial$reason[partial$blocked], 'check_id.*partial')
  expect_error(parameter_generate(root, 'check'), 'check_id.*partial')
  expect_identical(parameter_hashes(root), before)
  writeLines(
    "check_id <- function(values) stopifnot(is.character(values[['dtxsid']]))",
    validator
  )
  write_parameter_rules(
    root,
    list(identifier = chemical_rule('.api_validation'))
  )
  before <- parameter_hashes(root)
  reserved <- parameter_generate(root, 'plan')$public_renames
  expect_true(all(reserved$blocked))
  expect_true(all(grepl('validation', reserved$reason)))
  expect_error(parameter_generate(root, 'apply'), 'validation')
  expect_identical(parameter_hashes(root), before)
  write_parameter_rules(root, list(identifier = chemical_rule()))
  expect_false(any(parameter_generate(root, 'apply')$public_renames$blocked))
  client <- parameter_client_env(root)
  withr::local_options(list(chem.dry_run = TRUE))
  expect_match(client$lookupDetail(dtxsid = 'test')$url, 'DTXSID=test')
  expect_error(client$lookupDetail(), 'is.character')
})

test_that('a custom order preserves the published identities of same-named fields', {
  root <- withr::local_tempdir()
  doc <- chemical_routes()
  op <- doc$paths[['/chemicals/detail']]$get
  header <- op$parameters[[1L]]
  header[['in']] <- 'header'
  op$parameters[[2L]] <- header
  doc$paths[['/chemicals/detail']]$get <- op
  chemical_client(root, doc)
  file <- parameter_policy_file(root, 'chemicals')
  cfg <- read_parameter_policy(file)
  cfg$operations[['GET /chemicals/detail']] <- list(
    parameter_order = list('DTXSID.1', 'DTXSID')
  )
  yaml::write_yaml(cfg, file)
  parameter_generate(root, 'apply')
  arguments <- function() {
    fields <- subset(
      specmill::inspect_parameters(root)$uses,
      wrapper == 'lookupDetail'
    )
    setNames(fields$public_name, fields$location)
  }
  request <- function(args) {
    client <- parameter_client_env(root)
    client$api_request <- function(...) list(...)
    do.call(
      client$lookupDetail,
      setNames(list('QUERY', 'HEADER'), args[c('query', 'header')])
    )
  }
  original <- arguments()
  before <- request(original)
  expect_identical(before$query, list(DTXSID = 'QUERY'))
  expect_identical(before$headers, list(DTXSID = 'HEADER'))
  write_parameter_rules(root, list(identifier = chemical_rule()))
  plan <- parameter_generate(root, 'apply')
  row <- subset(plan$public_renames, wrapper == 'lookupDetail')
  expect_identical(row$previous_name, original[['query']])
  expect_identical(row$proposed_name, 'dtxsid')
  current <- arguments()
  expect_identical(current[['header']], original[['header']])
  expect_identical(request(current), before)
  expect_identical(
    row$proposed_formals,
    list(names(formals(parameter_client_env(root)$lookupDetail)))
  )
  parameter_generate(root, 'check')
})

test_that('a group move and wrapper rename still find the old argument and its callers', {
  root <- withr::local_tempdir()
  chemical_client(root)
  file <- parameter_policy_file(root, 'chemicals')
  cfg <- read_parameter_policy(file)
  cfg$defaults$file <- NULL
  yaml::write_yaml(cfg, file)
  rule <- chemical_rule('substance')
  write_parameter_rules(root, list(shared = rule))
  parameter_generate(root, 'apply')
  manual <- file.path(root, 'R/local.R')
  writeLines('local_call <- function(x) lookupDetail(substance = x)', manual)
  cfg$id <- rule$scope$group <- 'chemistry'
  cfg$names[['GET /chemicals/detail']] <- 'lookupItem'
  rule$public_name <- 'id'
  yaml::write_yaml(cfg, file)
  write_parameter_rules(root, list(shared = rule))
  before <- parameter_hashes(root)
  plan <- parameter_generate(root, 'plan')
  rows <- subset(plan$public_renames, status == 'proposed')
  detail <- subset(rows, wrapper == 'lookupItem')
  expect_identical(detail$previous_wrapper, 'lookupDetail')
  expect_identical(detail$previous_name, 'substance')
  expect_identical(detail$impact, 'breaking')
  expect_identical(rows$wrapper[rows$blocked], 'lookupItem')
  expect_match(detail$migration, 'lookupDetail.*substance.*lookupItem.*id')
  expect_error(parameter_generate(root, 'apply'), 'R/local.R')
  expect_identical(parameter_hashes(root), before)
  writeLines('local_call <- function(x) lookupItem(id = x)', manual)
  changes <- parameter_generate(root, 'apply')$public_renames
  expect_false(any(changes$blocked))
  expect_identical(names(formals(parameter_client_env(root)$lookupItem)), 'id')
  parameter_generate(root, 'check')
})
