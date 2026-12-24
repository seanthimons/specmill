# Compare the complete argument lists. Only the public tokens may change.
# Original field identities, their order and generated controls stay fixed.
public_formals <- function(configured, service) {
  op <- configured$operation
  args <- c(
    parameter_names(op$parameters),
    if (!is.null(op$body)) body_argument_name(op)
  )
  order <- unlist(configured$spec$parameter_order, use.names = FALSE)
  if (length(order)) {
    args <- c(order, setdiff(args, order))
  }
  if (!is.null(query_default_pages(configured, service))) {
    args <- c(args, 'all_pages', 'max_pages')
  }
  args
}

public_name_choice <- function(target, op, service) {
  local <- parameter_local_policy(
    service,
    op$key,
    target$key,
    target$argument,
    'name'
  )
  if (is.null(target$unavailable) && length(target$eligible)) {
    return(parameter_rule_choice(
      target$eligible,
      'public_name',
      paste(op$id, target$key),
      local
    ))
  }
  local %or% list(value = target$argument, source = 'generated')
}

check_public_name <- function(choice, target, op, before, after) {
  if (is.null(choice$id)) {
    return(choice)
  }
  name <- choice$value
  if (
    !nzchar(name) ||
      !identical(make.names(name), name) ||
      grepl('^\\.\\.([0-9]+|\\.)$', name)
  ) {
    choice$problem <- 'invalid'
    choice$reason <- 'Choose a valid R argument name, excluding ... and ..n'
    return(choice)
  }
  conflicts <- before[after == name & before != target$argument]
  if (length(conflicts)) {
    args <- parameter_names(op$parameters)
    labels <- vapply(
      conflicts,
      function(arg) {
        i <- match(arg, args)
        if (!is.na(i)) {
          p <- op$parameters[[i]]
          paste(p$location, p$name)
        } else if (!is.null(op$body) && arg == body_argument_name(op)) {
          paste('body', arg)
        } else {
          paste('pagination control', arg)
        }
      },
      character(1)
    )
    choice$problem <- 'collision'
    choice$reason <- paste(
      'Argument collision for',
      name,
      'with',
      paste(labels, collapse = ', ')
    )
  }
  choice
}

preview_public_names <- function(configured, targets, service) {
  op <- configured$operation
  before <- public_formals(configured, service)
  after <- before
  choices <- lapply(targets, public_name_choice, op, service)
  for (key in names(targets)) {
    i <- match(targets[[key]]$argument, before)
    choice <- choices[[key]]
    if (length(i) && !is.na(i) && !is.null(choice$id)) after[i] <- choice$value
  }
  for (key in names(targets)) {
    target <- targets[[key]]
    winner <- check_public_name(choices[[key]], target, op, before, after)
    rows <- parameter_rule_records(op, target, winner)
    references <- public_name_dependencies(configured, service, target)
    for (i in seq_along(rows)) {
      row <- c(rows[[i]], references)
      row$before_formals <- before
      row$proposed_formals <- after
      row$other_locations <- vapply(
        Filter(
          function(p) {
            p$name == row$name && p$location != row$location
          },
          op$parameters
        ),
        `[[`,
        character(1),
        'location'
      )
      row$blocked <- row$status %in% c('invalid', 'collision', 'ambiguous')
      if (row$status == 'inherited') {
        row$status <- 'proposed'
      }
      if (
        !is.null(row$unsupported) && row$status %in% c('proposed', 'exception')
      ) {
        row$status <- 'unsupported'
        row$reason <- row$unsupported
        row$blocked <- TRUE
      }
      configured$parameter_rules <- c(configured$parameter_rules, list(row))
    }
  }
  configured
}

# This context is a lazy argument. Ordinary inventory and generation need
# no additional client file reads when there are no public name rules.
public_name_context <- function(
  root,
  manifest,
  definitions = client_definitions(root)
) {
  list(
    root = root,
    files = manifest$files,
    definitions = definitions,
    inventory = manifest$schema_inventory,
    manual = manual_call_sources(root, manifest$files)
  )
}

# The same route may be served by more than one API. Check both the route
# history and the operation IDs of the file that actually owns the wrapper.
previous_public_wrapper <- function(row, context) {
  relative <- function(fn) substring(fn$file_path, nchar(context$root) + 2L)
  key <- paste(row$method, row$path)
  candidates <- unique(unlist(
    lapply(context$inventory, function(x) x$functions[[key]]),
    use.names = FALSE
  ))
  owners <- Filter(
    function(name) {
      fn <- context$definitions[[name]]
      if (is.null(fn)) {
        return(FALSE)
      }
      owner <- context$files[[relative(fn)]]
      row$operation_id %in% unlist(owner$operations, use.names = FALSE)
    },
    candidates
  )
  name <- if (length(owners) == 1L) owners[[1L]] else row$wrapper
  found <- context$definitions[[name]]
  if (is.null(found)) {
    return(list(formals = character()))
  }
  file <- relative(found)
  owner <- context$files[[file]]
  problem <- if (length(owners) > 1L && !name %in% owners) {
    paste(file, 'has multiple possible prior wrappers')
  } else if (is.null(owner)) {
    paste(file, 'contains a client-owned function')
  } else if (!owned_output(found$file_path, owner)) {
    paste(file, 'was edited since the last apply')
  } else if (!row$operation_id %in% unlist(owner$operations)) {
    paste(file, 'belongs to a different operation')
  }
  list(
    name = name,
    file = file,
    formals = names(found$expr[[2L]]) %or% character(),
    problem = problem
  )
}

