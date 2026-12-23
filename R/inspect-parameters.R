# Preserve where each inherited setting came from before merging defaults.
parameter_setting_sources <- function(config, defaults, entry) {
  file <- paste0(entry$file, '#')
  group <- if (is.null(entry$api)) file else schema_location(paste0(file, '/groups'), entry$service$id)
  layers <- list()
  layers[[paste0(group, '/defaults')]] <- entry$group_defaults %or% entry$service$defaults
  if (!is.null(entry$api)) layers[[paste0(file, '/defaults')]] <- entry$api_defaults
  layers[[paste0(config, '#/defaults')]] <- defaults
  list(group = group, layers = layers)
}

parameter_origin <- function(service, key, path, fallback = 'none') {
  sources <- service$setting_sources
  layers <- sources$layers
  operation <- schema_location(paste0(sources$group, '/operations'), key)
  layers <- c(setNames(list(service$operations[[key]]), operation), layers)
  for (label in names(layers)) {
    at <- layers[[label]]
    for (part in head(path, -1L)) at <- at[[part]]
    if (tail(path, 1L) %in% names(at)) {
      return(Reduce(schema_location, path, init = label))
    }
  }
  fallback
}

# Build typed columns once. List columns preserve NULL, vectors and structured values.
parameter_use_table <- function(records) {
  text <- function(field) vapply(records, function(x) x[[field]] %or% NA_character_, character(1), USE.NAMES = FALSE)
  flag <- function(field) vapply(records, function(x) x[[field]] %or% NA, logical(1), USE.NAMES = FALSE)
  result <- data.frame(
    parameter_id = text('parameter_id'), use_id = text('use_id'),
    api = text('api'), service = text('service'), source = text('source'),
    source_location = text('source_location'), method = text('method'), path = text('path'),
    wrapper = text('wrapper'), location = text('location'), name = text('name'),
    public_name = text('public_name'), status = text('status'),
    type = text('type'), required = flag('required'), schema_required = flag('schema_required'),
    description = text('description'), description_source = text('description_source'),
    parameter_description = text('parameter_description'), schema_description = text('schema_description'),
    public_name_source = text('public_name_source'), required_source = text('required_source'),
    reviewed_examples_source = text('reviewed_examples_source'),
    schema_default_state = text('schema_default_state'),
    default_state = text('default_state'), default_source = text('default_source')
  )
  for (field in c('constraints','enum','schema_default','default','parameter_example',
                  'schema_example','parameter_examples','schema_examples','reviewed_examples')) {
    result[[field]] <- unname(lapply(records, '[[', field))
  }
  result <- result[order(result$parameter_id, result$use_id, method = 'radix'), , drop = FALSE]
  rownames(result) <- NULL
  result
}

distinct_parameters <- function(uses) {
  result <- uses[!duplicated(uses$parameter_id), c('parameter_id', 'api', 'location', 'name')]
  groups <- split(seq_len(nrow(uses)), factor(uses$parameter_id, levels = result$parameter_id))
  result$n_uses <- unname(lengths(groups))
  result$wrappers <- unname(lapply(groups, function(i) unique(uses$wrapper[i])))
  rownames(result) <- NULL
  result
}

parameter_state <- function(record, field) {
  if (!field %in% names(record)) 'absent' else if (is.null(record[[field]])) 'null' else 'value'
}

