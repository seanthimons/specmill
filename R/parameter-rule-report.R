# Inspection has no enrollment or clearance request. Use the same contract
# fingerprint and retry decision as generation for a stored deferral.
parameter_rule_history <- function(project) {
  file <- project_path(project$root, '.specmill/manifest.json')
  baseline <- if (file.exists(file)) jsonlite::read_json(file) else list()
  saved <- baseline$parameter_rules %or% list()
  list(
    saved = saved,
    manifest = baseline,
    bindings = parameter_rule_index(baseline$argument_bindings),
    applied = operation_rule_history(saved),
    held = character(),
    deferrals = if (length(saved) || length(project$parameter_rules)) {
      baseline$deferrals
    }
  )
}

inspect_rule_deferrals <- function(history, inventory, root) {
  if (!length(history$deferrals)) {
    return(history)
  }
  # Deferrals can predate the catalogue. A removed route is no longer in
  # this inventory, even when the source file and its enrollment remain.
  for (entry in inventory) {
    record <- history$deferrals[[entry$id]]
    if (!is.list(record)) {
      next
    }
    if (!identical(record$source, substring(entry$source, nchar(root) + 2L))) {
      next
    }
    fingerprint <- tryCatch(
      operation_fingerprint(entry$source, record$key),
      error = function(e) NULL
    )
    if (deferral_state(record, fingerprint, FALSE)$state != 'retry') {
      history$held <- c(history$held, entry$id)
    }
  }
  history
}

# A deferred wrapper retains the help it had at the last successful apply.
# Do not resolve competing or newly edited rules against a withheld wrapper.
inspect_parameter_configuration <- function(op, service, history) {
  if (!op$id %in% history$held) {
    return(configure_operation(op, service, history$bindings))
  }
  service$parameter_rules <- list()
  result <- configure_operation(op, service, history$bindings)
  applied <- history$applied$public$operations[[op$id]]
  if (length(applied)) {
    result <- restore_public_names(result, applied, service)
  }
  inputs <- list()
  for (row in history$saved) {
    if (!identical(row$operation_id, op$id) || is.null(row$public_name)) {
      next
    }
    key <- paste(row$location, row$name)
    if (row$field == 'description' && !is.null(row$effective)) {
      result$spec$docs$parameters[[row$public_name]] <- row$effective
      result$parameter_sources[[key]]$description <- row$effective_source
    } else if (
      row$field == 'default' &&
        row$effective_state %in% c('value', 'null', 'omitted') &&
        !isTRUE(grepl('/pagination/', row$effective_source, fixed = TRUE))
    ) {
      params <- result$operation$parameters
      i <- match(
        key,
        vapply(params, function(p) paste(p$location, p$name), character(1))
      )
      if (!is.na(i)) {
        result$operation$parameters[[i]]['public_default'] <- list(
          row$effective
        )
        result$parameter_sources[[key]]$default <- row$effective_source
      }
    } else if (row$field == 'example' && row$status == 'inherited') {
      inputs[[row$public_name]] <- row$effective
      result$parameter_sources[[key]]$example <- row$effective_source
      for (name in names(row$inline_examples)) {
        extra <- row$inline_examples[[name]]
        inputs[extra$argument] <- list(extra$value)
        result$parameter_sources[[name]]$example <- extra$source
      }
    }
  }
  if (length(inputs)) {
    body <- testing_kept_body(result$operation)
    result$spec$docs$examples <- list(testing_arguments(inputs, body))
  }
  result
}

parameter_rule_keys <- function(records) {
  vapply(
    records,
    function(x) paste(x$rule_id, x$field, x$use_id),
    character(1)
  )
}

operation_rule_history <- function(saved) {
  list(
    defaults = query_default_history(saved),
    public = parameter_rule_index(Filter(
      function(x) x$field == 'public_name',
      saved
    ))
  )
}

parameter_rule_index <- function(rows) {
  if (!length(rows)) {
    return(list())
  }
  list(
    operations = split(rows, vapply(rows, `[[`, character(1), 'operation_id')),
    routes = split(rows, vapply(rows, parameter_route_key, character(1)))
  )
}

parameter_route_key <- function(op, api = op$api) {
  paste(api, op$method, op$path)
}

# A group move and wrapper rename can happen together. Prefer a stable
# operation ID, then a unique operation within the same API and route.
prior_rule_rows <- function(history, op, api) {
  rows <- history$operations[[op$operation_id %or% op$id]]
  if (length(rows) && identical(rows[[1L]]$api, api)) {
    return(rows)
  }
  routes <- history$routes[[parameter_route_key(op, api)]]
  if (
    length(unique(vapply(routes, `[[`, character(1), 'operation_id'))) <= 1L
  ) {
    return(routes)
  }
  Filter(
    function(row) identical(row$wrapper, op$wrapper %or% op$name),
    routes
  )
}

