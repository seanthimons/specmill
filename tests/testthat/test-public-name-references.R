test_that('callback defaults, returned parameters, formatters and cache keys require migration', {
  root <- withr::local_tempdir()
  chemical_client(root)
  file <- parameter_policy_file(root, 'chemicals')
  cfg <- read_parameter_policy(file)
  cfg$hooks <- list(lookupAlias = list(pre_request = list('override_id')))
  cfg$operations <- list(
    'GET /chemicals/detail' = list(validate_inputs = 'check_id'),
    'GET /chemicals/pinned' = list(result_formatter = 'format_id'),
    'GET /chemicals/properties' = list(
      request = list(
        arguments = list(
          method = list(value = 'GET'),
          path = list(value = '/chemicals/properties'),
          path_params = list(value = setNames(list(), character())),
          query = list(
            compact_object = list(
              dtxs_id = list(from = list('params', 'dtxs_id'))
            )
          ),
          body = list(value = NULL)
        )
      ),
      cache = list(
        mode = 'call',
        key = 'id_key',
        name = 'ids',
        enabled = list(value = TRUE),
        environment = list(callback = 'owner')
      )
    )
  )
  yaml::write_yaml(cfg, file)
  code <- c(
    'override_id <- function(state) list(params = list(dtxsid = "OVERRIDE"))',
    'run_hook <- function(fn_name, hook_type, state) override_id(state)',
    'check_id <- function(values, id = values[["DTXSID"]]) stopifnot(is.character(id))',
    'format_id <- function(data) paste0("id:", data$params$DTXSID)',
    'owner <- new.env(parent = emptyenv())',
    'id_key <- function(data) paste0("id:", data$params$dtxs_id)'
  )
  source <- file.path(root, 'R/callbacks.R')
  writeLines(code, source)
  callbacks <- new.env(parent = baseenv())
  callbacks$owner <- function(operation) quote(owner)
  run <- function(mode) {
    specmill::generate_client(
      root,
      config = 'specmill.yml',
      mode = mode,
      callbacks = callbacks
    )
  }
  exercise <- function() {
    client <- parameter_client_env(root)
    client$api_request <- function(...) list(...)$query[[1L]]
    expect_identical(client$lookupAlias('A'), 'OVERRIDE')
    expect_identical(client$lookupDetail('A'), 'A')
    expect_identical(client$lookupPinned('A'), 'id:A')
    expect_identical(client$lookupProperties('A'), 'A')
    expect_identical(client$lookupProperties('B'), 'B')
  }
  run('apply')
  exercise()
  write_parameter_rules(root, list(shared = chemical_rule('substance')))
  before <- parameter_hashes(root)
  blocked <- run('plan')$public_renames
  expect_identical(
    blocked,
    specmill::inspect_parameters(root, callbacks = callbacks)$public_renames
  )
  expect_true(all(blocked$blocked))
  for (name in c('override_id', 'check_id', 'format_id', 'id_key')) {
    expect_equal(sum(grepl(name, blocked$reason)), 1L)
  }
  expect_error(run('apply'), 'id_key')
  expect_identical(parameter_hashes(root), before)
  writeLines(gsub('DTXSID|dtxsid|dtxs_id', 'substance', code), source)
  write_parameter_rules(root, list(shared = chemical_rule('cache_key')))
  collision <- subset(run('plan')$public_renames, wrapper == 'lookupProperties')
  expect_true(collision$blocked)
  expect_match(collision$reason, 'cache_key')
  write_parameter_rules(root, list(shared = chemical_rule('substance')))
  expect_false(any(run('apply')$public_renames$blocked))
  exercise()
  run('check')
})

