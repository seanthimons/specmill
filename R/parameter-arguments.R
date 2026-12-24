# These names live at the R call boundary. Keep the native field and
# location attached to each parameter, including same-spelled headers.
order_wrapper_parameters <- function(op, spec, allow_rename = FALSE) {
  layout <- wrapper_formals(op, spec)
  if (allow_rename && anyNA(layout$positions)) {
    return(NULL)
  }
  if (anyNA(layout$positions) || anyDuplicated(layout$positions)) {
    stop('Invalid public parameter_order for ', op$id)
  }
  indices <- layout$positions[layout$positions <= length(op$parameters)]
  op$parameters <- op$parameters[indices]
  op
}

# Policy and fixed fixtures may still use an earlier reviewed spelling.
# Keep that link by native field, even after a replacement or withdrawal.
# These bindings are used only when reading client files, never as formals.
argument_bindings <- function(op, spec, before, after, previous) {
  changed <- before != after
  aliases <- setNames(after[changed], before[changed])
  records <- list()
  occupied <- c(
    before,
    after,
    names(spec$private_params),
    if (!is.null(op$body)) body_argument_name(op)
  )
  for (i in seq_along(op$parameters)) {
    p <- op$parameters[[i]]
    prior <- parameter_input_record(previous, p)
    if (!changed[[i]] && is.null(prior)) {
      next
    }
    spellings <- sort(
      unique(c(
        before[[i]],
        after[[i]],
        unlist(prior$spellings, use.names = FALSE)
      )),
      method = 'radix'
    )
    older <- setdiff(spellings, occupied)
    if (length(intersect(older, names(aliases)))) {
      stop(
        'Ambiguous previous public_name in ',
        op$id,
        ': ',
        paste(older, collapse = ', ')
      )
    }
    if (length(older)) {
      aliases[older] <- after[[i]]
    }
    records[[length(records) + 1L]] <- list(
      api = spec$policy$api %or% spec$package %or% 'default',
      operation_id = op$id,
      method = op$method,
      path = op$path,
      wrapper = op$name,
      location = p$location,
      name = p$name,
      spellings = as.list(spellings)
    )
  }
  list(aliases = aliases, records = records)
}

renamed_arguments <- function(arguments, aliases) {
  if (!length(aliases) || !length(arguments)) {
    return(arguments)
  }
  matched <- match(arguments, names(aliases))
  selected <- !is.na(matched)
  arguments[selected] <- unname(aliases[matched[selected]])
  arguments
}

renamed_inputs <- function(inputs, aliases, where) {
  if (!length(aliases) || !length(names(inputs))) {
    return(inputs)
  }
  keys <- renamed_arguments(names(inputs), aliases)
  if (anyDuplicated(keys)) {
    stop(
      where,
      ': duplicate input after public_name change: ',
      keys[anyDuplicated(keys)]
    )
  }
  names(inputs) <- keys
  inputs
}

# Only a reference into the wrapper's params names an R argument.
# Object keys, constants and subsequent path components are API data.
resolve_request_bindings <- function(spec, aliases = NULL) {
  callbacks <- character()
  visit <- function(binding) {
    if ('from' %in% names(binding)) {
      path <- binding$from
      if (length(path) > 1L && identical(path[[1L]], 'params')) {
        binding$from[[2L]] <- renamed_arguments(path[[2L]], aliases)
      }
    } else if ('callback' %in% names(binding)) {
      callbacks <<- c(callbacks, binding$callback)
    } else {
      for (key in intersect(
        names(binding),
        c('object', 'array', 'compact_object', 'vector')
      )) {
        binding[[key]] <- lapply(binding[[key]], visit)
      }
    }
    binding
  }
  update <- function(bindings, fields = names(bindings)) {
    keys <- intersect(fields, names(bindings))
    bindings[keys] <- lapply(bindings[keys], visit)
    bindings
  }
  if (length(spec[['request']]$arguments)) {
    spec$request$arguments <- update(spec$request$arguments)
  }
  if (length(spec[['request']]$pagination)) {
    spec$request$pagination <- update(
      spec$request$pagination,
      c('when', 'start', 'page_size', 'max_pages')
    )
  }
  if (length(spec$cache)) {
    spec$cache <- update(spec$cache, c('enabled', 'environment'))
    if (!is.null(spec$cache$input)) {
      spec$cache$input <- renamed_arguments(spec$cache$input, aliases)
    }
  }
  list(spec = spec, callbacks = unique(callbacks))
}

# Deferrals keep the wrapper on disk. Read its applied names by original
# field before restoring example calls, defaults and help under those names.
restore_public_names <- function(configured, applied, service) {
  params <- configured$operation$parameters
  current <- parameter_names(params)
  aliases <- character()
  for (i in seq_along(params)) {
    row <- parameter_input_record(applied, params[[i]])
    if (is.null(row$effective)) {
      next
    }
    key <- paste(row$location, row$name)
    configured$parameter_sources[[key]]$name <- row$effective_source
    if (row$effective != current[[i]]) {
      aliases[[current[[i]]]] <- row$effective
    }
  }
  if (!length(aliases)) {
    return(configured)
  }
  rename_wrapper_arguments(configured, aliases, service)
}

rename_wrapper_arguments <- function(configured, aliases, service) {
  op <- configured$operation
  spec <- configured$spec
  original <- parameter_names(op$parameters)
  public <- renamed_arguments(original, aliases)
  documented <- names(spec$docs$parameters)
  sources <- match(public, renamed_arguments(documented, aliases))
  body <- if (!is.null(op$body)) body_argument_name(op)
  for (i in seq_along(op$parameters)) {
    p <- op$parameters[[i]]
    key <- paste(p$location, p$name)
    # Fix the entire layout together so renaming the first of two
    # identical spellings cannot also rename its unrelated neighbour.
    op$parameters[[i]]$public_name <- public[[i]]
    if (
      !is.na(sources[[i]]) &&
        is.null(configured$parameter_sources[[key]]$description)
    ) {
      configured$parameter_sources[[key]]$description <-
        parameter_origin(
          service,
          op$key,
          c('docs', 'parameters', documented[[sources[[i]]]])
        )
    }
  }
  if (!is.null(body) && !identical(body_argument_name(op), body)) {
    op$body_name <- body
  }
  for (key in intersect(
    names(spec),
    c('parameter_order', 'pre_params', 'post_params')
  )) {
    spec[[key]] <- lapply(spec[[key]], renamed_arguments, aliases)
  }
  if (!is.null(spec$normalize_inputs)) {
    spec$normalize_inputs <- renamed_inputs(
      spec$normalize_inputs,
      aliases,
      op$id
    )
  }
  if (!is.null(spec$docs$parameters)) {
    spec$docs$parameters <- renamed_inputs(spec$docs$parameters, aliases, op$id)
  }
  if (length(spec$docs$examples)) {
    spec$docs$examples <- lapply(
      spec$docs$examples,
      renamed_inputs,
      aliases,
      op$id
    )
  }
  spec <- resolve_request_bindings(spec, aliases)$spec
  spec$argument_renames <- aliases
  configured$operation <- op
  configured$spec <- spec
  configured
}
