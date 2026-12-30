# Build short request histories directly from declared settings. The client
# must advance, partition, merge and stop on its own.
automatic_parameter <- function(op, name, location = c('path', 'query')) {
  at <- which(vapply(
    op$parameters,
    function(p) {
      identical(p$name, name) && p$location %in% location
    },
    logical(1)
  ))
  if (length(at) != 1L) {
    stop('Ambiguous iteration input: ', name)
  }
  list(
    name = parameter_names(op$parameters)[[at]],
    parameter = op$parameters[[at]]
  )
}

automatic_batch_inputs <- function(op, inputs) {
  iteration <- op$iterate
  if (length(iteration$input)) {
    stop('Supply a reviewed example for this dynamic batch binding')
  }
  if (!is.null(iteration$fan_out)) {
    field <- automatic_parameter(op, iteration$fan_out)
    name <- field$name
    first <- inputs[[name]]
    other <- automatic_alternative(field$parameter, first)
    size <- 1L
    values <- c(first, other %or% first, first)
  } else {
    name <- body_argument_name(op)
    body <- inputs[[name]]
    if (!length(body)) {
      stop('Supply a nonempty split-body example')
    }
    binding <- op$batch$max_items
    limit <- if (is.list(binding)) {
      as.integer(min(binding$default, binding$cap, 3L))
    } else {
      as.integer(binding)
    }
    if (limit > 32L && is.null(iteration)) {
      return(list(name = name, values = body[1L], large = TRUE))
    }
    size <- if (limit > 5L && isTRUE(iteration$split)) 2L else limit
    first <- body[1L]
    second <- body[if (length(body) > 1L) 2L else 1L]
    if (identical(first, second)) {
      schema <- if (identical(op$text_encoding, 'lines')) {
        op$body
      } else {
        op$body$items
      }
      for (candidate in automatic_candidates(schema, first[[1L]])) {
        if (isTRUE(all.equal(first[[1L]], candidate))) {
          next
        }
        valid <- tryCatch(body_value(candidate, schema), error = function(e) {
          NULL
        })
        if (!is.null(valid)) {
          second[[1L]] <- valid
          break
        }
      }
    }
    values <- rep(first, size + 1L)
    values[2L] <- second
    if (size == 1L) {
      values <- c(values, first)
    }
    if (isTRUE(op$body$minItems > 1L)) {
      stop('Review a batch fixture that satisfies the minimum array length')
    }
  }
  list(
    name = name,
    size = size,
    values = values,
    override = if (isTRUE(iteration$split) && size < limit) size
  )
}

automatic_pages <- function(op, inputs) {
  pg <- op$paginate
  field <- automatic_parameter(op, pg$parameter, pg$location)
  name <- field$name
  p <- field$parameter
  if (!isTRUE(p$public_required %or% p$required)) {
    inputs[[name]] <- NULL
  }
  start <- inputs[[name]] %or% parameter_default(p)
  if (pg$mode == 'cursor') {
    positions <- if (identical(p$schema$type, 'string')) {
      setdiff(c('next-a', 'next-b', 'next-c'), start)[1:2]
    } else {
      (start %or% 0L) + 1:2
    }
  } else {
    if (pg$mode == 'offset') {
      size <- automatic_parameter(op, pg$size_parameter, 'query')$name
      inputs[[size]] <- NULL
    }
    positions <- start + 1:2 * (pg$page_size %or% 1L)
  }
  if (length(positions) != 2L || anyNA(positions)) {
    stop('Supply a usable page start')
  }
  calls <- c(
    list(inputs),
    lapply(positions, function(position) {
      inputs[[name]] <- position
      inputs
    })
  )
  list(calls = calls, tokens = if (pg$mode == 'cursor') positions)
}