test_that('request pagination and cache controls follow direct input bindings', {
  root <- withr::local_tempdir()
  doc <- chemical_routes()
  param <- function(name, type = 'integer') {
    list(name = name, `in` = 'query', schema = list(type = type))
  }
  params <- list(
    param('start'),
    param('limit'),
    param('cap'),
    param('more', 'boolean')
  )
  doc$paths[['/chemicals/detail']]$get$parameters <- params
  doc$paths[['/chemicals/properties']]$get$parameters <- list(param(
    'more',
    'boolean'
  ))
  chemical_client(root, doc, 'pagination')
  file <- parameter_policy_file(root, 'chemicals')
  cfg <- read_parameter_policy(file)
  ref <- function(name) list(from = list('params', name))
  request <- function(path, fields) {
    list(
      arguments = list(
        method = list(value = 'GET'),
        path = list(value = path),
        path_params = list(value = setNames(list(), character())),
        query = list(compact_object = setNames(lapply(fields, ref), fields)),
        body = list(value = NULL)
      )
    )
  }
  paged <- request('/chemicals/detail', c('start', 'limit', 'cap', 'more'))
  paged$pagination <- list(
    mode = 'offset',
    when = ref('more'),
    parameter = list('body', 'start'),
    size_parameter = list('body', 'limit'),
    page_size = ref('limit'),
    start = ref('start'),
    max_pages = ref('cap'),
    items = 'page_items',
    completed = 'page_done',
    advance = 'page_advance'
  )
  cfg$operations <- list(
    'GET /chemicals/detail' = list(request = paged),
    'GET /chemicals/properties' = list(
      request = request('/chemicals/properties', 'more'),
      cache = list(
        mode = 'call',
        key = 'id_key',
        name = 'ids',
        enabled = ref('more'),
        environment = list(callback = 'owner')
      )
    )
  )
  yaml::write_yaml(cfg, file)
  writeLines(
    c(
      'owner <- new.env(parent = emptyenv())',
      'id_key <- function(data) "first"',
      'page_items <- function(...) NULL',
      'page_done <- function(...) TRUE',
      'page_advance <- function(...) 1L'
    ),
    file.path(root, 'R/paging.R')
  )
  callbacks <- new.env(parent = baseenv())
  callbacks$owner <- function(operation) quote(owner)
  run <- function(mode) {
    specmill::generate_client(
      root,
      config = 'specmill.yml',
      mode = mode,
      callbacks = callbacks
    )
  }
  run('apply')
  rules <- lapply(params, function(p) {
    list(
      scope = list(api = 'chem'),
      location = 'query',
      names = list(p$name),
      type = p$schema$type,
      public_name = paste0('request_', p$name)
    )
  })
  write_parameter_rules(
    root,
    setNames(rules, c('start', 'limit', 'cap', 'more'))
  )
  # A development callback can emit an expression referencing params.
  # Inspection must find the stale name without invoking that callback.
  custom <- cfg
  custom$operations[['GET /chemicals/detail']]$request$pagination$max_pages <-
    list(callback = 'page_cap')
  callbacks$page_cap <- function(operation) {
    fail('inspection must not execute this callback')
    quote(params[['cap']])
  }
  yaml::write_yaml(custom, file)
  unsafe <- specmill::inspect_parameters(
    root,
    callbacks = callbacks
  )$public_renames
  expect_identical(unsafe$name[unsafe$blocked], 'cap')
  expect_match(unsafe$reason[unsafe$blocked], 'page_cap')
  callbacks$page_cap <- function(operation) quote(params[['cap']])
  before <- parameter_hashes(root)
  expect_error(run('check'), 'page_cap.*cap')
  expect_identical(parameter_hashes(root), before)
  callbacks$page_cap <- function(operation) quote(params[['request_cap']])
  expect_false(any(run('plan')$public_renames$blocked))
  yaml::write_yaml(cfg, file)
  rows <- run('plan')$public_renames
  expect_false(any(rows$blocked))
  expect_true(
    'pagination' %in% subset(rows, wrapper == 'lookupDetail')$dependencies[[1L]]
  )
  expect_true(
    'cache' %in% subset(rows, wrapper == 'lookupProperties')$dependencies[[1L]]
  )
  run('apply')
  client <- parameter_client_env(root)
  client$api_request <- function(...) list(...)$query
  client$api_request_pages <- function(
    fetch,
    parameter,
    size_parameter,
    page_size,
    start,
    max_pages,
    ...
  ) {
    list(parameter, size_parameter, page_size, start, max_pages)
  }
  expect_identical(
    client$lookupDetail(
      request_start = 3L,
      request_limit = 8L,
      request_cap = 5L,
      request_more = TRUE
    ),
    list(c('body', 'start'), c('body', 'limit'), 8L, 3L, 5L)
  )
  expect_identical(
    client$lookupProperties(request_more = FALSE),
    list(more = FALSE)
  )
  run('check')
})

