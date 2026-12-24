# Parameter and body declarations from specmill-schemas af23ee7,
# base/specmill-testing/chemi-descriptors-prod.json. The server, group
# and response metadata are local. Never call the service.
descriptor_client <- function(root, alias = FALSE) {
  path <- test_path('fixtures', 'parameters', 'descriptors.openapi.json')
  if (alias) {
    doc <- jsonlite::read_json(path)
    other <- doc$paths[['/api/descriptors']]$get
    other$operationId <- 'lookupDescriptors'
    other$parameters[[1L]]$name <- 'query'
    doc$paths[['/api/lookup']] <- list(get = other)
    path <- tempfile(fileext = '.json')
    on.exit(unlink(path))
    jsonlite::write_json(doc, path, auto_unbox = TRUE, null = 'null')
  }
  parameter_client(root, path, 'chem')
}

descriptor_rules <- function(location = 'query') {
  rule <- function(names, example) {
    list(
      scope = list(api = 'chem', group = 'descriptors'),
      location = location,
      names = as.list(names),
      type = 'string',
      required = TRUE,
      example = example
    )
  }
  list(
    structure = rule(c('smiles', 'query'), 'CCO'),
    engine = rule('type', 'rdkit')
  )
}

descriptor_policy <- function(root, operations = list(), scenarios = NULL) {
  policy <- parameter_policy_file(root, 'descriptors')
  cfg <- read_parameter_policy(policy)
  if (length(operations)) {
    cfg$operations <- operations
  }
  if (!is.null(scenarios)) {
    cfg$testing <- list(file = 'tests/testthat/fixtures/testing.yml')
    file <- file.path(root, cfg$testing$file)
    dir.create(dirname(file), recursive = TRUE, showWarnings = FALSE)
    yaml::write_yaml(list(scenarios = scenarios), file)
  }
  yaml::write_yaml(cfg, policy)
}

descriptor_help <- function(root, wrapper) {
  readLines(file.path(root, 'man', paste0(wrapper, '.Rd')))
}

# Model the public descriptors and descriptors_bulk inputs explicitly.
# The second call assembles a JSON body from two client-owned formals.
descriptor_mappings <- function() {
  arg <- list(type = 'character', required = TRUE)
  ref <- function(name) list(from = list('params', name))
  binding <- function(method, query, body) {
    list(
      arguments = list(
        method = list(value = method),
        path = list(value = '/api/descriptors'),
        path_params = list(value = setNames(list(), character())),
        query = query,
        body = body
      )
    )
  }
  list(
    'GET /api/descriptors' = list(
      inputs = list(smiles = arg, type = arg),
      request = binding(
        'GET',
        list(object = list(smiles = ref('smiles'), type = ref('type'))),
        list(value = NULL)
      )
    ),
    'POST /api/descriptors' = list(
      inputs = list(query = arg, type = arg),
      request = binding(
        'POST',
        list(value = setNames(list(), character())),
        list(
          object = list(
            chemicals = list(array = list(ref('query'))),
            type = ref('type')
          )
        )
      )
    )
  )
}