operation_rule_records <- function(configured, service, history, problems) {
  rows <- configured$parameter_rules
  api <- service$policy$api %or% service$package %or% 'default'
  if (length(history$public)) {
    prior <- prior_rule_rows(history$public, configured$operation, api)
    rows <- c(rows, removed_public_names(configured, service, prior))
  }
  defaults <- Filter(function(x) x$field == 'default', rows)
  previous <- prior_rule_rows(history$defaults, configured$operation, api)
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
        native_transport = is.null(configured$spec[['request']]),
        rules = defaults
      )
    }
  }
  rows <- c(
    rows,
    removed_query_defaults(configured, service, previous, defaults)
  )
  for (i in seq_along(rows)) {
    row <- rows[[i]]
    if (row$field != 'default') {
      next
    }
    problem <- parameter_input_record(problems, row, 'parameter')
    if (!is.null(problem) && problem$code != 'parameter_default_conflict') {
      if (row$status == 'removed') {
        rows[[i]]$blocked <- TRUE
      } else {
        rows[[i]]$status <- 'invalid'
      }
      rows[[i]]$reason <- problem$reason
    }
  }
  rows
}

parameter_rule_snapshot <- function(
  rules,
  records,
  manifest,
  held,
  context,
  inventory
) {
  saved <- manifest$parameter_rules %or% list()
  retained <- Filter(function(x) x$operation_id %in% held, saved)
  records <- c(records, retained)
  if (length(records)) {
    key <- parameter_rule_keys(records)
    records <- unname(records[order(key, method = 'radix')])
  }
  report <- parameter_rule_report(
    rules,
    records,
    saved,
    inventory,
    manifest$query_baselines
  )
  deferred <- report$operation_id %in% held
  report$status[deferred] <- 'deferred'
  report$reason[deferred] <- 'Kept the last applied wrapper'
  renames <- report$field == 'public_name'
  preview <- public_name_report(
    report[renames, , drop = FALSE],
    records,
    context
  )
  records <- Filter(function(x) x$status != 'removed', records)
  report <- report[!renames, , drop = FALSE]
  rownames(report) <- NULL
  list(records = records %or% list(), report = report, public_renames = preview)
}

# Keep only the applied declarations in the manifest. Transient comparisons
# are computed from that snapshot, never written back as new observations.
parameter_rule_report <- function(
  rules,
  records,
  baseline,
  inventory,
  observations
) {
  current <- setNames(records, parameter_rule_keys(records))
  previous <- setNames(baseline, parameter_rule_keys(baseline))
  applied <- query_default_history(baseline, observations)
  rows <- lapply(union(names(current), names(previous)), function(key) {
    now <- current[[key]]
    old <- previous[[key]]
    if (is.null(now)) {
      now <- old
      now$status <- 'removed'
      now$reason <- 'Rule or matching input no longer present'
      now$effective <- now$effective_source <- now$effective_state <- NULL
      now$contract <- NULL
      if (now$field == 'default') {
        route <- Find(function(x) identical(x$id, now$operation_id), inventory)
        now$loss <- if (identical(route$status, 'excluded')) {
          'excluded'
        } else if (!is.null(route)) {
          'unavailable'
        } else if (
          any(vapply(
            inventory,
            function(x) identical(x$service, now$service),
            logical(1)
          ))
        ) {
          'route removed'
        } else {
          'scope'
        }
        now$reason <- route$reason %or% now$loss
      }
      change <- 'lost'
    } else if (now$status == 'removed') {
      change <- 'lost'
    } else if (is.null(old)) {
      change <- if (now$status == 'incompatible') 'incompatible' else 'new'
    } else if (old$status != 'incompatible' && now$status == 'incompatible') {
      change <- 'lost'
    } else if (old$status == 'incompatible' && now$status != 'incompatible') {
      change <- 'new'
    } else {
      # JSON reads whole-valued doubles as integers. Require exact values
      # while allowing that storage-mode change.
      compared <- now
      # The compatibility table owns changes to R argument spelling.
      # A rename alone does not edit a description, example or default.
      compared['public_name'] <- old['public_name']
      for (input in intersect(
        names(now$inline_examples),
        names(old$inline_examples)
      )) {
        compared$inline_examples[[input]]$argument <- old$inline_examples[[
          input
        ]]$argument
      }
      if (is.null(old$contract)) {
        compared$contract <- NULL
      }
      same <- same_parameter_value(old, compared)
      change <- if (same) 'unchanged' else 'changed'
    }
    now$change <- change
    prior <- old
    if (now$field == 'default') {
      old <- parameter_input_record(
        prior_rule_rows(applied, now, now$api),
        now
      )
    }
    if (is.null(old)) {
      now$previous <- now$baseline$value
      now$previous_source <- now$baseline$source
      now$previous_state <- now$baseline$state
    } else {
      now$previous <- old$effective
      now$previous_source <- old$effective_source
      now$previous_state <- old$effective_state
    }
    if (now$field == 'default') {
      query_default_review(now, rules[[now$rule_id]], prior, old)
    } else {
      now$impact <- if (change == 'unchanged') {
        'unchanged'
      } else if (now$field == 'example') {
        'example'
      } else {
        'documentation'
      }
      now
    }
  })
  matched <- vapply(
    Filter(function(x) !x$status %in% c('incompatible', 'removed'), records),
    function(x) paste(x$rule_id, x$field),
    character(1)
  )
  for (rule in rules) {
    for (field in names(rule$fields)) {
      if (paste(rule$id, field) %in% matched) {
        next
      }
      rows[[length(rows) + 1L]] <- list(
        rule_id = rule$id,
        field = field,
        api = rule$api,
        service = rule$group,
        location = rule$location,
        type = rule$type,
        required = rule$required,
        status = 'unmatched',
        change = 'unmatched',
        impact = 'unmatched',
        reason = 'No compatible uses',
        source = schema_location(rule$at, field),
        # An unmatched selector has no binding to establish credential safety.
        value = if (field %in% c('description', 'public_name')) {
          rule$fields[[field]]
        }
      )
    }
  }
  columns <- c(
    'rule_id',
    'field',
    'status',
    'change',
    'impact',
    'reason',
    'api',
    'service',
    'operation_id',
    'use_id',
    'method',
    'path',
    'wrapper',
    'location',
    'name',
    'public_name',
    'type',
    'source',
    'effective_source',
    'previous_source',
    'value_state',
    'previous_state',
    'effective_state',
    'previous_schema_default_state',
    'schema_default_state',
    'previous_type',
    'previous_scope',
    'scope'
  )
  result <- as.data.frame(
    setNames(
      lapply(columns, function(field) {
        vapply(
          rows,
          function(row) row[[field]] %or% NA_character_,
          character(1),
          USE.NAMES = FALSE
        )
      }),
      columns
    ),
    stringsAsFactors = FALSE
  )
  result$required <- vapply(rows, function(x) x$required %or% NA, logical(1))
  result$previous_required <- vapply(
    rows,
    function(x) x$previous_required %or% NA,
    logical(1)
  )
  result$masked <- vapply(rows, function(x) isTRUE(x$masked), logical(1))
  result$blocked <- vapply(rows, function(x) isTRUE(x$blocked), logical(1))
  for (field in c(
    'value',
    'effective',
    'previous',
    'schema_default',
    'previous_schema_default',
    'constraints',
    'previous_constraints',
    'serialization',
    'previous_serialization',
    'causes'
  )) {
    result[[field]] <- lapply(rows, `[[`, field)
  }
  result <- result[
    order(result$rule_id, result$field, result$use_id, method = 'radix'),
    ,
    drop = FALSE
  ]
  rownames(result) <- NULL
  result
}