test_that('a query renamed to body keeps a separately named request body in both contract formats', {
  root <- withr::local_tempdir()
  descriptor_client(root)
  parameter_schema_edit(root, function(doc) {
    doc$paths[['/api/descriptors']]$post$parameters <- list(
      list(name = 'id', `in` = 'query', schema = list(type = 'string'))
    )
    doc
  })
  file <- parameter_policy_file(root, 'descriptors')
  cfg <- read_parameter_policy(file)
  cfg$operations[['POST /api/descriptors']] <- list(
    body = list(name = 'payload')
  )
  yaml::write_yaml(cfg, file)
  parameter_generate(root, 'apply')
  old <- parameter_client_env(root)
  old$api_request <- function(...) list(...)
  payload <- list(chemicals = list('BODY'))
  expected <- old$descriptorsPost(id = 'QUERY', payload = payload)
  expect_identical(expected$query, list(id = 'QUERY'))
  expect_identical(expected$body, payload)
  cfg$contracts$descriptorsPost <- list(
    inputs = list(id = 'QUERY', payload = payload),
    request = list(),
    result = list(),
    response_fixture = list()
  )
  yaml::write_yaml(cfg, file)
  rule <- chemical_rule('body')
  rule$scope$group <- 'descriptors'
  rule$names <- list('id')
  write_parameter_rules(root, list(query_id = rule))
  parameter_generate(root, 'apply')
  path <- file.path(root, 'tests/testthat/test-descriptorsPost.R')
  code <- paste(readLines(path), collapse = ' ')
  expect_match(code, '"body" = "QUERY"', fixed = TRUE)
  expect_match(code, '"payload" = .*chemicals = list[(]"BODY"[)]')
  cfg$contracts <- NULL
  cfg$contracts_file <- 'tests/testthat/fixtures/names.rds'
  fixture <- file.path(root, cfg$contracts_file)
  dir.create(dirname(fixture), showWarnings = FALSE, recursive = TRUE)
  saveRDS(
    list(
      descriptorsPost = list(
        inputs = list(id = 'QUERY', body = payload),
        calls = list(list(
          helper = 'api_request',
          arguments = expected,
          response = 'OK'
        )),
        result = 'OK'
      )
    ),
    fixture
  )
  hash <- tools::md5sum(fixture)
  yaml::write_yaml(cfg, file)
  parameter_generate(root, 'apply')
  parameter_generate(root, 'check')
  libs <- standalone_library(root)
  withr::defer(unlink(libs[[1L]], recursive = TRUE))
  checked <- callr::r(
    function(root) {
      results <- testthat::test_local(
        root,
        filter = 'contract-descriptorsPost',
        load_package = 'installed',
        reporter = 'silent',
        stop_on_failure = TRUE
      )
      stopifnot(!'specmill' %in% loadedNamespaces())
      as.data.frame(results)$passed
    },
    list(root = root),
    libpath = c(libs[[1L]], .libPaths())
  )
  expect_gt(sum(checked), 0)
  expect_identical(tools::md5sum(fixture), hash)
})