public_name_comparison <- function(row, context) {
  found <- previous_public_wrapper(row, context)
  previous <- found$formals
  old <- if (isTRUE(row$public_name %in% previous)) {
    row$public_name
  } else if (!length(row$other_locations) && row$name %in% previous) {
    row$name
  }
  proposed <- row$effective
  impact <- if (row$blocked) {
    'blocked'
  } else if (is.null(row$public_name) || row$status == 'incompatible') {
    'unavailable'
  } else if (is.null(found$name)) {
    'new'
  } else if (identical(old, proposed)) {
    'unchanged'
  } else {
    'breaking'
  }
  migration <- if (
    impact == 'breaking' && !is.null(old) && !is.null(proposed)
  ) {
    paste0(
      found$name,
      '(',
      old,
      ' = value) -> ',
      row$wrapper,
      '(',
      proposed,
      ' = value)'
    )
  }
  review <- if (!is.null(old) && !identical(old, proposed)) {
    public_name_review(row, context, found, old)
  } else {
    list(dependencies = row$dependencies)
  }
  list(
    previous_wrapper = found$name,
    previous_file = found$file,
    previous_name = old,
    proposed_name = proposed,
    previous_formals = previous,
    proposed_formals = row$proposed_formals,
    other_locations = row$other_locations,
    dependencies = review$dependencies,
    reasons = c(found$problem, review$reasons),
    bindings = row$bindings,
    wire_location = row$wire_location,
    wire_name = row$wire_name,
    impact = impact,
    migration = migration
  )
}

public_name_report <- function(report, records, context) {
  keys <- parameter_rule_keys(records)
  indices <- match(paste(report$rule_id, report$field, report$use_id), keys)
  details <- lapply(indices, function(i) {
    if (is.na(i)) {
      return(list(impact = 'unmatched'))
    }
    public_name_comparison(records[[i]], context)
  })
  for (key in c(
    'wire_name',
    'wire_location',
    'previous_wrapper',
    'previous_file',
    'previous_name',
    'proposed_name',
    'impact',
    'migration'
  )) {
    report[[key]] <- vapply(
      details,
      function(x) x[[key]] %or% NA_character_,
      character(1)
    )
  }
  for (key in c(
    'previous_formals',
    'proposed_formals',
    'other_locations',
    'dependencies',
    'bindings'
  )) {
    report[[key]] <- lapply(details, `[[`, key)
  }
  for (i in seq_along(details)) {
    issues <- details[[i]]$reasons
    if (length(issues)) {
      report$blocked[i] <- TRUE
      reasons <- c(report$reason[[i]], issues)
      report$reason[i] <- paste(reasons[nzchar(reasons)], collapse = ' | ')
    }
  }
  report$requested_name <- vapply(
    report$value,
    function(value) value %or% NA_character_,
    character(1)
  )
  report <- report[c(
    'rule_id',
    'status',
    'impact',
    'blocked',
    'reason',
    'api',
    'service',
    'operation_id',
    'use_id',
    'method',
    'path',
    'wrapper',
    'previous_wrapper',
    'previous_file',
    'location',
    'name',
    'wire_location',
    'wire_name',
    'type',
    'required',
    'public_name',
    'requested_name',
    'previous_name',
    'proposed_name',
    'source',
    'effective_source',
    'previous_formals',
    'proposed_formals',
    'other_locations',
    'dependencies',
    'bindings',
    'migration'
  )]
  rownames(report) <- NULL
  report
}

print_public_renames <- function(rows) {
  cat('Public argument names\n')
  for (i in seq_len(nrow(rows))) {
    x <- rows[i, ]
    cat(
      '  ',
      x$rule_id,
      ' / ',
      x$status,
      ' / ',
      x$impact,
      if (x$blocked && x$impact != 'blocked') ' / blocked',
      sep = ''
    )
    if (!is.na(x$wrapper)) {
      cat('  ', x$wrapper, ' (', x$location, ' ', x$name, ')', sep = '')
      if (!is.na(x$proposed_name)) {
        if (!is.na(x$previous_name)) {
          cat('  ', x$previous_name, ' ->', sep = '')
        }
        cat(' ', x$proposed_name, sep = '')
      }
    }
    cat('\n    ', x$source, '\n', sep = '')
    if (!is.na(x$migration)) {
      cat('    ', x$migration, '\n', sep = '')
    }
    if (nzchar(x$reason)) {
      cat('    ', x$reason, '\n', sep = '')
    }
    if (length(x$dependencies[[1L]])) {
      cat(
        '    Review ',
        paste(x$dependencies[[1L]], collapse = ', '),
        '\n',
        sep = ''
      )
    }
  }
}
