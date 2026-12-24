# Use the same value for generation checks and the emitted R argument default.
parameter_default <- function(p) {
  value <- if ('public_default' %in% names(p)) {
    p$public_default
  } else {
    p$schema$default
  }
  if (identical(p$schema$type, 'array') && is.list(value)) {
    value <- if (length(value)) {
      unlist(value, use.names = FALSE)
    } else {
      switch(
        p$schema$items$type[[1L]],
        string = character(),
        integer = integer(),
        number = numeric(),
        boolean = logical()
      )
    }
  }
  number_value(value, p$schema)
}

# Inspect array elements after the same conversion used in R formals.
check_empty_query <- function(p, value) {
  if (p$location != 'query' || isTRUE(p$allow_empty_value)) {
    return(invisible())
  }
  if (is.list(value) && identical(p$schema$type, 'array')) {
    value <- unlist(value, use.names = FALSE)
  }
  if (is.character(value) && any(!nzchar(value))) {
    stop('Empty query parameter: ', p$name, call. = FALSE)
  }
}

# Reuse the encoder from our own shipped template. Never execute a client
# helper or prepare an HTTP request when checking examples and defaults.
parameter_encoder <- function() {
  request <- parse(text = request_helper_template())[[1L]][[3L]]
  statements <- as.list(body(eval(request, baseenv())))
  # encode_parameter() calls the template's wire_text(), so take both.
  wanted <- Filter(
    function(x) {
      is.call(x) &&
        identical(x[[1L]], as.name('<-')) &&
        as.character(x[[2L]])[1L] %in% c('encode_parameter', 'wire_text')
    },
    statements
  )
  runtime <- new.env(parent = baseenv())
  for (x in wanted) {
    eval(x, runtime)
  }
  if (!is.function(runtime$encode_parameter)) {
    stop('Missing parameter encoder in request template')
  }
  function(value, p) {
    p$style <- p$style %or%
      if (p$location %in% c('path', 'header')) 'simple' else 'form'
    p$explode <- p$explode %or% (p$style == 'form')
    runtime$encode_parameter(value, p)
  }
}

# Catalogue rows and diagnostics refer to the original field, even when
# the wrapper gives it a different public name.
parameter_input_record <- function(records, p, name = 'name') {
  Find(
    function(x) {
      identical(x$location, p$location) && identical(x[[name]], p$name)
    },
    records
  )
}

parameter_default_diagnostics <- function(
  operation,
  native_transport = TRUE,
  rules = list()
) {
  diagnostics <- list()
  encode <- NULL
  conflicts <- Filter(
    function(x) x$field == 'default' && x$status == 'ambiguous',
    rules
  )
  for (p in operation$parameters) {
    if (
      !p$location %in% c('path', 'query', 'header', 'cookie') ||
        isTRUE(p$public_required %or% p$required) ||
        !is.null(p$public_env)
    ) {
      next
    }
    origin <- if ('public_default' %in% names(p)) 'configuration' else 'schema'
    conflict <- parameter_input_record(conflicts, p)
    rule <- conflict$effective_source %or% p$default_rule
    if (!is.null(rule)) {
      origin <- 'catalogue'
    }
    value <- if ('public_default' %in% names(p)) {
      p$public_default
    } else {
      p$schema$default
    }
    # A page or offset loop needs a numeric position before its first request.
    pg <- operation$paginate
    position <- !is.null(rule) &&
      isTRUE(pg$mode %in% c('page', 'offset')) &&
      identical(p$name, pg$parameter) &&
      identical(p$location, pg$location)
    if (is.null(value) && !position && is.null(conflict)) {
      next
    }
    phase <- 'schema'
    error <- tryCatch(
      {
        if (!is.null(conflict)) {
          phase <- 'conflict'
          value <- NULL
          stop('Conflicting parameter rules at the same scope')
        }
        if (!is.null(rule)) {
          shape <- parameter_rule_shape_problem(value, p)
          if (!is.null(shape)) stop(shape)
        }
        if (
          position &&
            (!is.numeric(value) ||
              length(value) != 1L ||
              !is.finite(value) ||
              value < 0 ||
              value != floor(value) ||
              value > 2^53 - 1)
        ) {
          stop('pagination.start requires a nonnegative integer position')
        }
        parameter_values(
          setNames(list(value), p$name),
          setNames(list(p$validation_schema %or% p$schema), p$name),
          body_value,
          setNames(list(p$location), p$name)
        )
        # Validate the original container before converting a JSON/YAML array
        # into its R vector representation. Never flatten an invalid default.
        value <- parameter_default(p)
        phase <- 'transport'
        check_empty_query(p, value)
        if (native_transport || !is.null(rule)) {
          if (is.null(encode)) {
            encode <- parameter_encoder()
          }
          encode(value, p)
        }
        NULL
      },
      error = identity
    )
    if (is.null(error)) {
      next
    }
    diagnostics[[length(diagnostics) + 1L]] <- list(
      id = operation$id,
      service = operation$service,
      key = operation$key,
      source = operation$source,
      status = 'unsupported',
      parameter = p$name,
      location = p$location,
      default_origin = origin,
      default = value,
      classification = 'review_required',
      code = paste0('parameter_default_', phase),
      source_location = if (origin == 'schema') {
        schema_location(p$source_location %or% '#', 'default')
      } else {
        p$source_location %or% '#'
      },
      configuration_setting = if (!is.null(rule)) {
        rule
      } else if (origin == 'configuration') {
        paste0('parameters["', p$location, ' ', p$name, '"].default')
      } else {
        NULL
      },
      reason = paste0(
        'Invalid ',
        origin,
        ' default for ',
        p$location,
        ' parameter ',
        p$name,
        if (!is.null(rule)) paste0(' from ', rule),
        if (is.null(conflict)) {
          paste0(' (', substr(r_literal(value), 1L, 160L), ')')
        },
        ': ',
        conditionMessage(error)
      ),
      guidance = paste0(
        if (!is.null(rule)) paste0('Review ', rule, '. '),
        if (position) {
          'Set pagination.start or a valid starting default with parameters["'
        } else {
          'Set an explicit valid default or NULL omission with parameters["'
        },
        p$location,
        ' ',
        p$name,
        '"]; default annotations are not schema assertions.'
      )
    )
  }
  diagnostics
}
