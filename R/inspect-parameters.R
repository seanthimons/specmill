# Preserve where each inherited setting came from before merging defaults.
parameter_setting_sources <- function(config, defaults, entry) {
  file <- paste0(entry$file, '#')
  group <- if (is.null(entry$api)) {
    file
  } else {
    schema_location(paste0(file, '/groups'), entry$service$id)
  }
  layers <- setNames(
    list(entry$group_defaults %or% entry$service$defaults),
    paste0(group, '/defaults')
  )
  if (!is.null(entry$api)) {
    layers[[paste0(file, '/defaults')]] <- entry$api_defaults
  }
  layers[[paste0(config, '#/defaults')]] <- defaults
  list(
    group = group,
    layers = layers,
    ranks = c(3L, if (!is.null(entry$api)) 2L, 1L)
  )
}

parameter_layers <- function(service, key) {
  sources <- service$setting_sources
  operation <- schema_location(paste0(sources$group, '/operations'), key)
  c(setNames(list(service$operations[[key]]), operation), sources$layers)
}

parameter_origin <- function(service, key, path, fallback = 'none') {
  layers <- parameter_layers(service, key)
  for (label in names(layers)) {
    at <- layers[[label]]
    for (part in head(path, -1L)) {
      at <- at[[part]]
    }
    if (tail(path, 1L) %in% names(at)) {
      return(Reduce(schema_location, path, init = label))
    }
    # An inputs map replaces the complete inherited interface.
    if (path[[1L]] == 'inputs' && 'inputs' %in% names(layers[[label]])) {
      break
    }
  }
  fallback
}

# Build typed columns once. List columns preserve NULL, vectors and structured values.
parameter_use_table <- function(records) {
  text <- function(field) {
    vapply(
      records,
      function(x) x[[field]] %or% NA_character_,
      character(1),
      USE.NAMES = FALSE
    )
  }
  flag <- function(field) {
    vapply(
      records,
      function(x) x[[field]] %or% NA,
      logical(1),
      USE.NAMES = FALSE
    )
  }
  result <- data.frame(
    parameter_id = text('parameter_id'),
    use_id = text('use_id'),
    operation_id = text('operation_id'),
    wire_location = text('wire_location'),
    wire_name = text('wire_name'),
    style = text('style'),
    explode = flag('explode'),
    allow_empty_value = flag('allow_empty_value'),
    api = text('api'),
    service = text('service'),
    source = text('source'),
    source_location = text('source_location'),
    method = text('method'),
    path = text('path'),
    wrapper = text('wrapper'),
    location = text('location'),
    name = text('name'),
    public_name = text('public_name'),
    status = text('status'),
    type = text('type'),
    public_type = text('public_type'),
    required = flag('required'),
    schema_required = flag('schema_required'),
    schema_declared = flag('schema_declared'),
    constraints_source = text('constraints_source'),
    description = text('description'),
    description_source = text('description_source'),
    parameter_description = text('parameter_description'),
    schema_description = text('schema_description'),
    public_name_source = text('public_name_source'),
    public_type_source = text('public_type_source'),
    required_source = text('required_source'),
    reviewed_examples_source = text('reviewed_examples_source'),
    schema_default_state = text('schema_default_state'),
    default_state = text('default_state'),
    default_source = text('default_source'),
    default_problem = text('default_problem'),
    masked_default_problem = text('masked_default_problem'),
    exclusion_source = text('exclusion_source')
  )
  for (field in c(
    'bindings',
    'constraints',
    'public_constraints',
    'enum',
    'schema_default',
    'default',
    'parameter_example',
    'schema_example',
    'parameter_examples',
    'schema_examples',
    'reviewed_examples',
    'example_evidence'
  )) {
    result[[field]] <- unname(lapply(records, '[[', field))
  }
  result$has_example <- vapply(
    result$example_evidence,
    function(evidence) {
      any(vapply(evidence, function(x) is.null(x$problem), logical(1)))
    },
    logical(1)
  )
  result <- result[
    order(result$parameter_id, result$use_id, method = 'radix'),
    ,
    drop = FALSE
  ]
  rownames(result) <- NULL
  result
}

