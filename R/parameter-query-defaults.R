# The first plan compares the catalogue to the existing local or schema
# default. Later plans use the effective value saved at wrapper apply.
query_default_baseline <- function(p, local) {
  if (is.null(p)) {
    return(list(state = 'unavailable'))
  }
  if (isTRUE(p$public_required %or% p$required)) {
    return(list(state = 'required', source = 'none'))
  }
  if (!is.null(local)) {
    local$state <- parameter_state(local, 'value')
    return(local)
  }
  state <- parameter_state(p$schema, 'default')
  list(
    value = p$schema[['default']],
    state = if (state == 'absent') 'omitted' else state,
    source = if (state == 'absent') 'none' else 'schema'
  )
}

# Keep the original API identity. A helper can send a native input somewhere
# else, or bypass it entirely, so require a direct binding for mapped queries.
query_default_target <- function(target, configured, service, pages) {
  op <- configured$operation
  p <- if (!is.na(target$index)) op$parameters[[target$index]]
  local <- parameter_local_policy(
    service,
    op$key,
    target$key,
    target$argument,
    'default'
  )
  baseline <- query_default_baseline(p, local)
  page <- if (!is.null(p)) pagination_default_field(p, pages)
  if (!is.null(p$public_env)) {
    target$unavailable <- 'Environment binding'
    baseline <- list(
      state = 'environment',
      source = parameter_origin(
        service,
        op$key,
        c('parameters', target$key, 'env')
      )
    )
    for (id in names(target$rules)) {
      target$rules[[id]]$fields$default <- NULL
    }
  } else if (identical(configured$spec$implementation, 'existing')) {
    target$unavailable <- 'Retained implementation'
  } else if (isTRUE(p$public_required)) {
    target$unavailable <- 'Required public argument'
  } else if (!is.null(page)) {
    target$unavailable <- 'Pagination policy'
    baseline <- list(
      state = 'value',
      value = pages[[page]],
      source = parameter_origin(service, op$key, c('pagination', page))
    )
  } else if (
    is.null(target$unavailable) && !is.null(configured$spec[['request']])
  ) {
    mapping <- parameter_mapping(
      op,
      configured$spec,
      p,
      target$argument,
      'mapped'
    )
    if (
      !identical(mapping$location, 'query') || !identical(mapping$name, p$name)
    ) {
      target$unavailable <- 'Request mapping needs individual review'
    }
  }
  target$baseline <- baseline
  target$winner <- baseline
  if (is.null(target$unavailable) && length(target$eligible)) {
    choice <- parameter_rule_choice(
      target$eligible,
      'default',
      paste(op$id, target$key),
      local
    )
    choice$state <- parameter_state(choice, 'value')
    target$winner <- choice
  }
  target
}

query_default_records <- function(op, target, problems) {
  records <- parameter_rule_records(op, target, target$winner)
  for (i in seq_along(records)) {
    row <- records[[i]]
    row$baseline <- target$baseline
    row$effective_state <- target$winner$state
    row$value_state <- if (identical(target$baseline$state, 'environment')) {
      'withheld'
    } else {
      parameter_state(row, 'value')
    }
    invalid <- Find(
      function(x) {
        identical(row$source, x$configuration_setting) &&
          identical(row$name, x$parameter)
      },
      problems
    )
    if (!is.null(invalid)) {
      row$status <- 'invalid'
      row$reason <- invalid$reason
    }
    records[[i]] <- row
  }
  records
}

apply_parameter_defaults <- function(configured, targets, service) {
  op <- configured$operation
  pagination <- configured$spec[['pagination']]
  # Resolve the page size even when a rule supplies the initial offset.
  # The renderer checks the start after resolving all query defaults.
  pages <- if (length(pagination)) {
    pagination_settings(
      op,
      pagination,
      service$operations[[op$key]][['pagination']],
      check_start = FALSE
    )
  }
  targets <- lapply(targets, query_default_target, configured, service, pages)
  for (target in targets) {
    winner <- target$winner
    if (is.null(winner$id)) {
      next
    }
    # A named NULL explicitly omits a parameter with a schema default.
    op$parameters[[target$index]]['public_default'] <- list(winner$value)
    op$parameters[[target$index]]$default_rule <- winner$source
  }
  configured$operation <- op
  # Both read-only inspections need the same errors as the renderer.
  problems <- parameter_default_diagnostics(
    op,
    native_transport = is.null(configured$spec[['request']])
  )
  for (target in targets) {
    configured$parameter_rules <- c(
      configured$parameter_rules,
      query_default_records(op, target, problems)
    )
  }
  configured
}
