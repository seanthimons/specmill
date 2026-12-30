# One public input changes per case. Try a small set of candidates, never a
# product of possible inputs. Use the schema to reject unsafe candidates.
automatic_candidates <- function(schema, value, depth = 0L, path = FALSE) {
  if (length(schema$enum)) {
    return(utils::head(as.list(schema$enum), 16L))
  }
  if (length(schema$type) != 1L || !is.null(schema$const)) {
    return(list())
  }
  if (is.raw(value)) {
    return(list(as.raw(c(1L, 0L, 255L))))
  }
  if (schema$type == 'object' && depth < 2L) {
    for (key in utils::head(names(value), 8L)) {
      other <- automatic_candidates(
        schema$properties[[key]],
        value[[key]],
        depth + 1L
      )
      if (length(other)) {
        return(lapply(other, function(x) {
          value[key] <- list(x)
          value
        }))
      }
    }
  }
  if (schema$type == 'array' && length(value)) {
    return(list(c(value, value[1L]), rev(value), value[1L]))
  }
  if (schema$type == 'boolean') {
    return(list(FALSE, TRUE))
  }
  if (schema$type %in% c('integer', 'number')) {
    return(as.list(unique(c(
      0L,
      1L,
      2L,
      -1L,
      value + 1,
      value - 1,
      schema$minimum,
      schema$maximum,
      schema$multipleOf
    ))))
  }
  if (schema$type == 'string') {
    if (!is.null(schema$format)) {
      return(switch(
        schema$format,
        date = list('2001-01-02', '2001-01-03'),
        'date-time' = list('2001-01-02T12:34:56Z'),
        email = list('offline@example.org'),
        list()
      ))
    }
    # Keep the width of string identifiers, including leading zeroes.
    if (
      is.character(value) && length(value) == 1L && grepl('^[0-9]+$', value)
    ) {
      return(lapply(c('1', '2', '0'), function(digit) {
        sub('[0-9]$', digit, value)
      }))
    }
    # Distinguish a literal percent escape from a slash in the same segment.
    values <- list('a b/+&%', 'other', 'x', '0', '')
    if (path) {
      values <- c(list('a b/+&%2F'), values)
    }
    return(values)
  }
  list()
}

automatic_alternative <- function(p, value) {
  schema <- p$validation_schema %or% p$schema
  candidates <- automatic_candidates(
    p$schema,
    value,
    path = identical(p$location, 'path')
  )
  for (candidate in candidates) {
    if (is.null(candidate) || isTRUE(all.equal(value, candidate))) {
      next
    }
    valid <- tryCatch(
      {
        check_empty_query(p, candidate)
        parameter_fixture_sourced(p, candidate)
        parameter_values(
          list(x = candidate),
          list(x = schema),
          body_value,
          list(x = p$location)
        )
        TRUE
      },
      error = function(e) FALSE
    )
    if (valid) return(number_value(candidate, p$schema))
  }
  NULL
}

# Only assert diagnostics emitted by a generated guard. In particular, an
# explicit NULL reaches the required-input guard even with a required R formal.
automatic_rejections <- function(op, p, name) {
  cases <- list()
  if (
    isTRUE(p$public_required %or% p$required) && !isTRUE(op$explicit_inputs)
  ) {
    cases$required <- list(
      value = NULL,
      message = paste('Required input:', p$name)
    )
  }
  schema <- p$validation_schema %or% p$schema
  if (
    length(schema$type) != 1L ||
      any(c('anyOf', 'allOf', 'oneOf') %in% names(schema))
  ) {
    return(cases)
  }
  prefix <- paste0('Invalid ', p$location, ' parameter ', name, ': ')
  guard <- function(value, error) {
    list(value = value, message = paste0(prefix, error))
  }
  if (schema$type %in% c('integer', 'number')) {
    if (
      !is.null(schema$minimum) && floor(schema$minimum) - 1 < schema$minimum
    ) {
      cases$minimum <- guard(
        floor(schema$minimum) - 1,
        'Invalid numeric bounds'
      )
    }
    if (
      !is.null(schema$maximum) && ceiling(schema$maximum) + 1 > schema$maximum
    ) {
      cases$maximum <- guard(
        ceiling(schema$maximum) + 1,
        'Invalid numeric bounds'
      )
    }
  }
  if (schema$type %in% c('integer', 'number')) {
    for (side in c('exclusiveMinimum', 'exclusiveMaximum')) {
      limit <- schema[[side]]
      if (is.numeric(limit)) {
        cases[[side]] <- guard(
          if (side == 'exclusiveMinimum') floor(limit) else ceiling(limit),
          'Invalid numeric bounds'
        )
      }
    }
  }
  if (schema$type == 'array') {
    if (isTRUE(schema$minItems > 0L)) {
      cases$short <- guard(list(), 'Invalid array length')
    }
    if (isTRUE(schema$maxItems >= 0L) && schema$maxItems <= 32L) {
      cases$long <- guard(
        rep(list(1L), schema$maxItems + 1L),
        'Invalid array length'
      )
    }
  }
  if (schema$type == 'string') {
    if (isTRUE(schema$minLength > 0L)) {
      cases$short <- guard('', 'Invalid string')
    }
    if (isTRUE(schema$maxLength >= 0L) && schema$maxLength <= 128L) {
      cases$long <- guard(strrep('z', schema$maxLength + 1L), 'Invalid string')
    }
  }
  if (length(schema$enum)) {
    open <- schema
    open$enum <- NULL
    for (value in automatic_candidates(open, schema$enum[[1L]])) {
      if (
        any(vapply(
          schema$enum,
          function(x) isTRUE(all.equal(value, x)),
          logical(1)
        ))
      ) {
        next
      }
      valid <- tryCatch(
        {
          body_value(value, open)
          TRUE
        },
        error = function(e) FALSE
      )
      if (valid) {
        cases$enum <- guard(value, 'Invalid enum')
        break
      }
    }
  }
  cases
}

