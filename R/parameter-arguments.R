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
rename_parameter_binding <- function(binding, aliases) {
  if ('from' %in% names(binding)) {
    path <- binding$from
    if (length(path) > 1L && identical(path[[1L]], 'params')) {
      binding$from[[2L]] <- renamed_arguments(path[[2L]], aliases)
    }
  } else {
    for (key in intersect(
      names(binding),
      c('object', 'array', 'compact_object', 'vector')
    )) {
      binding[[key]] <- lapply(
        binding[[key]],
        rename_parameter_binding,
        aliases
      )
    }
  }
  binding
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
  body <- if (!is.null(op$body)) body_argument_name(op)
  for (i in seq_along(op$parameters)) {
    p <- op$parameters[[i]]
    key <- paste(p$location, p$name)
    # Fix the entire layout together so renaming the first of two
    # identical spellings cannot also rename its unrelated neighbour.
    op$parameters[[i]]$public_name <- public[[i]]
    if (
      original[[i]] %in%
        names(spec$docs$parameters) &&
        is.null(configured$parameter_sources[[key]]$description)
    ) {
      configured$parameter_sources[[key]]$description <-
        parameter_origin(
          service,
          op$key,
          c('docs', 'parameters', original[[i]])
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
  if (!is.null(spec$cache$input)) {
    spec$cache$input <- renamed_arguments(spec$cache$input, aliases)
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
  if (length(spec[['request']]$arguments)) {
    spec$request$arguments <- lapply(
      spec$request$arguments,
      rename_parameter_binding,
      aliases
    )
  }
  spec$argument_renames <- aliases
  configured$operation <- op
  configured$spec <- spec
  configured
}