automatic_sequences <- function(op, data) {
  pg <- op$paginate
  it <- op$iterate
  inputs <- data$inputs
  batch <- if (length(it) || !is.null(op$batch$max_items)) {
    automatic_batch_inputs(op, inputs)
  }
  if (is.list(op$batch$max_items)) {
    data$limit_env <- op$batch$max_items$env
    data$limit_value <- batch$size
  }
  if (length(batch)) {
    inputs[[batch$name]] <- batch$values[1L]
  }
  pages <- if (length(pg)) automatic_pages(op, inputs)
  if (length(pg)) {
    inputs <- pages$calls[[1L]]
    inputs$all_pages <- FALSE
  }
  data$inputs <- inputs
  data$request <- automatic_request(op, inputs)
  data$combined <- length(it) > 0L
  callbacks <- Filter(
    is.character,
    list(
      items = pg$items,
      next_cursor = pg$next_cursor,
      on_limit = pg$on_limit,
      completed = if (!identical(pg$completed, 'empty')) pg$completed,
      empty = it$empty,
      warning = it$warning
    )
  )
  if (anyDuplicated(unlist(callbacks))) {
    stop('Review shared iteration callbacks')
  }
  data$callbacks <- callbacks
  cases <- list(automatic_case('wrapper', 'request', data))
  http <- automatic_http(op, data)
  if (!is.null(http$reason)) {
    return(c(cases, list(http)))
  }
  data <- http$data
  data$wire <- NULL
  data$tokens <- pages$tokens
  data$batch_limit <- batch$override
  wire <- function(args) {
    request <- automatic_request(op, args)
    automatic_http(op, list(request = request))$data$wire
  }
  scenario <- function(layer, id, args, sends, ids, ...) {
    details <- c(data, list(wires = lapply(sends, wire), ids = ids, ...))
    details$inputs <- args
    case <- automatic_case(layer, id, details)
    case$run <- 'sequence'
    cases[[length(cases) + 1L]] <<- case
  }
  scenario('http', 'request', inputs, list(inputs), 1L)
  if (isTRUE(batch$large)) {
    cases[[length(cases) + 1L]] <- automatic_gap(
      'Review fixed batch limits above 32 items',
      'batch',
      'boundary'
    )
    batch <- NULL
  }
  bytes <- op$batch$max_bytes
  if (!is.null(bytes)) {
    if (
      identical(op$body_media, 'application/octet-stream') && bytes <= 4096L
    ) {
      edge <- over <- inputs
      arg <- body_argument_name(op)
      edge[[arg]] <- raw(bytes)
      over[[arg]] <- raw(bytes + 1L)
      scenario('batch', 'byte boundary', edge, list(edge), 1L)
      scenario(
        'batch',
        'byte overflow',
        over,
        list(),
        integer(),
        error = 'Batch exceeds max_bytes'
      )
    } else {
      cases[[length(cases) + 1L]] <- automatic_gap(
        'Supply a reviewed payload at the configured byte limit',
        'batch',
        'byte boundary'
      )
    }
  }
  for (stage in names(callbacks)) {
    cases[[length(cases) + 1L]] <- automatic_gap(
      paste('Review', callbacks[[stage]], 'with a client response fixture'),
      if (stage %in% c('empty', 'warning')) 'batch' else 'pagination',
      stage
    )
  }
  if (length(pg)) {
    calls <- pages$calls
    args <- calls[[1L]]
    args$all_pages <- TRUE
    args$max_pages <- 3L
    meta <- function(why, requests, count) {
      if (!length(it) && pg$metadata) {
        list(requests = requests, item_count = count, stop_reason = why)
      }
    }
    scenario(
      'pagination',
      'pages',
      args,
      calls,
      c(1L, 2L, 0L),
      pagination = meta(
        if (pg$stop_on_empty) 'empty_page' else 'max_pages',
        3L,
        2L
      )
    )
    if (pg$mode == 'cursor') {
      scenario(
        'pagination',
        'repeated cursor',
        args,
        calls[1:2],
        1:2,
        repeated = TRUE,
        error = 'Repeated pagination cursor or link'
      )
    }
    args$max_pages <- 2L
    scenario(
      'pagination',
      'limit',
      args,
      calls[1:2],
      1:2,
      pagination = meta('max_pages', 2L, 2L)
    )
    if (is.null(it)) {
      scenario(
        'pagination',
        'failure',
        args,
        calls[1:2],
        c(1L, -1L),
        error = if (pg$error_policy == 'stop') 'HTTP 404',
        discard = pg$error_policy == 'empty',
        pagination = meta(
          'request_error',
          2L,
          if (pg$error_policy == 'empty') 0L else 1L
        )
      )
    }
  }
  if (length(batch)) {
    name <- batch$name
    size <- batch$size
    values <- batch$values
    chunk <- function(value) {
      inputs[[name]] <- value
      inputs
    }
    edge <- chunk(values[seq_len(size)])
    over <- chunk(values[seq_len(size + 1L)])
    sends <- list(edge, chunk(values[size + 1L]))
    if (size > 1L) {
      scenario('batch', 'boundary', edge, list(edge), 1L)
    }
    if (is.null(it)) {
      scenario(
        'batch',
        'over',
        over,
        list(),
        integer(),
        error = if (isTRUE(op$body$maxItems <= size)) {
          'Invalid array length'
        } else {
          'Batch exceeds max_items'
        }
      )
      return(cases)
    }
    scenario('batch', 'over', over, sends, 1:2)
    if (size == 1L) {
      scenario('batch', 'duplicates', chunk(values), c(sends, list(edge)), 1:3)
    }
    policy <- if (is.list(it$on_error)) it$on_error$multiple else it$on_error
    scenario(
      'batch',
      'failure',
      over,
      sends,
      c(1L, -1L),
      error = if (policy == 'stop') 'HTTP 404',
      failed = if (policy == 'drop' && it$metadata) {
        paste(as.character(unlist(values[size + 1L])), collapse = ', ')
      }
    )
    if (length(pg) && pg$stop_on_empty) {
      args <- over
      args$all_pages <- TRUE
      args$max_pages <- 3L
      paired <- do.call(
        c,
        lapply(sends, function(send) {
          send$all_pages <- NULL
          automatic_pages(op, send)$calls[1:2]
        })
      )
      scenario('combined', 'pages per batch', args, paired, c(1L, 0L, 2L, 0L))
    }
  }
  cases
}