parameter_use <- function(project, service, original, configured, p, public_name, status) {
  api <- service$policy$api %or% project$package %or% 'default'
  identity <- paste(p$location, p$name)
  body <- p$location == 'body'
  client <- p$location == 'client'
  raw <- if (body) p else Find(function(x) identical(paste(x$location, x$name), identity),
                                c(original$parameters, original$excluded_inputs))
  origin <- function(path, fallback = 'none') parameter_origin(service, original$key, path, fallback)
  setting <- if (body) 'body' else if (client) {
    c(if (isTRUE(configured$operation$explicit_inputs)) 'inputs' else 'extra_parameters', p$name)
  } else c('parameters', identity)
  field_origin <- function(name, fallback = 'none') origin(c(setting, name), fallback)
  schema <- raw$validation_schema %or% raw$schema %or% p$schema
  required <- isTRUE(p$public_required %or% p$required)
  policy <- configured$spec
  default_state <- parameter_state(schema, 'default')
  source <- if (default_state == 'absent') 'none' else 'schema'
  if (body) {
    default_state <- 'absent'
    source <- 'none'
  } else if ('public_default' %in% names(p)) {
    default_state <- parameter_state(p, 'public_default')
    source <- field_origin('default')
    if (client && source == 'none') default_state <- 'absent'
  }
  if (!is.null(p$public_env)) {
    default_state <- 'environment'
    source <- field_origin('env')
  } else if (required) {
    default_state <- 'required'
    source <- 'none'
  } else if (default_state == 'absent') {
    default_state <- 'omitted'
  }
  if (status %in% c('excluded', 'unsupported', 'unresolved')) {
    default_state <- 'unavailable'
    source <- 'none'
    required <- NA
  }
  docs <- if (!is.na(public_name)) policy$docs$parameters[[public_name]]
  description <- if (body) {
    configured$operation$body_description %or% 'Request body.'
  } else p$schema$description %or% p$name
  description_source <- field_origin('description', if (body) 'generated' else if (!is.null(schema$description) && !client) 'schema' else 'name')
  if (!is.null(docs)) {
    description <- docs
    description_source <- origin(c('docs', 'parameters', public_name))
  }
  constraints <- c('minimum','maximum','exclusiveMinimum','exclusiveMaximum','multipleOf',
                   'minLength','maxLength','pattern','format','nullable','minItems','maxItems',
                   'uniqueItems','items','properties','required','oneOf','anyOf','allOf','not')
  examples <- lapply(policy$docs$examples, function(call) call[intersect(public_name, names(call))])
  list(
    parameter_id = paste(api, identity), use_id = paste(original$id, identity),
    api = api, service = service$id, source = substring(original$source, nchar(project$root) + 2L),
    source_location = p$source_location, method = original$method, path = original$path,
    wrapper = original$name, location = p$location, name = p$name, public_name = public_name,
    status = status, type = paste(schema$type %or% 'unknown', collapse = '|'),
    required = required, schema_required = raw$required,
    description = description, description_source = description_source,
    parameter_description = raw$parameter_description,
    schema_description = if (!client) schema$description,
    public_name_source = field_origin('name', if (client) origin(setting) else 'generated'),
    required_source = if (!is.null(p$public_env)) source else field_origin('required', if (client) origin(setting) else 'schema'),
    reviewed_examples_source = origin(c('docs','examples')),
    constraints = schema[intersect(constraints,names(schema))],
    enum = schema$enum, schema_default = schema[['default']],
    schema_default_state = parameter_state(schema,'default'),
    default = if (default_state == 'value') parameter_default(p),
    default_state = default_state, default_source = source,
    parameter_example = raw$example, parameter_examples = raw$parameter_examples,
    schema_example = if (body || !identical(original$schema_version, '2.0')) schema[intersect('example', names(schema))],
    schema_examples = schema[['examples']],
    reviewed_examples = examples
  )
}

#' Inspect distinct parameters and their uses
#'
#' Review the public inputs of a local client without generating files or
#' reading credential values.
#' @inheritParams inspect_client
#' @return A list of ordinary data frames. `parameters` groups exact names by
#'   API and location and includes use counts and wrapper names. `uses` links
#'   each field to its operation, source, public name, constraints and evidence.
#' @seealso [inspect_client()], [generate_client()]
#' @export
inspect_parameters <- function(root, config = 'specmill.yml', callbacks = new.env(parent = emptyenv())) {
  project <- load_project(root, config, callbacks)
  records <- list()
  for (service in project$services) {
    parsed <- read_service_operations(service)
    for (original in parsed$operations) {
      configured <- configure_operation(original, service)
      params <- configured$operation$parameters
      public <- parameter_names(params)
      add <- function(p, name, status = 'selected') {
        records[[length(records)+1L]] <<- parameter_use(
          project, service, original, configured, p, name, status
        )
      }
      for (i in seq_along(params)) add(params[[i]], public[[i]])
      op <- configured$operation
      if (!is.null(op$body)) {
        body <- list(name = op$body_field %or% 'body', location = 'body', schema = op$body,
                     required = op$body_required, source_location = op$body_location, example = op$body_example)
        add(body, body_argument_name(op))
      }
      for (p in c(original$parameters, original$excluded_inputs)) {
        id <- paste(p$location, p$name)
        if (isTRUE(configured$spec$parameters[[id]]$exclude) || p$name %in% original$excluded_parameters) {
          add(p, NA_character_, 'excluded')
        }
      }
    }
  }
  uses <- parameter_use_table(records)
  list(parameters = distinct_parameters(uses), uses = uses)
}