distinct_parameters <- function(uses) {
  result <- uses[
    !duplicated(uses$parameter_id),
    c('parameter_id', 'api', 'location', 'name')
  ]
  groups <- split(
    seq_len(nrow(uses)),
    factor(uses$parameter_id, levels = result$parameter_id)
  )
  result$n_uses <- unname(lengths(groups))
  result$wrappers <- unname(lapply(groups, function(i) unique(uses$wrapper[i])))
  rownames(result) <- NULL
  result
}

parameter_state <- function(record, field) {
  if (!field %in% names(record)) {
    'absent'
  } else if (is.null(record[[field]])) {
    'null'
  } else {
    'value'
  }
}

# Report literal references to public inputs without evaluating callbacks.
# Only a single direct binding to a declared field identifies a wire name.
parameter_bindings <- function(binding, public, path) {
  if ('from' %in% names(binding)) {
    ref <- unlist(binding$from, use.names = FALSE)
    if (identical(ref, c('params', public))) {
      return(list(path))
    }
    return(list())
  }
  fields <- intersect(
    names(binding),
    c('object', 'compact_object', 'array', 'vector')
  )
  if (!length(fields)) {
    return(list())
  }
  children <- binding[[fields[[1L]]]]
  keys <- names(children) %or% as.character(seq_along(children))
  unlist(
    lapply(seq_along(children), function(i) {
      parameter_bindings(children[[i]], public, c(path, keys[[i]]))
    }),
    recursive = FALSE
  )
}

parameter_body <- function(op) {
  list(
    name = op$body_field %or% 'body',
    location = 'body',
    schema = op$body,
    required = op$body_required,
    source_location = op$body_location %or%
      op$ir_operation$body$source_location$pointer %or%
      op$ir_operation$source_location$pointer,
    example = op$body_example,
    parameter_examples = op$body_media_examples
  )
}

parameter_mapping <- function(original, policy, p, public, status) {
  unknown <- list(location = NULL, name = NULL, bindings = character())
  if (is.na(public)) {
    return(unknown)
  }
  request <- policy[['request']]
  if (is.null(request)) {
    if (p$location == 'client' || status == 'retained') {
      return(unknown)
    }
    return(list(
      location = p$location,
      name = if (p$location != 'body') p$name,
      bindings = character()
    ))
  }
  paths <- unlist(
    lapply(names(request$arguments), function(key) {
      parameter_bindings(request$arguments[[key]], public, key)
    }),
    recursive = FALSE
  )
  unknown$bindings <- vapply(
    paths,
    paste,
    character(1),
    collapse = '.',
    USE.NAMES = FALSE
  )
  if (length(paths) != 1L || status == 'retained') {
    return(unknown)
  }
  path <- paths[[1L]]
  if (identical(path, 'body') && !is.null(original$body)) {
    unknown$location <- 'body'
    unknown$raw <- parameter_body(original)
    return(unknown)
  }
  locations <- c(
    query = 'query',
    path_params = 'path',
    headers = 'header',
    cookies = 'cookie'
  )
  if (length(path) != 2L || !path[[1L]] %in% names(locations)) {
    return(unknown)
  }
  location <- locations[[path[[1L]]]]
  matched <- Find(
    function(raw) {
      identical(raw$location, location) &&
        identical(raw$name, path[[2L]])
    },
    original$parameters
  )
  if (is.null(matched)) {
    return(unknown)
  }
  list(
    location = location,
    name = matched$name,
    bindings = unknown$bindings,
    raw = matched
  )
}

