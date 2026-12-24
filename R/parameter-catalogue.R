parameter_scalar_types <- c('boolean', 'integer', 'number', 'string')

# A catalogue becomes active only when the project explicitly names its file.
# Stable IDs and original wire names survive wrapper and argument renames.
read_parameter_rules <- function(root, file) {
  path <- project_path(root, config_string(file, 'parameters_file'))
  if (!file.exists(path)) {
    stop('Missing parameters_file: ', file)
  }
  policy <- read_config_yaml(path)
  config_fields(policy, 'rules', file)
  config_fields(policy$rules, names(policy$rules), paste0(file, '#/rules'))
  ids <- sort(as.character(names(policy$rules)), method = 'radix')
  setNames(
    lapply(ids, function(id) {
      at <- schema_location(paste0(file, '#/rules'), id)
      if (!grepl('^[A-Za-z][A-Za-z0-9_.-]*$', id)) {
        stop(at, ': expected a stable rule ID starting with a letter')
      }
      rule <- policy$rules[[id]]
      config_fields(
        rule,
        c(
          'scope',
          'location',
          'names',
          'type',
          'items',
          'required',
          'description',
          'example',
          'default',
          'public_name'
        ),
        at
      )
      scope <- rule$scope
      if (identical(scope, 'project')) {
        scope <- list()
      } else {
        config_fields(scope, c('api', 'group'), paste0(at, '/scope'))
        config_string(scope$api, paste0(at, '/scope/api'))
        if ('group' %in% names(scope)) {
          config_string(scope$group, paste0(at, '/scope/group'))
        }
      }
      location <- config_string(rule$location, paste0(at, '/location'))
      if (!location %in% c('query', 'path', 'header', 'cookie', 'client')) {
        stop(at, '/location must be query, path, header, cookie or client')
      }
      fields <- config_sequence(rule$names, paste0(at, '/names'))
      if (!length(fields) || anyDuplicated(fields)) {
        stop(at, '/names needs one or more distinct original field names')
      }
      type <- config_string(rule$type, paste0(at, '/type'))
      if (!type %in% c(parameter_scalar_types, 'array')) {
        stop(at, '/type must be a scalar type or array')
      }
      if (type == 'array') {
        config_fields(rule$items, 'type', paste0(at, '/items'))
        item <- config_string(rule$items$type, paste0(at, '/items/type'))
        if (!item %in% parameter_scalar_types) {
          stop(at, '/items/type must be a scalar type')
        }
      } else if ('items' %in% names(rule)) {
        stop(at, '/items requires type array')
      }
      if (
        'required' %in%
          names(rule) &&
          !identical(rule$required, TRUE) &&
          !identical(rule$required, FALSE)
      ) {
        stop(at, '/required must be true or false')
      }
      values <- config_data(rule[intersect(
        c('description', 'example', 'default', 'public_name'),
        names(rule)
      )])
      if (!length(values)) {
        stop(at, ': supply a description, example, default or public_name')
      }
      if (location == 'client' && !identical(names(values), 'example')) {
        stop(at, '/location client supports example only')
      }
      if (
        'public_name' %in%
          names(values) &&
          (!is.character(values$public_name) ||
            length(values$public_name) != 1L)
      ) {
        stop(at, '/public_name must be a single string')
      }
      if (
        'default' %in%
          names(values) &&
          (location != 'query' || isTRUE(rule$required))
      ) {
        stop(at, '/default is only available for optional query parameters')
      }
      if ('description' %in% names(values)) {
        text <- config_string(values$description, paste0(at, '/description'))
        if (!nzchar(trimws(text))) stop(at, '/description must contain text')
      }
      list(
        id = id,
        at = at,
        rank = 1L + length(scope),
        api = scope$api,
        group = scope$group,
        location = location,
        names = fields,
        type = type,
        items = rule$items,
        required = rule$required,
        fields = values
      )
    }),
    ids
  )
}

parameter_rules_for_service <- function(rules, api, group) {
  Filter(
    function(rule) {
      (is.null(rule$api) || identical(rule$api, api)) &&
        (is.null(rule$group) || identical(rule$group, group))
    },
    rules
  )
}

# YAML distinguishes a scalar from a sequence even when the latter would
# become a length-one vector in R. Check the shape before vector conversion.
parameter_rule_shape_problem <- function(value, p) {
  if (
    !is.null(value) &&
      (is.list(value) != identical(p$schema$type, 'array') ||
        !is.null(names(value)))
  ) {
    return('Expected a matching scalar or sequence')
  }
  # R vectors have no NULL element. Flattening one here would silently
  # shorten the request even if the schema permits nullable array items.
  if (is.list(value) && any(vapply(value, is.null, logical(1)))) {
    return('A parameter vector cannot represent a null element')
  }
  NULL
}

