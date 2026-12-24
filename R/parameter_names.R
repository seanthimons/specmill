parameter_names <- function(parameters) {
  result <- make.names(vapply(
    parameters,
    function(p) p$public_name %or% p$name,
    character(1)
  ))
  reserved <- grepl('^\\.\\.([0-9]+|\\.)$', result)
  result[reserved] <- paste0('value', result[reserved])
  make.unique(result)
}

# The wrapper's request-body argument: the configured name, else `body` made
# unique against the public parameter names (`body.1` when a parameter has it).
body_argument_name <- function(op) {
  op$body_name %or%
    tail(make.unique(c(parameter_names(op$parameters), 'body')), 1L)
}

# Keep the renderer and the compatibility preview in the same public order.
# Input indices still refer to the original parameters, followed by the body.
wrapper_formals <- function(op, spec, pages = op$paginate) {
  inputs <- c(
    parameter_names(op$parameters),
    if (!is.null(op$body)) body_argument_name(op)
  )
  order <- unlist(spec$parameter_order, use.names = FALSE)
  positions <- if (length(order)) {
    match(c(order, setdiff(inputs, order)), inputs)
  } else {
    seq_along(inputs)
  }
  controls <- if (!is.null(pages)) {
    c(all_pages = 'TRUE', max_pages = r_literal(pages$max_pages))
  }
  list(
    inputs = inputs,
    positions = positions,
    controls = controls,
    arguments = c(inputs[positions], names(controls))
  )
}
