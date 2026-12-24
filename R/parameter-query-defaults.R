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

query_default_records <- function(op, target) {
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
    records[[i]] <- row
  }
  records
}

query_default_pages <- function(configured, service) {
  op <- configured$operation
  # Parameter inspection has already applied these public defaults.
  if (!is.null(op$paginate)) {
    return(op$paginate)
  }
  pagination <- configured$spec[['pagination']]
  # Resolve the page size even when a rule supplies the initial offset.
  # The renderer checks the start after resolving all query defaults.
  if (length(pagination)) {
    pagination_settings(
      op,
      pagination,
      service$operations[[op$key]][['pagination']],
      check_start = FALSE
    )
  }
}

apply_parameter_defaults <- function(configured, targets, service) {
  op <- configured$operation
  pages <- query_default_pages(configured, service)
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
  for (target in targets) {
    configured$parameter_rules <- c(
      configured$parameter_rules,
      query_default_records(op, target)
    )
  }
  configured
}

# A use can have several matching rules, but the applied wrapper has only
# one default. Prefer its winning record when the rule ID changes.
query_default_history <- function(records) {
  rows <- Filter(function(x) x$field == 'default', records)
  if (!length(rows)) {
    return(list())
  }
  inherited <- vapply(rows, function(x) x$status == 'inherited', logical(1))
  rows <- rows[order(!inherited)]
  split(rows, vapply(rows, `[[`, character(1), 'operation_id'))
}

# A removed approval can expose another rule, a local setting or a schema
# default. These comparison rows are never part of the next manifest.
removed_query_defaults <- function(configured, service, previous, current) {
  op <- configured$operation
  keys <- parameter_rule_keys(current)
  lost <- previous[!parameter_rule_keys(previous) %in% keys]
  if (!length(lost)) {
    return(list())
  }
  inputs <- vapply(
    op$parameters,
    function(p) paste(p$location, p$name),
    character(1)
  )
  public <- parameter_names(op$parameters)
  result <- list()
  for (row in lost) {
    key <- paste(row$location, row$name)
    i <- match(key, inputs)
    if (is.na(i)) {
      next
    }
    now <- Find(function(x) x$use_id == row$use_id, current)
    if (is.null(now)) {
      target <- list(key = key, index = i, argument = public[[i]])
      fallback <- query_default_target(
        target,
        configured,
        service,
        query_default_pages(configured, service)
      )$baseline
      row['effective'] <- list(fallback$value)
      row$effective_state <- fallback$state
      row$effective_source <- fallback$source
    } else {
      row['effective'] <- list(now$effective)
      row$effective_state <- now$effective_state
      row$effective_source <- now$effective_source
    }
    row$wrapper <- op$name
    row$public_name <- public[[i]]
    row$status <- 'removed'
    row$reason <- 'Rule no longer applies to this query input'
    result[[length(result) + 1L]] <- row
  }
  result
}

operation_rule_records <- function(configured, service, previous, problems) {
  rows <- configured$parameter_rules
  defaults <- Filter(function(x) x$field == 'default', rows)
  if (!length(defaults) && !length(previous)) {
    return(rows)
  }
  if (missing(problems)) {
    # inspect_client() has no rendering step. Resolve the same defaults and
    # validation here. Other callers supply their final diagnostics.
    op <- configured$operation
    op$paginate <- query_default_pages(configured, service)
    problems <- if (
      is.null(service$prepare) &&
        !identical(configured$spec$implementation, 'existing')
    ) {
      parameter_default_diagnostics(
        apply_pagination_defaults(op),
        native_transport = is.null(configured$spec[['request']])
      )
    }
  }
  for (i in seq_along(rows)) {
    row <- rows[[i]]
    if (row$field != 'default') {
      next
    }
    problem <- Find(
      function(x) {
        identical(row$location, x$location) && identical(row$name, x$parameter)
      },
      problems
    )
    if (!is.null(problem)) {
      rows[[i]]$status <- 'invalid'
      rows[[i]]$reason <- problem$reason
    }
  }
  c(rows, removed_query_defaults(configured, service, previous, defaults))
}
