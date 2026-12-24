# The effective default alone cannot reveal a change beneath a local pin.
# Retain the declaration, without annotations or environment-bound values.
query_default_scope <- function(rule) {
  if (is.null(rule)) {
    return(NULL)
  }
  if (is.null(rule$api)) {
    return('project')
  }
  paste(c(rule$api, rule$group), collapse = '/')
}

query_default_contract <- function(p, rule, state) {
  scope <- query_default_scope(rule)
  if (identical(state, 'environment')) {
    return(list(scope = scope, state = 'withheld'))
  }
  schema <- p$schema
  keys <- c(
    parameter_bounds,
    'format',
    'pattern',
    'enum',
    'const',
    'nullable',
    'uniqueItems',
    'items'
  )
  fields <- intersect(keys, names(schema))
  list(
    scope = scope,
    state = parameter_state(schema, 'default'),
    value = schema[['default']],
    serialization = if (isTRUE(schema$type %in% c('array', 'object'))) {
      list(
        style = p$style %or% 'form',
        explode = p$explode %or% TRUE,
        collection_format = p$collection_format
      )
    },
    constraints = if (length(fields)) parameter_shape_evidence(schema[fields])
  )
}

# Earlier manifests saved the fallback but did not store a second copy
# of the schema declaration when that fallback was itself a local pin.
prior_query_contract <- function(row) {
  if (!is.null(row$contract)) {
    return(row$contract)
  }
  if (identical(row$baseline$source, 'schema')) {
    return(row$baseline[c('state', 'value')])
  }
  if (
    identical(row$baseline$source, 'none') &&
      identical(row$baseline$state, 'omitted')
  ) {
    return(list(state = 'absent'))
  }
}

same_parameter_value <- function(x, y) {
  identical(x, y) || isTRUE(all.equal(x, y, tolerance = 0))
}

# A caller that omits the input sends no query key for either state.
query_request_value <- function(state, value) {
  if (isTRUE(state %in% c('null', 'omitted'))) {
    return(list(state = 'omitted'))
  }
  list(state = state, value = value)
}

# A different array encoding can send the same bytes for one element.
# Compare with the shipped encoder only when the encoding changed.
query_request_unchanged <- function(row) {
  same <- same_parameter_value(
    query_request_value(row$previous_state, row$previous),
    query_request_value(row$effective_state, row$effective)
  )
  if (
    !same ||
      !identical(row$effective_state, 'value') ||
      !'serialization' %in% row$causes
  ) {
    return(same)
  }
  encode <- parameter_encoder()
  wire <- function(serialization) {
    encode(
      row$effective,
      c(
        list(
          name = row$name,
          location = 'query',
          schema = list(type = row$type)
        ),
        serialization
      )
    )
  }
  identical(wire(row$previous_serialization), wire(row$serialization))
}

query_default_review <- function(row, rule, prior, applied) {
  # An unrelated new input may be incompatible. A previously inherited
  # default must not disappear until the author resolves that use.
  row$blocked <- isTRUE(row$blocked) ||
    row$status == 'invalid' ||
    identical(row$effective_state, 'ambiguous') ||
    (identical(applied$status, 'inherited') &&
      row$status == 'incompatible' &&
      isTRUE(row$effective_source %in% c('schema', 'none')))
  before <- prior_query_contract(applied)
  after <- row$contract
  known <- function(x) !is.null(x$state) && x$state != 'withheld'
  schema_changed <- known(before) &&
    known(after) &&
    (!identical(before$state, after$state) ||
      !same_parameter_value(before$value, after$value))
  row$masked <- schema_changed &&
    !isTRUE(row$effective_source %in% c('schema', 'none'))
  row$previous_schema_default <- before$value
  row$previous_schema_default_state <- before$state
  row$schema_default <- after$value
  row$schema_default_state <- after$state
  row$previous_constraints <- before$constraints
  row$constraints <- after$constraints
  row$previous_serialization <- before$serialization
  row$serialization <- after$serialization
  row$previous_scope <- prior$contract$scope
  row$scope <- query_default_scope(rule)
  row$previous_type <- applied$type
  row$previous_required <- applied$required

  local_change <- !is.null(applied) &&
    !is.null(row$effective_state) &&
    (applied$status == 'exception' || row$status == 'exception') &&
    (!identical(applied$effective_source, row$effective_source) ||
      !same_parameter_value(applied$effective, row$effective))
  row$causes <- unique(as.character(c(
    if (row$change == 'new') 'new match',
    if (row$change == 'lost') 'lost match',
    row$loss,
    if (
      (!is.null(row$previous_scope) &&
        !is.null(row$scope) &&
        row$previous_scope != row$scope) ||
        (!is.null(applied) &&
          applied$service != row$service)
    ) {
      'scope'
    },
    if (!is.null(applied) && applied$type != row$type) 'type',
    if (!is.null(applied) && applied$required != row$required) 'requiredness',
    if (schema_changed) 'schema default',
    if (
      !is.null(before$serialization) &&
        !is.null(after$serialization) &&
        !identical(before$serialization, after$serialization)
    ) {
      'serialization'
    },
    if (
      !is.null(applied$contract) &&
        known(before) &&
        known(after) &&
        !same_parameter_value(before$constraints, after$constraints)
    ) {
      'constraints'
    },
    if (!is.null(prior) && !same_parameter_value(prior$value, row$value)) {
      'catalogue default'
    },
    if (local_change) 'local exception'
  )))
  row$impact <- if (row$blocked) {
    'blocked'
  } else if (is.null(row$effective_state)) {
    'removed'
  } else if (query_request_unchanged(row)) {
    'unchanged'
  } else {
    'request'
  }
  row
}

print_query_drift <- function(x, label) {
  if (length(x$causes[[1L]])) {
    cat('\n    ', paste(x$causes[[1L]], collapse = ', '), sep = '')
  }
  if ('schema default' %in% x$causes[[1L]]) {
    cat(
      if (x$masked) ' (masked) ' else ' ',
      label(x$previous_schema_default[[1L]], x$previous_schema_default_state),
      ' -> ',
      label(x$schema_default[[1L]], x$schema_default_state),
      sep = ''
    )
  }
  for (field in intersect(x$causes[[1L]], c('constraints', 'serialization'))) {
    before <- x[[paste0('previous_', field)]][[1L]]
    after <- x[[field]][[1L]]
    for (key in union(names(before), names(after))) {
      if (!same_parameter_value(before[[key]], after[[key]])) {
        cat(
          '  ',
          key,
          ' ',
          label(before[[key]], 'absent'),
          ' -> ',
          label(after[[key]], 'absent'),
          sep = ''
        )
      }
    }
  }
}
