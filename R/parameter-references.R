# Collect dependency names, never example values, request literals or bodies.
public_name_dependencies <- function(
  configured,
  service,
  target,
  aliases = NULL
) {
  op <- configured$operation
  spec <- configured$spec
  p <- if (!is.na(target$index)) op$parameters[[target$index]]
  input <- renamed_arguments(target$argument, aliases)
  hooks <- spec$hooks[[op$name]]
  request <- spec[['request']]
  resolved <- resolve_request_bindings(spec, aliases)
  tests <- service$testing
  touches <- function(cases, field) {
    any(vapply(
      cases,
      function(x) {
        isTRUE(x[[field]] %in% c(op$key, op$name))
      },
      logical(1)
    ))
  }
  mapping <- parameter_mapping(
    op,
    resolved$spec,
    p,
    input %or% NA_character_,
    if (identical(spec$implementation, 'existing')) 'retained' else 'generated'
  )
  dependencies <- c(
    if (isTRUE(service$documentation)) 'help',
    if (length(spec$docs$examples)) 'examples',
    if (length(spec$parameter_order)) 'parameter_order',
    if (!is.null(request)) 'request mapping',
    if (length(hooks)) 'hooks',
    if (!is.null(configure_batch_limits(op, spec, service)$iterate)) 'batching',
    if (
      !is.null(request$pagination) ||
        !is.null(query_default_pages(configured, service))
    ) {
      'pagination'
    },
    if (length(spec$cache)) 'cache',
    if (!is.null(spec$result_formatter)) 'result formatter',
    if (touches(tests$scenarios, 'operation')) 'scenarios',
    if (
      touches(tests$hook_cases, 'chain') ||
        touches(tests$hook_integrations, 'operation')
    ) {
      'hook tests'
    },
    if (!is.null(fixed_contract(service, op))) 'fixed contract',
    if (length(spec$normalize_inputs)) 'normalization',
    if (length(spec$validate_inputs)) 'validation'
  )
  callbacks <- c(
    if (length(hooks)) {
      c(unlist(hooks, use.names = FALSE), spec$hook_callback %or% 'run_hook')
    },
    spec$validate_inputs,
    spec$result_formatter,
    cache_callbacks(spec$cache)
  )
  unsupported <- if (identical(spec$implementation, 'existing')) {
    'Retained implementation requires a manual review'
  } else if (!is.null(service$prepare)) {
    'Dynamic preparation callback requires a manual review'
  } else if (isTRUE(op$explicit_inputs)) {
    'Explicit client inputs replace the native interface'
  } else if (!is.null(request) && is.null(mapping$name) && !is.null(input)) {
    'Indirect or dynamic request mapping requires review'
  }
  list(
    dependencies = dependencies %or% character(),
    callbacks = unique(callbacks),
    binding_callbacks = resolved$callbacks,
    validator = spec$validate_inputs,
    bindings = mapping$bindings,
    wire_location = mapping$location,
    wire_name = mapping$name,
    unsupported = unsupported
  )
}

# Index both call heads and formal defaults. A computed head such as
# get("lookup")(id = x) contains a call of its own.
public_name_calls <- function(code) {
  calls <- list()
  visit <- function(node) {
    if (is.call(node)) {
      name <- tg_call_name(node)
      if (!is.na(name) && nzchar(name)) {
        calls[[name]] <<- c(calls[[name]], list(node))
      }
    }
    if (is.call(node) || is.pairlist(node) || is.list(node)) {
      children <- as.list(node)
      for (i in seq_along(children)) {
        if (!identical(children[[i]], quote(expr = ))) visit(children[[i]])
      }
    }
  }
  visit(code)
  calls
}

# Look at local R syntax without sourcing files, invoking callbacks or reading
# recordings. Owned wrappers and generated tests are handled by the renderer.
manual_call_sources <- function(root, files) {
  result <- list()
  for (dir in c('R', 'tests')) {
    relative <- list.files(
      project_path(root, dir),
      pattern = '[.][rR]$',
      recursive = TRUE
    )
    for (name in relative) {
      file <- paste0(dir, '/', name)
      path <- project_path(root, file)
      if (owned_output(path, files[[file]])) {
        next
      }
      code <- tryCatch(as.list(parse(file = path)), error = function(e) NULL)
      calls <- public_name_calls(code)
      result[[file]] <- list(
        unparsed = if (is.null(code)) readLines(path, warn = FALSE),
        names = unique(unlist(
          lapply(code, tg_all_call_names),
          use.names = FALSE
        )),
        calls = calls,
        dynamic = unlist(
          calls[c('do.call', 'get', 'match.fun', 'getExportedValue')],
          recursive = FALSE,
          use.names = FALSE
        )
      )
    }
  }
  result
}