test_that('successive approvals keep author-written inputs linked to the same API field', {
  root <- withr::local_tempdir()
  chemical_client(root)
  rule <- chemical_rule('chemical_id')
  rule$example <- 'SAMPLE'
  write_parameter_rules(root, list(shared = rule))
  parameter_generate(root, 'apply')
  file <- parameter_policy_file(root, 'chemicals')
  cfg <- read_parameter_policy(file)
  cfg$operations[['GET /chemicals/detail']] <- list(
    parameter_order = list('chemical_id'),
    docs = list(
      parameters = list(chemical_id = 'The requested chemical.'),
      examples = list(list(chemical_id = 'EXAMPLE'))
    )
  )
  cfg$operations[['GET /chemicals/pinned']] <- list(
    request = list(
      arguments = list(
        method = list(value = 'GET'),
        path = list(value = '/chemicals/pinned'),
        path_params = list(value = setNames(list(), character())),
        query = list(
          compact_object = list(
            DTXSID = list(from = list('params', 'chemical_id'))
          )
        ),
        body = list(value = NULL)
      )
    )
  )
  yaml::write_yaml(cfg, file)
  author <- tools::md5sum(file)
  parameter_generate(root, 'apply')
  for (name in c('substance', 'identifier', 'DTXSID')) {
    rule$public_name <- if (name != 'DTXSID') name
    write_parameter_rules(root, list(shared = rule))
    plan <- parameter_generate(root, 'plan')
    expect_false(any(plan$public_renames$blocked))
    changes <- subset(plan$public_renames, wrapper == 'lookupDetail')
    expect_identical(changes$proposed_formals, list(name))
    expect_identical(changes$impact, 'breaking')
    inventory <- specmill::inspect_parameters(root)
    expect_identical(plan$public_renames, inventory$public_renames)
    expect_match(
      subset(inventory$uses, wrapper == 'lookupDetail')$description_source,
      '/docs/parameters/chemical_id'
    )
    parameter_generate(root, 'apply')
    client <- parameter_client_env(root)
    expect_identical(names(formals(client$lookupDetail)), name)
    expect_identical(names(formals(client$lookupPinned)), name)
    client$api_request <- function(...) list(...)$query
    expect_identical(client$lookupPinned('ACTUAL'), list(DTXSID = 'ACTUAL'))
    help <- readLines(file.path(root, 'man/lookupDetail.Rd'))
    expect_true(any(grepl('The requested chemical.', help, fixed = TRUE)))
    expect_true(any(grepl(paste0(name, ' = "EXAMPLE"'), help, fixed = TRUE)))
    stable <- parameter_hashes(root)
    parameter_generate(root, 'apply')
    parameter_generate(root, 'check')
    expect_identical(parameter_hashes(root), stable)
    expect_identical(tools::md5sum(file), author)
  }
})

test_that('a former argument cannot silently select a different request field', {
  root <- withr::local_tempdir()
  doc <- chemical_routes()
  doc$paths[['/chemicals/detail']]$get$parameters[[2L]] <- list(
    name = 'label',
    `in` = 'query',
    schema = list(type = 'string')
  )
  chemical_client(root, doc)
  id <- chemical_rule('chemical_id')
  write_parameter_rules(root, list(shared = id))
  parameter_generate(root, 'apply')
  file <- parameter_policy_file(root, 'chemicals')
  cfg <- read_parameter_policy(file)
  cfg$operations[['GET /chemicals/detail']] <- list(
    docs = list(examples = list(list(chemical_id = 'QUERY')))
  )
  yaml::write_yaml(cfg, file)
  parameter_generate(root, 'apply')
  id$public_name <- 'substance'
  label <- chemical_rule('chemical_id')
  label$names <- list('label')
  write_parameter_rules(root, list(shared = id, other = label))
  before <- parameter_hashes(root)
  rows <- parameter_generate(root, 'plan')$public_renames
  unsafe <- subset(rows, wrapper == 'lookupDetail' & name == 'label')
  expect_true(unsafe$blocked)
  expect_match(unsafe$reason, 'chemical_id')
  expect_error(parameter_generate(root, 'apply'), 'chemical_id')
  expect_identical(before, parameter_hashes(root))
  label$public_name <- 'chemical_label'
  write_parameter_rules(root, list(shared = id, other = label))
  expect_false(any(parameter_generate(root, 'apply')$public_renames$blocked))
  help <- readLines(file.path(root, 'man/lookupDetail.Rd'))
  expect_true(any(grepl('substance = "QUERY"', help, fixed = TRUE)))
})
