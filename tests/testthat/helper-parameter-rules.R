# Keep the reviewed file under apis/ so it is excluded from client builds.
write_parameter_rules <- function(root, rules, file = 'apis/parameters.yml') {
  project <- file.path(root, 'specmill.yml')
  if (!any(startsWith(readLines(project), 'parameters_file:'))) {
    cat(
      'parameters_file: ',
      file,
      '\n',
      sep = '',
      file = project,
      append = TRUE
    )
  }
  yaml::write_yaml(list(rules = rules), file.path(root, file))
}

lookup_rule <- function(description = 'Maximum number of matching concepts.') {
  list(
    scope = list(api = 'mesh', group = 'lookup'),
    location = 'query',
    names = list('limit'),
    type = 'integer',
    required = FALSE,
    description = description
  )
}

parameter_policy_file <- function(root, group = 'lookup') {
  file.path(root, 'apis', paste0(group, '.yml'))
}

read_parameter_policy <- function(file) {
  yaml::read_yaml(file, handlers = list(seq = function(x) x))
}

parameter_client_env <- function(root) {
  client <- new.env(parent = baseenv())
  for (file in list.files(
    file.path(root, 'R'),
    pattern = '[.]R$',
    full.names = TRUE
  )) {
    sys.source(file, client)
  }
  client
}

parameter_generate <- function(root, mode) {
  specmill::generate_client(root, config = 'specmill.yml', mode = mode)
}

parameter_schema_edit <- function(root, edit) {
  file <- file.path(root, 'schema/openapi.json')
  schema <- jsonlite::read_json(file)
  jsonlite::write_json(edit(schema), file, auto_unbox = TRUE, null = 'null')
}

parameter_two_apis <- function(root) {
  doc <- jsonlite::read_json(test_path(
    'fixtures',
    'parameters',
    'mesh.swagger.json'
  ))
  for (id in c('east', 'west')) {
    doc$info$title <- paste(id, 'API')
    doc$host <- paste0(id, '.example.invalid')
    jsonlite::write_json(
      doc,
      file.path(root, paste0(id, '.json')),
      auto_unbox = TRUE
    )
  }
  parameter_client(root, specmill::configure_apis(root, review = FALSE), 'many')
}