print_parameter_rules <- function(rows) {
  cat('Parameter rules\n')
  for (i in seq_len(nrow(rows))) {
    x <- rows[i, ]
    target <- if (!is.na(x$wrapper)) {
      paste0(x$wrapper, ' (', x$location, ' ', x$name, ')')
    } else {
      'no matching wrapper'
    }
    cat(
      '  ',
      x$rule_id,
      ' / ',
      x$field,
      ' / ',
      x$change,
      ' / ',
      x$status,
      ' / ',
      x$impact,
      if (x$blocked && x$impact != 'blocked') ' / blocked',
      '  ',
      target,
      if (nzchar(x$reason)) paste0('  ', x$reason),
      '\n    ',
      x$source,
      sep = ''
    )
    if (!is.na(x$effective_source) && x$source != x$effective_source) {
      cat('  effective source ', x$effective_source, sep = '')
    }
    if (x$field == 'default') {
      label <- function(value, state) {
        if (!is.null(value)) {
          r_literal(value)
        } else if (is.na(state)) {
          'unavailable'
        } else {
          state
        }
      }
      cat(
        '  ',
        label(x$previous[[1L]], x$previous_state),
        ' -> ',
        label(x$effective[[1L]], x$effective_state),
        sep = ''
      )
      if (!is.na(x$previous_source)) {
        cat('  previous source ', x$previous_source, sep = '')
      }
      print_query_drift(x, label)
    } else if (!is.null(x$effective[[1L]])) {
      cat('  ', r_literal(x$effective[[1L]]), sep = '')
    }
    cat('\n')
  }
}

# Account for every unexpected definition using both the last applied rule
# identity and the independent schema-removal report for its wrapper.
removed_rule_wrappers <- function(extra, owner, baseline, changes) {
  ids <- unlist(owner$operations, use.names = FALSE)
  previous <- Filter(
    function(x) x$operation_id %in% ids,
    baseline$parameter_rules
  )
  recorded <- vapply(previous, `[[`, character(1), 'wrapper')
  removed <- unlist(
    lapply(changes, `[[`, 'affected_functions'),
    use.names = FALSE
  )
  all(extra %in% intersect(removed, recorded))
}