parameter_use <- function(
  context,
  service,
  original,
  configured,
  p,
  public_name,
  status
) {
  api <- context$api
  identity <- paste(p$location, p$name)
  body <- p$location == 'body'
  client <- p$location == 'client'
  mapping <- parameter_mapping(
    original,
    configured$spec,
    p,
    public_name,
    status
  )
  # A native argument keeps its own declaration even when a helper sends it
  # to another field. Only explicit client inputs borrow the target schema.
  raw <- if (client) {
    mapping$raw
  } else if (body) {
    p
  } else {
    Find(
      function(x) identical(paste(x$location, x$name), identity),
      c(original$parameters, original$excluded_inputs)
    )
  }
  origin <- function(path, fallback = 'none') {
    parameter_origin(service, original$key, path, fallback)
  }
  setting <- if (body) {
    'body'
  } else if (client) {
    c(
      if (isTRUE(configured$operation$explicit_inputs)) {
        'inputs'
      } else {
        'extra_parameters'
      },
      p$name
    )
  } else {
    c('parameters', identity)
  }
  field_origin <- function(name, fallback = 'none') {
    origin(c(setting, name), fallback)
  }
  schema <- raw$validation_schema %or% raw$schema
  public_schema <- p$validation_schema %or% p$schema
  required <- isTRUE(p$public_required %or% p$required)
  policy <- configured$spec
  default_state <- parameter_state(schema, 'default')
  source <- if (default_state == 'absent') 'none' else 'schema'
  if (body) {
    default_state <- 'absent'
    source <- 'none'
  } else if ('public_default' %in% names(p)) {
    default_state <- parameter_state(p, 'public_default')
    page_field <- pagination_default_field(p, configured$operation$paginate)
    source <- if (!is.null(page_field)) {
      origin(c('pagination', page_field))
    } else if (isTRUE(p$pagination_control)) {
      origin(c('pagination', p$name), 'generated')
    } else {
      configured$parameter_sources[[identity]]$default %or%
        p$default_rule %or%
        field_origin('default')
    }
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
    body_argument_description(configured$operation %or% original)
  } else {
    p$schema$description %or% p$name
  }
  description_source <- field_origin(
    'description',
    if (body) {
      'generated'
    } else if (!is.null(schema$description) && !client) {
      'schema'
    } else {
      'name'
    }
  )
  if (isTRUE(p$pagination_control)) {
    description_source <- 'generated'
  }
  if (!is.null(docs)) {
    description <- docs
    description_source <- configured$parameter_sources[[
      identity
    ]]$description %or%
      origin(c('docs', 'parameters', public_name))
  }
  constraints <- c(
    parameter_bounds,
    'pattern',
    'format',
    'nullable',
    'additionalProperties',
    'const',
    'uniqueItems',
    'items',
    'properties',
    'required',
    'oneOf',
    'anyOf',
    'allOf',
    'not'
  )
  local <- intersect(constraints, names(public_schema))
  problem <- Find(
    function(item) {
      identical(item$parameter, p$name) && identical(item$location, p$location)
    },
    configured$default_problems
  )
  if (identical(problem$code, 'parameter_default_conflict')) {
    default_state <- 'ambiguous'
    source <- problem$configuration_setting
  }
  examples <- lapply(policy$docs$examples, function(call) {
    config_data(call[intersect(public_name, names(call))])
  })
  row <- list(
    parameter_id = paste(
      api,
      raw$location %or% p$location,
      raw$name %or% p$name
    ),
    use_id = paste(original$id, identity),
    operation_id = original$id,
    wire_location = mapping$location,
    wire_name = mapping$name,
    bindings = mapping$bindings,
    style = raw$style,
    explode = raw$explode,
    allow_empty_value = raw$allow_empty_value,
    api = api,
    service = service$id,
    source = context$source,
    source_location = raw$source_location %or% p$source_location,
    method = original$method,
    path = original$path,
    wrapper = original$name,
    location = raw$location %or% p$location,
    name = raw$name %or% p$name,
    public_name = public_name,
    public_type = p$public_type %or%
      paste(p$schema$type %or% 'unknown', collapse = '|'),
    status = if (length(configured$default_problems) && status != 'excluded') {
      'unsupported'
    } else {
      status
    },
    type = paste(schema$type %or% 'unknown', collapse = '|'),
    required = required,
    schema_required = raw$required,
    schema_declared = !is.null(raw),
    description = description,
    description_source = description_source,
    parameter_description = raw$parameter_description,
    schema_description = if (!is.null(raw)) schema$description,
    public_name_source = if (isTRUE(p$pagination_control)) {
      'generated'
    } else {
      configured$parameter_sources[[identity]]$name %or%
        field_origin(
          'name',
          if (client) origin(setting) else 'generated'
        )
    },
    public_type_source = if (isTRUE(p$pagination_control)) {
      'generated'
    } else if (!is.null(p$public_type)) {
      field_origin('type')
    } else if (client) {
      'generated'
    } else {
      'schema'
    },
    required_source = if (isTRUE(p$pagination_control)) {
      'generated'
    } else if (!is.null(p$public_env)) {
      source
    } else {
      field_origin('required', if (client) 'generated' else 'schema')
    },
    shared_example_source = configured$parameter_sources[[identity]]$example,
    reviewed_examples_source = configured$parameter_sources[[
      identity
    ]]$example %or%
      origin(c('docs', 'examples')),
    constraints = schema[intersect(constraints, names(schema))],
    public_constraints = public_schema[local],
    constraints_source = if (client && !isTRUE(p$pagination_control)) {
      origin(setting)
    } else if (client) {
      'generated'
    } else {
      'schema'
    },
    enum = schema$enum,
    schema_default = schema[['default']],
    schema_default_state = parameter_state(schema, 'default'),
    default = if (default_state == 'value') {
      if (is.null(problem)) parameter_default(p) else problem$default
    },
    default_problem = problem$reason,
    default_state = default_state,
    default_source = source,
    parameter_example = raw$example,
    parameter_examples = raw$parameter_examples,
    schema_example = if (body || !identical(original$schema_version, '2.0')) {
      schema[intersect('example', names(schema))]
    },
    schema_examples = schema[['examples']],
    reviewed_examples = examples,
    exclusion_source = if (status == 'excluded') {
      field_origin('exclude', origin('exclude_parameters'))
    }
  )
  op <- if (row$location == 'body' && !is.null(configured$operation$body)) {
    configured$operation
  } else {
    original
  }
  row$example_evidence <- parameter_example_evidence(
    row,
    p,
    raw,
    op,
    context$unknown
  )
  if (!is.null(configured$example_problems[[identity]])) {
    row$example_evidence <- c(
      row$example_evidence,
      list(configured$example_problems[[identity]])
    )
  }
  if (client && default_state == 'value') {
    row$default_problem <- parameter_candidate_problem(row$default, p, raw, op)
  }
  if (
    !is.null(raw) &&
      status != 'excluded' &&
      !is.null(schema[['default']]) &&
      source != 'schema' &&
      default_state != 'unavailable'
  ) {
    problems <- parameter_default_diagnostics(
      list(parameters = list(raw)),
      native_transport = status != 'mapped'
    )
    if (length(problems)) row$masked_default_problem <- problems[[1L]]$reason
  }
  row
}

