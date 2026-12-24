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

check_public_name <- function(choice, target, configured, before, after) {
  op <- configured$operation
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
  if (name %in% names(configured$spec$private_params)) {
    choice$problem <- 'collision'
    choice$reason <- paste(
      'Argument collision with private hook parameter',
      name
    )
    return(choice)
  }
  if (
    name == '.api_validation' ||
      (name == '.specmill_order' && !is.null(configured$spec$result_order))
  ) {
    choice$problem <- 'collision'
    choice$reason <- paste('Argument collision with generated helper', name)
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

apply_public_names <- function(configured, targets, service) {
  op <- configured$operation
  before <- parameter_names(op$parameters)
  after <- before
  choices <- lapply(targets, public_name_choice, op, service)
  blocked <- FALSE
  for (key in names(targets)) {
    i <- match(targets[[key]]$argument, before)
    choice <- choices[[key]]
    if (length(i) && !is.na(i) && !is.null(choice$id)) after[i] <- choice$value
  }
  changed <- before != after
  aliases <- setNames(after[changed], before[changed])
  # An author may already have updated parameter_order. Compare the two
  # signatures in the same order, accepting either spelling for that input.
  order <- unlist(configured$spec$parameter_order, use.names = FALSE)
  proposed <- match(order, after)
  use <- !is.na(proposed) & !order %in% before
  if (any(use)) {
    order[use] <- before[proposed[use]]
  }
  before <- wrapper_formals(
    op,
    list(parameter_order = order),
    query_default_pages(configured, service)
  )$arguments
  after <- renamed_arguments(before, aliases)
  for (key in names(targets)) {
    target <- targets[[key]]
    winner <- check_public_name(
      choices[[key]],
      target,
      configured,
      before,
      after
    )
    rows <- parameter_rule_records(op, target, winner)
    references <- public_name_dependencies(configured, service, target, aliases)
    if (!is.null(winner$id) && is.null(winner$problem)) {
      configured$parameter_sources[[key]]$name <- winner$source
    }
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
      blocked <- blocked || row$blocked
      configured$parameter_rules <- c(configured$parameter_rules, list(row))
    }
  }
  # Keep an invalid proposal inspectable without rendering a duplicate
  # formal or letting make.unique() silently resolve a collision.
  if (blocked || identical(before, after)) {
    return(configured)
  }
  rename_wrapper_arguments(configured, aliases, service)
}

# Withdrawing a public name can break exactly the same callers as adding
# one. Compare with the remaining approval, local alias or generated name.
# The snapshot drops these temporary rows after reporting them.
removed_public_names <- function(configured, service, prior) {
  current <- Filter(
    function(x) x$field == 'public_name',
    configured$parameter_rules
  )
  lost <- prior[!parameter_rule_keys(prior) %in% parameter_rule_keys(current)]
  if (!length(lost)) {
    return(list())
  }
  op <- configured$operation
  ids <- vapply(
    op$parameters,
    function(p) paste(p$location, p$name),
    character(1)
  )
  public <- parameter_names(op$parameters)
  formals <- wrapper_formals(
    op,
    configured$spec,
    query_default_pages(configured, service)
  )$arguments
  lapply(lost, function(row) {
    key <- paste(row$location, row$name)
    i <- match(key, ids)
    argument <- if (!is.na(i)) public[[i]]
    active <- parameter_input_record(current, row)
    target <- list(key = key, index = i, argument = argument)
    details <- public_name_dependencies(configured, service, target)
    row[names(details)] <- details
    row$status <- 'removed'
    row$wrapper <- op$name
    row$reason <- row$unsupported %or% 'Rule no longer applies to this argument'
    row$blocked <- !is.null(row$unsupported)
    row$before_formals <- row$proposed_formals <- formals
    row$public_name <- argument
    row$effective <- argument
    row$effective_source <- active$effective_source %or%
      parameter_local_policy(service, op$key, key, argument, 'name')$source %or%
      'generated'
    row
  })
}

check_public_renames <- function(rows) {
  blocked <- rows[rows$blocked, , drop = FALSE]
  if (!nrow(blocked)) {
    return(invisible())
  }
  stop(
    'Review public_name before applying. ',
    paste(
      unique(paste(
        blocked$operation_id,
        blocked$source,
        blocked$reason,
        ifelse(is.na(blocked$migration), '', blocked$migration)
      )),
      collapse = '\n'
    ),
    call. = FALSE
  )
}

# This context is a lazy argument. Ordinary inventory and generation need
# no additional client file reads when there are no public name rules.
public_name_context <- function(
  root,
  manifest,
  definitions = client_definitions(root)
) {
  applied <- Filter(
    function(row) row$field == 'public_name' && !is.null(row$effective),
    manifest$parameter_rules %or% list()
  )
  list(
    root = root,
    files = manifest$files,
    client_functions = definitions,
    inventory = manifest$schema_inventory,
    applied = split(applied, vapply(applied, `[[`, character(1), 'use_id')),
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
      fn <- context$client_functions[[name]]
      if (is.null(fn)) {
        return(FALSE)
      }
      owner <- context$files[[relative(fn)]]
      row$operation_id %in% unlist(owner$operations, use.names = FALSE)
    },
    candidates
  )
  name <- if (length(owners) == 1L) owners[[1L]] else row$wrapper
  found <- context$client_functions[[name]]
  if (is.null(found)) {
    sources <- grep('^R/.*[.][rR]$', names(context$files), value = TRUE)
    recorded <- Filter(
      function(path) {
        row$operation_id %in% unlist(context$files[[path]]$operations)
      },
      sources
    )
    if (length(recorded)) {
      return(list(
        name = name,
        file = recorded[[1L]],
        formals = character(),
        problem = paste(
          recorded[[1L]],
          'is missing the previously applied wrapper'
        ),
        missing = TRUE
      ))
    }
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
  # A wrapper can change several arguments in one apply. Recover their
  # individual identities from the approved fields, never by position.
  prior <- Find(
    function(x) identical(x$api, row$api) && x$effective %in% previous,
    context$applied[[row$use_id]]
  )
  old <- if (!is.null(prior)) {
    prior$effective
  } else if (isTRUE(row$public_name %in% previous)) {
    row$public_name
  } else if (!length(row$other_locations) && row$name %in% previous) {
    row$name
  } else if (length(previous) == length(row$before_formals)) {
    # A removed local alias can leave exactly one changed position.
    renamed <- which(previous != row$before_formals)
    if (
      length(renamed) == 1L &&
        identical(row$before_formals[[renamed]], row$public_name)
    ) {
      previous[[renamed]]
    }
  }
  proposed <- row$effective
  impact <- if (row$blocked) {
    'blocked'
  } else if (
    is.null(row$public_name) ||
      (row$status == 'incompatible' && is.null(prior)) ||
      isTRUE(found$missing)
  ) {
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
  # A client can already have callers targeting a new or missing wrapper.
  # Use the declared spelling to find them without claiming it was released.
  candidate <- old %or% row$public_name
  review <- if (!is.null(candidate) && !identical(candidate, proposed)) {
    target <- found
    target$name <- target$name %or% row$wrapper
    if (!length(target$formals)) {
      target$formals <- row$before_formals
    }
    public_name_review(row, context, target, candidate)
  } else {
    list(dependencies = row$dependencies)
  }
  if (impact == 'breaking' && is.null(old)) {
    review$reasons <- c(
      review$reasons,
      'Cannot determine the prior argument unambiguously'
    )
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
  details <- lapply(seq_along(indices), function(j) {
    i <- indices[[j]]
    if (is.na(i)) {
      return(list(
        impact = if (is.na(report$use_id[j])) 'unmatched' else 'removed'
      ))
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