parameter_rule_mismatch <- function(rule, p, field = NULL) {
  schema <- p$validation_schema %or% p$schema
  if (!identical(schema$type, rule$type)) {
    return(paste(
      'Expected',
      rule$type,
      'but found',
      paste(schema$type %or% 'unknown', collapse = '|')
    ))
  }
  if (any(c('oneOf', 'anyOf', 'allOf', 'not') %in% names(schema))) {
    return('Composed input needs individual review')
  }
  if (
    rule$type == 'array' &&
      (!identical(rule$items$type, schema$items$type) ||
        any(c('oneOf', 'anyOf', 'allOf', 'not') %in% names(schema$items)))
  ) {
    return(paste('Expected array items of type', rule$items$type))
  }
  if (
    !is.null(rule$required) && !identical(isTRUE(p$required), rule$required)
  ) {
    return('Requiredness differs from the approved rule')
  }
  if (identical(field, 'default') && isTRUE(p$required)) {
    return('Only optional query parameters can inherit a default')
  }
  NULL
}

# Walk the actual layers before merge_settings() erases their boundaries.
# Local YAML wins ties at the same scope. More specific policy wins by field.
parameter_local_policy <- function(service, key, identity, public, field) {
  layers <- parameter_layers(service, key)
  for (i in seq_along(layers)) {
    layer <- layers[[i]]
    settings <- layer$parameters[[identity]]
    described <- intersect(public, names(layer$docs$parameters))
    if (field == 'description' && length(described)) {
      path <- c('docs', 'parameters', described[[1L]])
      value <- layer$docs$parameters[[described[[1L]]]]
    } else if (field %in% names(settings)) {
      path <- c('parameters', identity, field)
      value <- config_data(settings[[field]])
    } else {
      next
    }
    return(list(
      rank = c(4L, service$setting_sources$ranks)[[i]],
      source = Reduce(schema_location, path, init = names(layers)[[i]]),
      value = value
    ))
  }
  NULL
}

parameter_rule_choice <- function(rules, field, where, local) {
  ranks <- vapply(rules, `[[`, integer(1), 'rank')
  if (!is.null(local) && local$rank >= max(ranks)) {
    return(local)
  }
  top <- rules[ranks == max(ranks)]
  first <- top[[1L]]
  if (
    any(vapply(
      top,
      function(x) !identical(x$fields[[field]], first$fields[[field]]),
      logical(1)
    ))
  ) {
    sources <- vapply(
      top,
      function(x) schema_location(x$at, field),
      character(1)
    )
    if (field %in% c('example', 'public_name', 'default')) {
      at <- paste(sources, collapse = ', ')
      return(list(
        problem = 'ambiguous',
        reason = at,
        source = at,
        competing = names(top)
      ))
    }
    stop(
      'Conflicting parameter rules for ',
      where,
      ' (',
      field,
      '): ',
      paste(sources, collapse = ', ')
    )
  }
  list(
    id = first$id,
    rank = first$rank,
    source = schema_location(first$at, field),
    value = first$fields[[field]]
  )
}

parameter_rule_record <- function(
  rule,
  field,
  op,
  api,
  p,
  public,
  status,
  reason,
  choice
) {
  list(
    rule_id = rule$id,
    field = field,
    source = schema_location(rule$at, field),
    api = api,
    service = op$service,
    operation_id = op$id,
    use_id = paste(op$id, p$location, p$name),
    method = op$method,
    path = op$path,
    wrapper = op$name,
    location = p$location,
    name = p$name,
    public_name = public,
    type = paste(p$schema$type %or% 'unknown', collapse = '|'),
    required = isTRUE(p$required),
    status = status,
    reason = reason,
    value = rule$fields[[field]],
    effective = choice$value,
    effective_source = choice$source
  )
}

# A changed rule ID must not hide an active selector for a lost input.
matching_parameter_rules <- function(service, field, p) {
  Filter(
    function(rule) {
      field %in%
        names(rule$fields) &&
        identical(rule$location, p$location) &&
        p$name %in% rule$names
    },
    service$parameter_rules
  )
}