parameter_operation_uses <- function(
  context,
  service,
  original,
  configured,
  status
) {
  op <- configured$operation %or% original
  params <- op$parameters
  public <- parameter_names(params)
  unknown <- status %in% c('unsupported', 'unresolved')
  context$unknown <- configured$unknown_examples
  add <- function(p, name, state = status) {
    parameter_use(
      context,
      service,
      original,
      configured,
      p,
      if (unknown) NA_character_ else name,
      state
    )
  }
  rows <- lapply(seq_along(params), function(i) add(params[[i]], public[[i]]))
  if (!is.null(op$body)) {
    rows[[length(rows) + 1L]] <- add(parameter_body(op), body_argument_name(op))
  }
  if (!is.null(op$paginate)) {
    descriptions <- pagination_argument_descriptions(op)
    for (name in names(descriptions)) {
      p <- list(
        name = name,
        location = 'client',
        pagination_control = TRUE,
        schema = list(
          type = if (name == 'all_pages') 'boolean' else 'integer',
          description = descriptions[[name]]
        ),
        public_default = if (name == 'all_pages') {
          TRUE
        } else {
          op$paginate$max_pages
        }
      )
      rows[[length(rows) + 1L]] <- add(p, name)
    }
  }
  filtered <- Filter(
    function(p) {
      id <- paste(p$location, p$name)
      isTRUE(configured$spec$parameters[[id]]$exclude)
    },
    original$parameters
  )
  for (p in c(filtered, original$excluded_inputs)) {
    rows[[length(rows) + 1L]] <- add(p, NA_character_, 'excluded')
  }
  rows
}