automatic_variants <- function(op, data, minimal) {
  cases <- list()
  seen <- list(data$inputs)
  add <- function(id, inputs, error = NULL) {
    if (any(vapply(seen, identical, logical(1), inputs))) {
      return(invisible(NULL))
    }
    seen[[length(seen) + 1L]] <<- inputs
    variant <- data
    variant$inputs <- inputs
    if (is.null(error)) {
      variant$request <- automatic_request(op, inputs)
    } else {
      variant$request <- NULL
      variant$error <- error
    }
    cases[[length(cases) + 1L]] <<- automatic_case('wrapper', id, variant)
  }
  if (!is.null(minimal)) {
    add('minimal', minimal)
  }
  # Stop the number of fixtures (and the size of generated source) growing
  # quadratically with large argument lists.
  public <- parameter_names(op$parameters)
  limited <- utils::head(seq_along(public), 12L)
  for (i in limited) {
    name <- public[[i]]
    p <- op$parameters[[i]]
    if (
      !name %in% names(data$inputs) ||
        p$location == 'client' ||
        !is.null(p$public_env) ||
        identical(data$inputs[[name]], 'offline-dummy')
    ) {
      next
    }
    inputs <- data$inputs
    other <- automatic_alternative(p, inputs[[name]])
    if (is.null(other)) {
      cases[[length(cases) + 1L]] <- automatic_gap(
        paste('No distinct valid alternative for', name),
        case = paste('vary', name)
      )
    } else {
      inputs[[name]] <- other
      add(paste('vary', name), inputs)
      if (
        p$location == 'path' &&
          is.character(other) &&
          length(other) == 1L &&
          grepl('/', other, fixed = TRUE)
      ) {
        variant <- data
        variant$inputs <- inputs
        variant$request <- automatic_request(op, inputs)
        http <- automatic_http(op, variant)
        http$case <- paste('escape', name)
        cases[[length(cases) + 1L]] <- http
      }
    }
    if (
      p$location == 'query' &&
        isTRUE(p$allow_empty_value) &&
        identical(p$schema$type, 'string')
    ) {
      allowed <- tryCatch(
        {
          body_value('', p$validation_schema %or% p$schema)
          TRUE
        },
        error = function(e) FALSE
      )
      if (allowed) {
        inputs[[name]] <- ''
        add(paste('empty', name), inputs)
      }
    }
    rejections <- automatic_rejections(op, p, name)
    for (kind in names(rejections)) {
      inputs <- data$inputs
      inputs[name] <- list(rejections[[kind]]$value)
      add(paste(kind, name), inputs, rejections[[kind]]$message)
    }
  }
  if (length(public) > length(limited)) {
    cases[[length(cases) + 1L]] <- automatic_gap(
      paste(
        'Variation limit reached for',
        paste(public[-limited], collapse = ', ')
      ),
      case = 'limit'
    )
  }
  if (!is.null(op$body)) {
    name <- body_argument_name(op)
    inputs <- data$inputs
    if (isTRUE(op$body_required)) {
      add(
        paste('required', name),
        inputs[setdiff(names(inputs), name)],
        paste('Required', name)
      )
    }
    if (
      identical(op$body_media, 'application/json') &&
        identical(op$body$type, 'object') &&
        length(op$body$required) &&
        is.list(inputs[[name]]) &&
        length(names(inputs[[name]])) &&
        !any(c('allOf', 'oneOf', 'anyOf') %in% names(op$body))
    ) {
      incomplete <- inputs
      key <- op$body$required[[1L]]
      incomplete[[name]][key] <- NULL
      add(
        paste('required', name, key),
        incomplete,
        paste0('Invalid ', name, ': Missing required fields')
      )
    }
    if (name %in% names(inputs) && !form_media(op$body_media)) {
      for (value in automatic_candidates(op$body, inputs[[name]])) {
        if (isTRUE(all.equal(value, inputs[[name]]))) {
          next
        }
        if (!is.raw(value)) {
          value <- tryCatch(body_value(value, op$body), error = function(e) {
            NULL
          })
        }
        if (!is.null(value)) {
          inputs[[name]] <- value
          add(paste('vary', name), inputs)
          break
        }
      }
    }
  }
  cases
}
