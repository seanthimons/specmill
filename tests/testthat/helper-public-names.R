# The optional dtxsid query declaration is from specmill-schemas af23ee7,
# base/specmill-testing/chemi-chet-prod.json, GET /chemicals/alias.
# Casing variants, operation IDs, tags, responses and server are test data.
chemical_routes <- function() {
  endpoint <- function(id, field) {
    list(
      get = list(
        tags = list('chemicals'),
        operationId = id,
        parameters = list(list(
          name = field,
          `in` = 'query',
          required = FALSE,
          schema = list(type = 'string')
        )),
        responses = list('200' = list(description = 'OK'))
      )
    )
  }
  list(
    openapi = '3.0.3',
    info = list(title = 'Chemical lookups', version = '1.0.0'),
    servers = list(list(url = 'https://chem.example.invalid')),
    paths = list(
      '/chemicals/alias' = endpoint('lookupAlias', 'dtxsid'),
      '/chemicals/detail' = endpoint('lookupDetail', 'DTXSID'),
      '/chemicals/properties' = endpoint('lookupProperties', 'dtxs_id'),
      '/chemicals/pinned' = endpoint('lookupPinned', 'DTXSID')
    )
  )
}

chemical_client <- function(
  root,
  doc = chemical_routes(),
  companions = character()
) {
  file <- tempfile(fileext = '.json')
  on.exit(unlink(file))
  jsonlite::write_json(doc, file, auto_unbox = TRUE, null = 'null')
  parameter_client(root, file, 'chem', companions = companions)
}

chemical_rule <- function(public = 'dtxsid') {
  list(
    scope = list(api = 'chem', group = 'chemicals'),
    location = 'query',
    names = list('dtxsid', 'DTXSID', 'dtxs_id'),
    type = 'string',
    public_name = public
  )
}

chemical_pin <- function(root) {
  path <- parameter_policy_file(root, 'chemicals')
  policy <- read_parameter_policy(path)
  policy$operations[['GET /chemicals/pinned']] <- list(
    parameters = list('query DTXSID' = list(name = 'substance'))
  )
  yaml::write_yaml(policy, path)
}

chemical_references <- function(root) {
  doc <- chemical_routes()
  doc$paths[['/chemicals/properties']]$get$parameters[[2L]] <- list(
    name = 'page',
    `in` = 'query',
    schema = list(type = 'integer', default = 1L)
  )
  chemical_client(root, doc, c('batching', 'pagination'))
  file <- parameter_policy_file(root, 'chemicals')
  cfg <- read_parameter_policy(file)
  cfg$operations <- list(
    'GET /chemicals/detail' = list(
      docs = list(examples = list(list(DTXSID = 'DTXSID0000001'))),
      batch = list(fan_out = 'DTXSID')
    ),
    'GET /chemicals/properties' = list(
      parameter_order = list('page', 'dtxs_id'),
      pagination = list(mode = 'page', parameter = 'page')
    ),
    'GET /chemicals/pinned' = list(
      request = list(
        arguments = list(
          method = list(value = 'GET'),
          path = list(value = '/chemicals/pinned'),
          path_params = list(value = setNames(list(), character())),
          query = list(
            compact_object = list(
              DTXSID = list(from = list('params', 'DTXSID'))
            )
          ),
          body = list(value = NULL)
        )
      )
    )
  )
  cfg$hooks <- list(lookupDetail = list(pre_request = list('check_id')))
  writeLines(
    c(
      'check_id <- function(state) {',
      '  stopifnot(is.character(state$params$DTXSID))',
      '  state',
      '}',
      'run_hook <- function(fn_name, hook_type, state) check_id(state)'
    ),
    file.path(root, 'R/chemical_hooks.R')
  )
  dir.create(
    file.path(root, 'tests/testthat/fixtures'),
    recursive = TRUE,
    showWarnings = FALSE
  )
  cfg$testing <- list(file = 'tests/testthat/fixtures/testing.yml')
  yaml::write_yaml(
    list(
      scenarios = list(
        detail = list(operation = 'GET /chemicals/detail', example = 1L)
      )
    ),
    file.path(root, cfg$testing$file)
  )
  cfg$contracts_file <- 'tests/testthat/fixtures/fixed.yml'
  writeLines(
    c(
      'GET /chemicals/pinned:',
      '  inputs: {DTXSID: DTXSID0000001}',
      '  calls:',
      '    - helper: api_request',
      '      arguments:',
      '        method: GET',
      '        path: /chemicals/pinned',
      '        path_params: {}',
      '        query: {DTXSID: DTXSID0000001}',
      '        body: null',
      '      response: {count: 0}',
      '  result: {count: 0}'
    ),
    file.path(root, cfg$contracts_file)
  )
  yaml::write_yaml(cfg, file)
  parameter_generate(root, 'apply')
}

chemical_apis <- function(root) {
  doc <- chemical_routes()
  for (id in c('east', 'west')) {
    doc$info$title <- paste(id, 'API')
    doc$servers[[1L]]$url <- paste0('https://', id, '.example.invalid')
    jsonlite::write_json(
      doc,
      file.path(root, paste0(id, '.json')),
      auto_unbox = TRUE
    )
  }
  parameter_client(root, specmill::configure_apis(root, review = FALSE), 'many')
}