#' Inspect distinct parameters and their uses
#'
#' Review the public inputs of a local client without generating files or
#' reading credential values.
#' @param root Existing client project directory.
#' @param config Project YAML path relative to `root`.
#' @param callbacks Environment of named development callbacks, as in
#'   [load_project()]. Inspection does not run preparation or request callbacks.
#' @return A list of ordinary data frames, sorted by identity.
#'   * `parameters` groups exact names by API and location. `n_uses` counts
#'     evidence rows, including excluded parameters. `wrappers` is a list column.
#'   * `uses` joins to these rows by `parameter_id` and to routes by
#'     `operation_id`. Each `use_id` identifies one input. `location` and
#'     `name` describe the original field where known, `public_name` the
#'     R argument, and `wire_location` and `wire_name` the known binding.
#'     `bindings` records static helper references. `NA` means unknown or
#'     inapplicable. Check `status` before treating a use as a public argument.
#'   * `operations` includes the selection status and reason for each
#'     service and route, including excluded routes and parsing failures
#'     with no reliable input records.
#'   * `parameter_rules` compares the optional catalogue with the last
#'     wrapper apply. Each row identifies the rule, field, status and change.
#'     Compare `value` and `source` with `effective`, `effective_source`,
#'     `previous` and `previous_source`. For query defaults, `previous_state`
#'     and `effective_state` distinguish explicit null, omission and values.
#'     `impact` separates changes to omitted requests (`request`) from
#'     `documentation`, `example`, `unchanged`, `removed`, `unmatched` and
#'     `blocked` outcomes. Inspect the `causes` list column for each default.
#'     `masked` identifies a changed upstream default hidden by policy.
#'     Compare `previous_schema_default` with `schema_default` and their
#'     `_state` columns, `previous_constraints` with `constraints`,
#'     `previous_serialization` with `serialization`, and the prior and
#'     current scope, type and requiredness.
#'     `blocked` flags changes that prevent apply and check.
#'     A removed or unmatched rule may have
#'     no current use. See the [catalogue guide](https://seanthimons.github.io/specmill/articles/maintenance.html#share-parameter-descriptions).
#'   * `public_renames` separates proposed R argument names from other
#'     catalogue changes. Compare `previous_formals` and `proposed_formals`
#'     with `wire_location` and `wire_name`. Review `impact`, `dependencies`,
#'     `blocked`, `reason` and `migration` before changing named calls.
#'     A removed approval can also break callers. Check the fallback name.
#'   * `conflicts` lists different declarations within each `parameter_id`.
#'     Rows with the same `field`, `layer` and `variant` within a parameter
#'     agree. Compare the typed `value` and its `state` in the schema and
#'     effective interface. `overridden` marks local policy on that field.
#'   * `missing` lists absent or placeholder descriptions and examples,
#'     individual invalid values and external examples that were not read.
#'     An invalid upstream default hidden by local policy is `masked_invalid`.
#'   * `overrides` lists explicit public names, types, constraints, requiredness,
#'     exclusions, descriptions, examples and defaults with their
#'     `evidence_source`.
#'     Compare `upstream` and `value` with their states. Each view joins to
#'     `uses` by `use_id`. An empty view retains its columns.
#' @details
#' For flat projects the package (or `default`) identifies the API. For nested
#' projects the API name and service (group ID) come from the API file.
#' `source` is project-relative. `source_location` identifies schema evidence,
#' using the operation pointer if the importer provides no specific body pointer.
#' Configuration sources use a relative file and a JSON Pointer within its YAML.
#' A schema or generated fallback is labelled separately.
#'
#' `type`, `schema_required`, `constraints`, `enum`, `parameter_description`,
#' `schema_description`, and `schema_default` retain upstream evidence.
#' `schema_declared` is false for client-only inputs. `public_type`,
#' `public_constraints`, `required`, `description` and `default` describe the
#' configured interface. For direct mappings, review both the local constraints
#' and the original target. The list columns preserve types. `schema_default_state`
#' distinguishes `absent`, `null` and `value`. `default_state` distinguishes
#' `required`, `omitted` (implicit NULL), `null` (explicit NULL), `value`,
#' `environment` and `unavailable`. A value can be false, zero or empty.
#' `parameter_example` and `schema_example` retain a named `example` entry
#' when present, including an explicit null. Plural examples are kept separately.
#' `reviewed_examples` preserves one input map per documentation call, including
#' empty maps where that argument was omitted. No example becomes a default.
#' For a [shared call](https://seanthimons.github.io/specmill/articles/maintenance.html#share-example-values),
#' `reviewed_examples_source` points to each argument's rule or inline evidence.
#' Incomplete calls appear in `parameter_rules` with reasons. Credential and
#' unmatched example rules withhold their values.
#' A [shared query default](https://seanthimons.github.io/specmill/articles/maintenance.html#share-query-defaults)
#' applies only to optional query parameters. `parameter_rules` compares
#' it with the last applied wrapper, even on a first match. For a new use
#' or a client without that history, the comparison starts from the local
#' or schema default. A rule can set an explicit
#' null to omit the field or supply a value such as zero or false.
#' [Review defaults after an update](https://seanthimons.github.io/specmill/articles/maintenance.html#review-defaults-after-a-schema-update).
#' Earlier manifests may lack upstream bounds or defaults behind local
#' exceptions. Unknown prior values are left blank until a reviewed apply.
#' Equally specific conflicting defaults have state `ambiguous` and no winner.
#' `example_evidence` records each reviewed and inline candidate with its
#' source and any validation problem. `has_example` means at least one
#' usable value was declared. A declared default, an enum member and a
#' synthesized test value do not count as explicit examples. Plural examples
#' still require review before choosing one. No external example is fetched.
#' A [public name preview](https://seanthimons.github.io/specmill/articles/maintenance.html#preview-public-argument-names)
#' compares with definitions on disk. Existing wrappers may have released
#' callers even when no release history is available. The dependency review
#' reads local R syntax and configuration without executing client code.
#' The `uses` table shows the effective public argument and its source.
#' [Apply a reviewed name](https://seanthimons.github.io/specmill/articles/maintenance.html#apply-a-public-argument-rename)
#' after migrating client-owned references. Generated calls use the public
#' name while the transport keeps the original API spelling and location.
#' Paging controls are client inputs. Invalid defaults keep their declared
#' value and public name for review, with the validation reason in
#' `default_problem`. A default rejected by generation also marks the operation
#' `unsupported`. Unknown names in documentation examples appear in the
#' operation's `reason`. Stale references to a renamed field also appear in
#' `missing` with the original YAML pointer.
#' Matching routes from multiple sources have one set of uses. The
#' `operations` table keeps the individual source records.
#'
#' This is a review of configured declarations. Preparation callbacks, manual
#' implementations, hook behavior and actual request bytes require independent
#' verification. See the [maintenance guide](https://seanthimons.github.io/specmill/articles/maintenance.html#inspect-parameters).
#' @examples
#' \dontrun{
#' inventory <- inspect_parameters('path/to/client')
#' subset(inventory$uses, location == 'query' & name == 'limit')
#' subset(inventory$conflicts, field == 'default' & layer == 'schema')
#' subset(inventory$missing, problem == 'invalid')
#' }
#' @seealso [inspect_client()], [generate_client()]
#' @export
inspect_parameters <- function(
  root,
  config = 'specmill.yml',
  callbacks = new.env(parent = emptyenv())
) {
  project <- load_project(root, config, callbacks)
  history <- parameter_rule_history(project)
  records <- operations <- rule_records <- inventory <- list()
  selected_names <- character()
  for (service in project$services) {
    parsed <- read_service_operations(service)
    inventory <- c(inventory, parsed$inventory)
    history <- inspect_rule_deferrals(history, parsed$inventory, project$root)
    selected_names <- c(
      selected_names,
      vapply(parsed$operations, `[[`, character(1), 'name')
    )
    available <- c(parsed$operations, parsed$unsupported_operations)
    ids <- vapply(available, `[[`, character(1), 'id')
    api <- service$policy$api %or% project$package %or% 'default'
    relative <- function(path) substring(path, nchar(project$root) + 2L)
    for (record in parsed$inventory) {
      index <- match(record$id, ids)
      original <- if (!is.na(index) && record$status != 'excluded') {
        available[[index]]
      }
      configured <- NULL
      status <- record$status
      reason <- record$reason %or% ''
      if (!is.null(original) && status != 'unsupported') {
        configured <- inspect_parameter_configuration(
          original,
          service,
          history
        )
        if (!is.null(service$prepare)) {
          status <- 'unresolved'
          reason <- 'Preparation callback not executed'
        } else if (identical(configured$spec$implementation, 'existing')) {
          status <- 'retained'
        } else {
          if (!is.null(configured$spec[['request']])) {
            status <- 'mapped'
          }
          configured$operation$paginate <- pagination_settings(
            configured$operation,
            configured$spec[['pagination']],
            service$operations[[original$key]][['pagination']]
          )
          configured$operation <- apply_pagination_defaults(
            configured$operation
          )
          configured$default_problems <- parameter_default_diagnostics(
            configured$operation,
            native_transport = status != 'mapped',
            rules = configured$parameter_rules
          )
          if (length(configured$default_problems)) {
            reason <- paste(
              vapply(configured$default_problems, `[[`, character(1), 'reason'),
              collapse = '; '
            )
          }
        }
      }
      if (!is.null(configured$spec$docs$examples) && status != 'unresolved') {
        op <- configured$operation
        public <- c(
          parameter_names(op$parameters),
          if (!is.null(op$body)) body_argument_name(op),
          if (!is.null(op$paginate)) names(pagination_argument_descriptions(op))
        )
        configured$unknown_examples <- lapply(
          configured$spec$docs$examples,
          function(call) {
            config_data(call[setdiff(names(call), public)])
          }
        )
        unknown <- unique(unlist(lapply(configured$unknown_examples, names)))
        if (length(unknown)) {
          reason <- paste(
            c(
              if (nzchar(reason)) reason,
              paste(
                'docs example names unknown arguments:',
                paste(unknown, collapse = ', ')
              )
            ),
            collapse = '; '
          )
        }
      }
      operations[[length(operations) + 1L]] <- data.frame(
        operation_id = record$id,
        api = api,
        service = service$id,
        source = relative(record$source),
        method = record$method %or% NA_character_,
        path = record$path %or% NA_character_,
        wrapper = original$name %or% NA_character_,
        status = if (length(configured$default_problems)) {
          'unsupported'
        } else {
          status
        },
        reason = reason
      )
      # A merged operation has one interface and may have multiple sources.
      if (is.null(original) || !is.null(records[[original$id]])) {
        next
      }
      if (!is.null(configured) && !original$id %in% history$held) {
        rule_records <- c(
          rule_records,
          operation_rule_records(
            configured,
            service,
            history$applied,
            configured$default_problems
          )
        )
      }
      records[[original$id]] <- parameter_operation_uses(
        list(api = api, source = relative(original$source)),
        service,
        original,
        configured,
        status
      )
    }
  }
  if (anyDuplicated(tolower(selected_names))) {
    stop('Operation names collide across services (including case)')
  }
  uses <- parameter_use_table(unlist(
    records,
    recursive = FALSE,
    use.names = FALSE
  ))
  routes <- if (length(operations)) {
    do.call(rbind, operations)
  } else {
    data.frame(
      operation_id = character(),
      api = character(),
      service = character(),
      source = character(),
      method = character(),
      path = character(),
      wrapper = character(),
      status = character(),
      reason = character()
    )
  }
  routes <- routes[
    order(routes$operation_id, routes$source, method = 'radix'),
    ,
    drop = FALSE
  ]
  rownames(routes) <- NULL
  rule_snapshot <- parameter_rule_snapshot(
    project$parameter_rules,
    rule_records,
    history$manifest,
    history$held,
    public_name_context(project$root, history$manifest, callbacks),
    inventory
  )
  c(
    list(
      parameters = distinct_parameters(uses),
      uses = uses,
      operations = routes,
      parameter_rules = rule_snapshot$report,
      public_renames = rule_snapshot$public_renames
    ),
    parameter_review(uses)
  )
}