# Filter at field level. A more specific description has no authority
# over independently reviewed examples on the same parameter.
parameter_rule_targets <- function(op, declared, service, field) {
  public <- parameter_names(op$parameters)
  identity <- function(p) paste(p$location, p$name)
  inputs <- vapply(op$parameters, identity, character(1))
  api <- service$policy$api %or% service$package %or% 'default'
  if (field == 'example') {
    client <- Filter(function(p) p$location == 'client', op$parameters)
    declared <- c(declared, client)
  }
  targets <- list()
  for (p in declared) {
    if (p$location == 'client') {
      p$required <- isTRUE(p$public_required)
    }
    rules <- matching_parameter_rules(service, field, p)
    if (!length(rules)) {
      next
    }
    key <- identity(p)
    i <- match(key, inputs)
    argument <- if (!is.na(i)) public[[i]]
    problems <- lapply(rules, parameter_rule_mismatch, p = p, field = field)
    unavailable <- if (isTRUE(op$explicit_inputs) && p$location != 'client') {
      'Explicit public interface'
    } else if (is.na(i)) {
      'Excluded input'
    } else if (!is.null(service$prepare)) {
      'Preparation callback needs individual review'
    }
    targets[[key]] <- list(
      key = key,
      api = api,
      field = field,
      parameter = p,
      index = i,
      argument = argument,
      rules = rules,
      eligible = rules[lengths(problems) == 0L],
      problems = problems,
      unavailable = unavailable
    )
  }
  targets
}

parameter_rule_records <- function(op, target, winner) {
  records <- list()
  selected <- c(winner$id, winner$competing)
  for (id in names(target$rules)) {
    problem <- target$problems[[id]]
    status <- if (!is.null(problem)) {
      'incompatible'
    } else if (!is.null(winner$problem) && id %in% selected) {
      winner$problem
    } else if (!is.null(target$unavailable) || !length(selected)) {
      'exception'
    } else if (!identical(id, winner$id)) {
      'shadowed'
    } else {
      'inherited'
    }
    reason <- problem %or%
      target$unavailable %or%
      (if (identical(status, winner$problem)) winner$reason) %or%
      switch(
        status,
        exception = 'Local policy',
        shadowed = 'Another rule takes precedence',
        ''
      )
    records[[length(records) + 1L]] <- parameter_rule_record(
      target$rules[[id]],
      target$field,
      op,
      target$api,
      target$parameter,
      target$argument,
      status,
      reason,
      winner
    )
  }
  records
}

apply_parameter_rules <- function(configured, declared, service) {
  op <- configured$operation
  aliases <- configured$spec$argument_renames
  explicit <- renamed_inputs(
    service$operations[[op$key]]$docs$parameters,
    aliases,
    op$id
  )
  unknown <- unknown_documented_parameters(op, explicit)
  if (length(unknown) && is.null(service$prepare)) {
    stop(
      op$id,
      ': Documentation references missing public parameter: ',
      paste(unknown, collapse = ', ')
    )
  }
  field <- 'description'
  for (target in parameter_rule_targets(op, declared, service, field)) {
    key <- target$key
    argument <- target$argument
    winner <- NULL
    if (length(target$eligible) && is.null(target$unavailable)) {
      spellings <- c(argument, names(aliases)[aliases == argument])
      local <- parameter_local_policy(service, op$key, key, spellings, field)
      winner <- parameter_rule_choice(
        target$eligible,
        field,
        paste(op$id, key),
        local
      )
      configured$spec$docs$parameters[[argument]] <- winner$value
      configured$parameter_sources[[key]][[field]] <- winner$source
    } else if (is.null(target$unavailable)) {
      # Even an incompatible rule has a current interface to compare against.
      text <- configured$spec$docs$parameters[[argument]]
      native <- op$parameters[[target$index]]
      winner <- list(
        value = text %or% native$schema$description %or% native$name,
        source = if (!is.null(text)) {
          parameter_origin(service, op$key, c('docs', 'parameters', argument))
        } else {
          parameter_origin(
            service,
            op$key,
            c('parameters', key, 'description'),
            if (is.null(target$parameter$schema$description)) {
              'name'
            } else {
              'schema'
            }
          )
        }
      )
    }
    configured$parameter_rules <- c(
      configured$parameter_rules,
      parameter_rule_records(op, target, winner)
    )
  }
  targets <- parameter_rule_targets(op, declared, service, 'example')
  if (length(targets)) {
    configured <- apply_parameter_examples(configured, targets, service)
  }
  targets <- parameter_rule_targets(op, declared, service, 'default')
  if (length(targets)) {
    configured <- apply_parameter_defaults(configured, targets, service)
  }
  if (length(configured$spec$docs$examples)) {
    for (i in seq_along(configured$parameter_rules)) {
      row <- configured$parameter_rules[[i]]
      if (row$field == 'public_name') {
        configured$parameter_rules[[i]]$dependencies <- union(
          row$dependencies,
          'examples'
        )
      }
    }
  }
  configured
}