manual_call_problem <- function(source, wrapper, argument, formals, proposed) {
  if (
    length(source$unparsed) &&
      any(grepl(wrapper, source$unparsed, fixed = TRUE))
  ) {
    return('cannot parse a possible reference to')
  }
  dynamic <- any(vapply(
    source$dynamic,
    function(x) {
      any(vapply(
        as.list(x)[-1L],
        function(a) {
          identical(a, wrapper) || wrapper %in% tg_all_call_names(a)
        },
        logical(1)
      ))
    },
    logical(1)
  ))
  if (dynamic) {
    return('dynamic reference')
  }
  calls <- source$calls[[wrapper]]
  if (!length(calls)) {
    return(if (wrapper %in% source$names) 'indirect reference')
  }
  keys <- unlist(
    lapply(calls, function(call) names(as.list(call)[-1L])),
    use.names = FALSE
  )
  if (argument %in% keys) {
    return('named call')
  }
  if (partial_match_changed(keys, formals, proposed)) {
    return('partial named call')
  }
}

# Both named calls and $ can match unambiguous prefixes. An exact
# match to another formal takes precedence over a partial match.
partial_match_changed <- function(keys, formals, proposed) {
  partial <- setdiff(keys, c('', formals))
  old <- pmatch(partial, formals, duplicates.ok = TRUE)
  new <- pmatch(partial, proposed, duplicates.ok = TRUE)
  any(!is.na(old) & (is.na(new) | old != new))
}

callback_reference <- function(
  expr,
  argument,
  validator,
  formals,
  proposed
) {
  if (is.null(expr)) {
    return('unresolved callback')
  }
  calls <- public_name_calls(expr)
  # A validator receives the input list directly. A hook receives state
  # and can save state$params in a local variable before indexing it.
  inputs <- c('params', if (validator) head(names(expr[[2L]]), 1L))
  reads_inputs <- function(x) {
    any(inputs %in% tg_all_call_names(x)) ||
      (is.call(x) && length(x) >= 3L && identical(x[[3L]], 'params'))
  }
  # Pre-request hooks can replace inputs without ever reading them.
  for (call in calls[['list']]) {
    returned <- as.list(call)[['params']]
    if (is.call(returned) && argument %in% names(returned)) {
      return('returned input reference')
    }
  }
  for (assignment in c(calls[['<-']], calls[['=']], calls[['<<-']])) {
    left <- assignment[[2L]]
    right <- assignment[[3L]]
    if (reads_inputs(left) && is.call(right) && argument %in% names(right)) {
      return('assigned input reference')
    }
    if (is.symbol(left) && reads_inputs(right)) {
      inputs <- c(inputs, as.character(left))
    }
  }
  members <- c(calls[['$']], calls[['[[']], calls[['[']])
  for (x in members) {
    if (length(x) < 3L) {
      next
    }
    receiver <- x[[2L]]
    if (!reads_inputs(receiver)) {
      next
    }
    if (identical(x[[3L]], quote(expr = ))) {
      return('dynamic input reference')
    }
    key <- x[[3L]]
    if (identical(tg_call_name(x), '$')) {
      key <- as.character(key)
      if (partial_match_changed(key, formals, proposed)) {
        return('partial input reference')
      }
    }
    if (!is.character(key)) {
      return('dynamic input reference')
    }
    if (identical(key, argument)) return('input reference')
  }
  NULL
}

public_name_review <- function(row, context, found, old) {
  dependencies <- row$dependencies
  reasons <- character()
  check <- function(name, expr, validator = FALSE) {
    problem <- callback_reference(
      expr,
      old,
      validator,
      found$formals,
      row$proposed_formals
    )
    if (!is.null(problem)) paste(name, problem, old)
  }
  for (name in row$callbacks) {
    expr <- context$client_functions[[name]]$expr
    reasons <- c(reasons, check(name, expr, identical(name, row$validator)))
  }
  for (name in row$binding_callbacks) {
    # Development callbacks can return quoted references to wrapper
    # inputs. Inspect their syntax without running any client code.
    fn <- get0(name, context$callbacks, mode = 'function', inherits = FALSE)
    expr <- if (is.function(fn)) list(formals(fn), body(fn))
    reasons <- c(reasons, check(name, expr))
  }
  for (file in names(context$manual)) {
    problem <- manual_call_problem(
      context$manual[[file]],
      found$name,
      old,
      found$formals,
      row$proposed_formals
    )
    if (is.null(problem)) {
      next
    }
    dependencies <- c(
      dependencies,
      if (startsWith(file, 'tests/')) 'tests' else 'manual callers'
    )
    reasons <- c(reasons, paste(file, problem, found$name, old))
  }
  list(dependencies = unique(dependencies), reasons = reasons)
}
