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
          'description'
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
      if (!location %in% c('query', 'path', 'header', 'cookie')) {
        stop(at, '/location must be query, path, header or cookie')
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
      description <- config_string(rule$description, paste0(at, '/description'))
      if (!nzchar(trimws(description))) {
        stop(at, '/description must contain text')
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
        fields = list(description = description)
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

parameter_rule_mismatch <- function(rule, p) {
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
  NULL
}

# Walk the actual layers before merge_settings() erases their boundaries.
# Local YAML wins ties at the same scope. More specific policy wins by field.
parameter_local_description <- function(service, key, identity, public) {
  layers <- parameter_layers(service, key)
  for (i in seq_along(layers)) {
    layer <- layers[[i]]
    text <- layer$docs$parameters[[public]]
    if (!is.null(text)) {
      path <- c('docs', 'parameters', public)
    } else {
      text <- layer$parameters[[identity]]$description
      path <- c('parameters', identity, 'description')
    }
    if (!is.null(text)) {
      return(list(
        rank = c(4L, service$setting_sources$ranks)[[i]],
        source = Reduce(schema_location, path, init = names(layers)[[i]]),
        value = text
      ))
    }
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
    stop(
      'Conflicting parameter rules for ',
      where,
      ' (',
      field,
      '): ',
      paste(
        vapply(top, function(x) schema_location(x$at, field), character(1)),
        collapse = ', '
      )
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

apply_parameter_rules <- function(configured, declared, service) {
  op <- configured$operation
  public <- parameter_names(op$parameters)
  explicit <- service$operations[[op$key]]$docs$parameters
  unknown <- unknown_documented_parameters(op, explicit)
  if (length(unknown) && is.null(service$prepare)) {
    stop(
      op$id,
      ': Documentation references missing public parameter: ',
      paste(unknown, collapse = ', ')
    )
  }
  identity <- function(p) paste(p$location, p$name)
  inputs <- vapply(op$parameters, identity, character(1))
  api <- service$policy$api %or% service$package %or% 'default'
  records <- list()
  for (p in declared) {
    rules <- Filter(
      function(rule) {
        identical(rule$location, p$location) && p$name %in% rule$names
      },
      service$parameter_rules
    )
    if (!length(rules)) {
      next
    }
    key <- identity(p)
    i <- match(key, inputs)
    argument <- if (!is.na(i)) public[[i]]
    problems <- lapply(rules, parameter_rule_mismatch, p = p)
    unavailable <- if (isTRUE(op$explicit_inputs)) {
      'Explicit public interface'
    } else if (is.na(i)) {
      'Excluded input'
    } else if (!is.null(service$prepare)) {
      'Preparation callback needs individual review'
    }
    eligible <- rules[lengths(problems) == 0L]
    field <- 'description'
    winner <- NULL
    if (length(eligible) && is.null(unavailable)) {
      local <- parameter_local_description(service, op$key, key, argument)
      winner <- parameter_rule_choice(eligible, field, paste(op$id, key), local)
      configured$spec$docs$parameters[[argument]] <- winner$value
      configured$parameter_sources[[key]][[field]] <- winner$source
    } else if (is.null(unavailable)) {
      # Even an incompatible rule has a current interface to compare against.
      text <- configured$spec$docs$parameters[[argument]]
      native <- op$parameters[[i]]
      winner <- list(
        value = text %or% native$schema$description %or% native$name,
        source = if (!is.null(text)) {
          parameter_origin(service, op$key, c('docs', 'parameters', argument))
        } else {
          parameter_origin(
            service,
            op$key,
            c('parameters', key, 'description'),
            if (is.null(p$schema$description)) 'name' else 'schema'
          )
        }
      )
    }
    for (id in names(rules)) {
      problem <- problems[[id]]
      status <- if (!is.null(problem)) {
        'incompatible'
      } else if (!is.null(unavailable) || is.null(winner$id)) {
        'exception'
      } else if (!identical(id, winner$id)) {
        'shadowed'
      } else {
        'inherited'
      }
      reason <- problem %or%
        unavailable %or%
        switch(
          status,
          exception = 'Local policy',
          shadowed = 'Another rule takes precedence',
          ''
        )
      records[[length(records) + 1L]] <- parameter_rule_record(
        rules[[id]],
        field,
        op,
        api,
        p,
        argument,
        status,
        reason,
        winner
      )
    }
  }
  configured$parameter_rules <- records
  configured
}
