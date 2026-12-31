# Inherited pagination applies only where its parameter exists; an operation-level
# setting must fit. Paging is explicit: nothing is inferred from parameter names.
pagination_settings <- function(
  operation,
  pagination,
  explicit,
  check_start = TRUE
) {
  if (!length(pagination)) {
    return(NULL)
  }
  missing <- c('mode', 'parameter')[vapply(
    c('mode', 'parameter'),
    function(name) is.null(pagination[[name]]),
    logical(1)
  )]
  if (length(missing)) {
    stop(
      'pagination requires ',
      paste(missing, collapse = ' and '),
      ': ',
      operation$id
    )
  }
  cursor <- identical(pagination$mode, 'cursor')
  if (cursor && is.null(pagination$next_cursor)) {
    stop('Cursor pagination requires next_cursor: ', operation$id)
  }
  if (!cursor && !is.null(pagination$next_cursor)) {
    stop('pagination.next_cursor requires cursor mode: ', operation$id)
  }
  hit <- Filter(
    function(p) {
      p$name == pagination[['parameter']] &&
        p$location %in%
          (if (cursor) c('path', 'query', 'client') else c('path', 'query'))
    },
    operation$parameters
  )
  if (
    !length(hit) ||
      !isTRUE(
        hit[[1L]]$schema$type %in%
          (if (cursor) {
            c('string', 'integer', 'number')
          } else {
            c('integer', 'number')
          })
      )
  ) {
    if (length(explicit)) {
      stop(
        if (cursor) {
          paste0(
            'pagination.parameter must name a string, integer or number ',
            'path, query or client '
          )
        } else {
          'pagination.parameter must name an integer or number path or query '
        },
        'parameter: ',
        operation$id
      )
    }
    return(NULL)
  }
  p <- hit[[1L]]
  if (
    cursor &&
      !is.null(pagination[['start']]) &&
      (is.character(pagination[['start']]) !=
        identical(p$schema$type, 'string') ||
        identical(p$schema$type, 'integer') &&
          pagination[['start']] != trunc(pagination[['start']]))
  ) {
    if (!length(explicit)) {
      return(NULL)
    }
    stop(
      'pagination.start must match the type of cursor parameter ',
      p$name,
      ': ',
      operation$id
    )
  }
  required <- isTRUE(p$public_required %or% p$required)
  if (!is.null(pagination[['start']]) && required) {
    stop(
      'pagination.start sets the default of an optional parameter, but ',
      p$name,
      ' is required: ',
      operation$id
    )
  }
  if (!is.null(pagination[['start']]) && 'public_default' %in% names(p)) {
    stop(
      'pagination.start conflicts with the default configured for ',
      p$name,
      '; set one of them: ',
      operation$id
    )
  }
  if (
    check_start &&
      !cursor &&
      !required &&
      is.null(pagination[['start']]) &&
      is.null(p$default_rule) &&
      is.null(parameter_default(p))
  ) {
    stop(
      'pagination.start is required because ',
      p$name,
      ' has no default: ',
      operation$id
    )
  }
  offset <- identical(pagination$mode, 'offset')
  if (offset) {
    size <- Filter(
      function(parameter) {
        parameter$name == pagination$size_parameter &&
          parameter$location == 'query'
      },
      operation$parameters
    )
    if (
      length(size) != 1L || !size[[1L]]$schema$type %in% c('integer', 'number')
    ) {
      stop('Offset page size must name a numeric query parameter')
    }
    if (isTRUE(size[[1L]]$public_required %or% size[[1L]]$required)) {
      stop('Pagination page size requires an optional public parameter')
    }
    if ('public_default' %in% names(size[[1L]])) {
      stop(
        'pagination.page_size conflicts with the configured parameter default'
      )
    }
    if (
      !is.null(size[[1L]]$schema$maximum) &&
        pagination$page_size > size[[1L]]$schema$maximum
    ) {
      stop('Pagination page size exceeds the source limit')
    }
  }
  c(
    if (offset) {
      list(
        size_parameter = pagination$size_parameter,
        page_size = as.integer(pagination$page_size)
      )
    },
    list(
      mode = pagination$mode,
      parameter = p$name,
      location = p$location,
      start = pagination[['start']],
      completed = pagination[['completed']] %or% 'empty',
      max_pages = as.integer(pagination[['max_pages']] %or% 100L),
      metadata = !isFALSE(pagination[['metadata']]),
      next_cursor = pagination$next_cursor,
      items = pagination$items,
      error_policy = pagination$error_policy %or% 'stop',
      warn_limits = !isFALSE(pagination$warn_limits),
      warn_errors = !isFALSE(pagination$warn_errors),
      stop_on_empty = !isFALSE(pagination$stop_on_empty),
      on_limit = pagination$on_limit
    )
  )
}

pagination_default_field <- function(p, pg) {
  if (
    !is.null(pg$start) &&
      identical(p$name, pg$parameter) &&
      identical(p$location, pg$location)
  ) {
    return('start')
  }
  if (
    identical(pg$mode, 'offset') &&
      identical(p$name, pg$size_parameter) &&
      identical(p$location, 'query')
  ) {
    return('page_size')
  }
  NULL
}

apply_pagination_defaults <- function(op) {
  if (!is.null(op$paginate)) {
    for (index in seq_along(op$parameters)) {
      field <- pagination_default_field(op$parameters[[index]], op$paginate)
      if (!is.null(field)) {
        op$parameters[[index]]$public_default <- op$paginate[[field]]
      }
    }
  }
  op
}

transport_arguments <- function(operation) {
  c(
    if (!is.null(operation$server)) 'server',
    if (!is.null(operation$server_resolver)) 'server_resolver',
    if (length(operation$request_controls)) 'request_controls',
    if (!is.null(operation$response_policy)) 'response_policy',
    if (any(vapply(operation$parameters, extended_parameter, logical(1)))) {
      'parameter_serialization'
    },
    if (
      any(vapply(
        operation$parameters,
        function(p) p$location == 'cookie',
        logical(1)
      ))
    ) {
      'cookies'
    },
    if (length(operation$batch)) 'batch',
    if (!is.null(operation$auth)) 'auth',
    if (
      any(vapply(
        operation$parameters,
        function(p) p$location == 'header',
        logical(1)
      ))
    ) {
      'headers'
    },
    if (
      any(vapply(
        operation$parameters,
        function(p) {
          p$location == 'query' &&
            identical(p$schema$type, 'array') &&
            !extended_parameter(p)
        },
        logical(1)
      ))
    ) {
      'query_serialization'
    },
    if (
      !is.null(operation$body_media) &&
        operation$body_media != 'application/json'
    ) {
      'body_media'
    },
    if (form_media(operation$body_media)) c('body_encoding', 'form_schema')
  )
}

# Use the same effective batch settings in the renderer and argument preview.
configure_batch_limits <- function(op, operation_spec, service) {
  batch <- Filter(Negate(is.null), operation_spec$batch %or% list())
  client_split <- isTRUE(op$explicit_inputs) && !is.null(batch$input)
  op$batch <- if (is.null(op$body) && !client_split) {
    list()
  } else {
    batch[intersect(names(batch), c('max_items', 'max_bytes'))]
  }
  if (
    !is.null(op$batch$max_items) &&
      !client_split &&
      !identical(op$body$type, 'array') &&
      !(identical(op$body_media, 'text/plain') &&
        identical(op$text_encoding, 'lines'))
  ) {
    if (!is.null(service$operations[[op$key]]$batch$max_items)) {
      stop('max_items requires a top-level array request body: ', op$id)
    }
    op$batch$max_items <- NULL
  }
  if (
    length(op$batch) &&
      !client_split &&
      (is.null(op$body) ||
        !op$body_media %in%
          c('application/json', 'application/octet-stream', 'text/plain'))
  ) {
    stop('Batch limits require a supported request body: ', op$id)
  }
  op$iterate <- iteration_settings(
    op,
    batch,
    service$operations[[op$key]]$batch %or% list()
  )
  op
}

# Inherited fan_out/split apply only where they fit; operation-level settings must fit.
iteration_settings <- function(operation, batch, explicit) {
  fan_out <- batch$fan_out
  if (!is.null(fan_out)) {
    hit <- Filter(
      function(p) {
        p$name == fan_out &&
          (p$location %in%
            c('path', 'query') ||
            (isTRUE(operation$explicit_inputs) && p$location == 'client'))
      },
      operation$parameters
    )
    scalar <- length(hit) &&
      isTRUE(
        length(hit[[1L]]$schema$type) > 0L &&
          all(
            hit[[1L]]$schema$type %in%
              c(
                'string',
                'integer',
                'number',
                'boolean',
                if (isTRUE(operation$explicit_inputs)) 'any'
              )
          )
      )
    if (!scalar) {
      if (!is.null(explicit$fan_out)) {
        stop(
          'batch.fan_out must name a scalar path or query parameter or explicit client input: ',
          operation$id
        )
      }
      fan_out <- NULL
    }
  }
  input <- batch$input
  if (
    !is.null(input) &&
      (!isTRUE(operation$explicit_inputs) ||
        !input %in% vapply(operation$parameters, `[[`, character(1), 'name'))
  ) {
    stop('batch.input must name an explicit client input: ', operation$id)
  }
  split <- isTRUE(batch$split) && !is.null(operation$batch$max_items)
  if (isTRUE(explicit$split) && !split) {
    stop(
      'batch.split requires batch.max_items on a top-level array request body: ',
      operation$id
    )
  }
  if (!is.null(fan_out) && split) {
    stop('batch.fan_out and batch.split cannot be combined: ', operation$id)
  }
  if (is.null(fan_out) && !split) {
    if (!is.null(explicit$concurrency)) {
      stop(
        'batch.concurrency requires batch.fan_out or batch.split: ',
        operation$id
      )
    }
    if (!is.null(explicit$metadata)) {
      stop(
        'batch.metadata requires batch.fan_out or batch.split: ',
        operation$id
      )
    }
    if (!is.null(explicit$on_error)) {
      stop(
        'batch.on_error requires batch.fan_out or batch.split: ',
        operation$id
      )
    }
    if (!is.null(explicit$empty)) {
      stop(
        'batch.empty requires batch.fan_out or batch.split: ',
        operation$id
      )
    }
    if (!is.null(explicit$warning)) {
      stop(
        'batch.warning requires batch.fan_out or batch.split: ',
        operation$id
      )
    }
    if (!is.null(explicit$fallback_warning)) {
      stop(
        'batch.fallback_warning requires batch.fan_out or batch.split: ',
        operation$id
      )
    }
    return(NULL)
  }
  on_error <- batch$on_error %or% 'stop'
  if (!is.null(explicit$empty) && !any(unlist(on_error) == 'drop')) {
    stop('batch.empty requires batch.on_error: drop: ', operation$id)
  }
  if (!is.null(explicit$warning) && !any(unlist(on_error) == 'drop')) {
    stop('batch.warning requires batch.on_error: drop: ', operation$id)
  }
  # Without a formatter the default warning is already emitted, and
  # `warning: false` asks for none, so the fallback has nothing to replace.
  if (
    isTRUE(batch$fallback_warning) &&
      (is.null(batch$warning) || isFALSE(batch$warning))
  ) {
    stop(
      'batch.fallback_warning requires a batch.warning function: ',
      operation$id
    )
  }
  list(
    fan_out = fan_out,
    concurrency = batch$concurrency,
    input = input,
    split = split,
    on_error = on_error,
    empty = batch$empty,
    metadata = !isFALSE(batch$metadata),
    warning = batch$warning,
    fallback_warning = isTRUE(batch$fallback_warning)
  )
}

#' Render one wrapper as R source text
#'
#' Render an operation record with explicit helper, request, hook, and
#' documentation settings.
#'
#' @param spec Client specification with files, helper, optional hooks and renderer.
#' @param operation Supported operation record or named list of records.
#' @return A single character string containing generated wrapper source and optional roxygen comments.
#' @details This low-level function returns text only; it does not validate an
#'   entire project, run roxygen, write files, or check ownership. Prefer
#'   generate_client() for normal maintenance. The default helper takes method,
#'   path, path_params, query, and body. JSON array values should remain R lists to
#'   preserve one-element arrays. Set `operation$guard_literals <- TRUE` to wrap
#'   literal defaults as `base::evalq(..., envir = base::baseenv())`;
#'   generate_client() sets it only when the client's functions or imports shadow
#'   a base data constructor such as `c` or `list`. It defaults to FALSE, which
#'   matches generation for most clients.
#' @seealso [Step-by-step guide](https://seanthimons.github.io/specmill/articles/configuration.html).
#' @examples
#' schema <- system.file('catalogue/schema.json', package = 'specmill')
#' op <- read_operations(schema)$operations$get_item
#' cat(render_operation(op, list(helper = 'api_request')))
#' @export
render_operation <- function(operation, spec) {
  guard <- literal_state$guard
  literal_state$guard <- operation$guard_literals %or% FALSE
  on.exit(
    {
      literal_state$guard <- guard
    },
    add = TRUE
  )
  helper <- spec$helper
  callback <- spec$hook_callback %or% 'run_hook'
  if (operation$name %in% c(helper, callback)) {
    stop('Wrapper name collides with a helper or callback: ', operation$name)
  }
  stopifnot(
    identical(make.names(helper), helper),
    identical(make.names(callback), callback)
  )
  params <- operation$parameters
  default_diagnostics <- if (identical(spec$implementation, 'existing')) {
    list()
  } else {
    parameter_default_diagnostics(
      operation,
      native_transport = is.null(spec[['request']])
    )
  }
  if (length(default_diagnostics)) {
    problem <- default_diagnostics[[1L]]
    schema_problem(
      problem$code,
      problem$classification,
      problem$reason,
      problem$source_location
    )
  }
  input_names <- vapply(params, `[[`, character(1), 'name')
  layout <- wrapper_formals(operation, spec)
  formal_names <- layout$inputs
  mapping <- setNames(
    formal_names[seq_along(input_names)],
    vapply(params, function(p) paste(p$location, p$name), character(1))
  )
  signature <- vapply(
    seq_along(params),
    function(i) {
      paste0(
        formal_names[[i]],
        if (!is.null(params[[i]]$public_env)) {
          paste0(
            ' = base::Sys.getenv(',
            r_literal(params[[i]]$public_env),
            ', unset = "")'
          )
        } else if (
          !isTRUE(params[[i]]$public_required %or% params[[i]]$required)
        ) {
          paste0(' = ', r_literal(parameter_default(params[[i]])))
        } else {
          ''
        }
      )
    },
    character(1)
  )
  body_name <- if (!is.null(operation$body)) tail(formal_names, 1L) else NULL
  limit_binding <- operation$batch$max_items
  dynamic_limit <- is.list(limit_binding)
  if (dynamic_limit) {
    limit_name <- tail(
      make.unique(c(
        formal_names,
        helper,
        callback,
        operation$response_policy,
        operation$iterate$empty,
        '.batch_limit'
      )),
      1L
    )
  }
  text_operation <- operation
  if (dynamic_limit) {
    text_operation$batch$max_items <- as.name(limit_name)
  }
  transport_batch <- operation$batch
  if (!is.null(operation$iterate$input)) {
    transport_batch$max_items <- NULL
  }
  if (identical(operation$body_media, 'text/plain')) {
    transport_batch <- transport_batch[setdiff(
      names(transport_batch),
      'max_items'
    )]
  } else if (dynamic_limit && is.null(operation$iterate$input)) {
    transport_batch$max_items <- as.name(limit_name)
    transport_batch <- as.call(c(list(quote(base::list)), transport_batch))
  }
  line_body <- !is.null(body_name) &&
    identical(operation$body_media, 'text/plain') &&
    identical(operation$text_encoding, 'lines')
  if (line_body) {
    operation$text_body_reference <- setNames(
      tail(
        make.unique(c(
          formal_names,
          helper,
          callback,
          operation$response_policy,
          operation$iterate$empty,
          if (dynamic_limit) limit_name,
          '.text_body'
        )),
        1L
      ),
      body_name
    )
  }
  # A split body may exceed the per-request item limit; each chunk is checked by the helper.
  whole <- operation
  if (isTRUE(operation$iterate$split)) {
    whole$body$maxItems <- NULL
    whole$batch$max_items <- NULL
  }
  if (!is.null(body_name)) {
    signature <- c(
      signature,
      paste0(body_name, if (!operation$body_required) ' = NULL' else '')
    )
  }
  signature <- signature[layout$positions]
  pg <- operation$paginate
  page_formal <- if (!is.null(pg)) {
    mapping[[paste(pg$location, pg$parameter)]]
  }
  if (length(layout$controls)) {
    signature <- c(
      signature,
      paste(names(layout$controls), '=', layout$controls)
    )
  }
  refs <- function(location) {
    selected <- Filter(function(p) p$location == location, params)
    paste0(
      'base::list(',
      paste(
        vapply(
          selected,
          function(p) {
            paste0(
              r_literal(p$name),
              ' = params[[',
              r_literal(mapping[[paste(p$location, p$name)]]),
              ']]'
            )
          },
          character(1)
        ),
        collapse = ', '
      ),
      ')'
    )
  }
  private <- config_data(spec$private_params)
  if (length(intersect(names(private), formal_names))) {
    stop('Private parameters collide with public formals')
  }
  state_parameters <- c(formal_names, names(private))
  if (
    length(setdiff(
      unlist(spec[['pre_params']], use.names = FALSE),
      state_parameters
    ))
  ) {
    stop('Unknown pre_params selection')
  }
  if (
    length(setdiff(
      unlist(spec[['post_params']], use.names = FALSE),
      state_parameters
    ))
  ) {
    stop('Unknown post_params selection')
  }
  deferred <- unlist(spec$defer_inputs, use.names = FALSE)
  if (
    !is.null(operation$iterate$input) && operation$iterate$input %in% deferred
  ) {
    stop('batch.input must name an eager input')
  }
  client_inputs <- formal_names[which(vapply(
    params,
    function(p) identical(p$location, 'client'),
    logical(1)
  ))]
  if (length(setdiff(deferred, client_inputs))) {
    stop('defer_inputs must name client inputs, not native wire parameters')
  }
  if (length(intersect(deferred, names(spec$normalize_inputs)))) {
    stop('defer_inputs cannot select normalize_inputs values')
  }
  original_post_params <- identical(spec$post_params_source, 'original')
  original_params_name <- tail(
    make.unique(c(state_parameters, 'original_params')),
    1L
  )
  combined_post <- identical(spec$post_response_scope, 'combined')
  request_paging <- spec$request$pagination
  normalizers <- spec$normalize_inputs
  unknown <- setdiff(names(normalizers), formal_names)
  if (length(unknown)) {
    stop(
      'Unknown public input in normalize_inputs: ',
      paste(unknown, collapse = ', ')
    )
  }
  lines <- c(
    '# Generated with specmill; do not edit by hand.',
    paste0(
      operation$name,
      ' <- function(',
      paste(signature, collapse = ', '),
      ') {'
    ),
    vapply(
      names(normalizers),
      function(name) {
        paste0(
          '  ',
          name,
          ' <- base::get(',
          r_literal(normalizers[[name]]),
          ', envir = base::parent.env(base::environment()), mode = "function", inherits = TRUE)(',
          name,
          ')'
        )
      },
      character(1)
    ),
    if (dynamic_limit) {
      paste0(
        '  ',
        limit_name,
        ' <- .api_validation$batch_limit(',
        r_literal(limit_binding$env),
        ', ',
        r_literal(limit_binding$default),
        ', ',
        r_literal(limit_binding$cap),
        ')'
      )
    },
    paste0(
      '  params <- base::list(',
      paste(
        vapply(
          formal_names,
          function(n) {
            paste0(
              r_literal(n),
              ' = ',
              if (n %in% deferred) 'function() ' else '',
              n
            )
          },
          character(1)
        ),
        collapse = ', '
      ),
      ')'
    )
  )
  if (length(private)) {
    lines[length(lines)] <- paste0(
      '  params <- base::c(',
      sub('^  params <- ', '', tail(lines, 1L)),
      ', ',
      r_literal(private),
      ')'
    )
  }
  if (original_post_params) {
    original_capture <- sub(
      '^  params <- ',
      paste0('  ', original_params_name, ' <- '),
      tail(lines, 1L)
    )
    for (i in seq_along(params)) {
      if (isTRUE(params[[i]]$missing_as_null)) {
        name <- formal_names[[i]]
        original_capture <- sub(
          paste0(r_literal(name), ' = ', name),
          paste0(
            r_literal(name),
            ' = if (base::missing(',
            name,
            ')) NULL else ',
            name
          ),
          original_capture,
          fixed = TRUE
        )
      }
    }
    lines <- append(lines, original_capture, after = 2L)
  }
  parameter_capture <- tail(lines, 1L)
  lines <- head(lines, -1L)
  # Test omission before original-parameter capture can force a promise or a
  # normalizer can assign to the formal. Supplied values are still checked
  # after normalization, including an explicit NULL.
  missing_guard <- function(name, message) {
    paste0(
      '  if (base::missing(',
      name,
      ')) base::stop(',
      r_literal(message),
      ')'
    )
  }
  missing_checks <- character()
  for (i in seq_along(params)) {
    if (isTRUE(params[[i]]$missing_as_null)) {
      lines <- c(
        lines,
        paste0(
          '  if (base::missing(',
          formal_names[[i]],
          ')) ',
          formal_names[[i]],
          ' <- NULL'
        )
      )
    }
    env <- params[[i]]$public_env
    if (!is.null(env)) {
      value <- formal_names[[i]]
      lines <- c(
        lines,
        if (isTRUE(params[[i]]$required)) {
          # An explicit value wins; otherwise the variable must be set.
          paste0(
            '  if (base::is.null(',
            value,
            ') || base::length(',
            value,
            ') != 1L || base::is.na(',
            value,
            ') || !base::nzchar(',
            value,
            ')) base::stop(',
            r_literal(paste0('Supply ', input_names[[i]], ' or set ', env)),
            ')'
          )
        } else {
          paste0(
            '  if (base::is.character(',
            value,
            ') && base::length(',
            value,
            ') == 1L && !base::is.na(',
            value,
            ') && !base::nzchar(',
            value,
            ')) ',
            value,
            ' <- NULL'
          )
        }
      )
    }
    if (
      isTRUE(params[[i]]$public_required %or% params[[i]]$required) &&
        !isTRUE(operation$explicit_inputs) &&
        !formal_names[[i]] %in% deferred
    ) {
      message <- paste('Required input:', input_names[[i]])
      if (is.null(env) && formal_names[[i]] %in% names(normalizers)) {
        missing_checks <- c(
          missing_checks,
          missing_guard(formal_names[[i]], message)
        )
      }
      lines <- c(
        lines,
        paste0(
          '  if (base::is.null(',
          formal_names[[i]],
          ')) base::stop(',
          r_literal(message),
          ')'
        )
      )
    }
  }
  if (!is.null(spec$validate_inputs)) {
    lines <- c(
      lines,
      paste0(
        '  base::get(',
        r_literal(spec$validate_inputs),
        ', envir = base::parent.env(base::environment()), mode = "function", inherits = FALSE)(',
        sub('^  params <- ', '', parameter_capture),
        ')'
      )
    )
  }
  checked <- params
  fan_out <- operation$iterate$fan_out
  for (i in seq_along(checked)) {
    # A fan-out input is a vector of the parameter's scalar values.
    if (
      identical(checked[[i]]$name, fan_out) &&
        checked[[i]]$location %in% c('path', 'query', 'client')
    ) {
      checked[[i]]$schema <- list(type = 'array', items = checked[[i]]$schema)
      fan_out_name <- formal_names[[i]]
      break
    }
  }
  lines <- c(lines, parameter_checks(checked, formal_names))
  if (!is.null(body_name)) {
    if (operation$body_required) {
      missing_checks <- c(
        missing_checks,
        missing_guard(body_name, paste('Required', body_name))
      )
    }
    checks <- if (identical(operation$body_media, 'application/octet-stream')) {
      paste0(
        'if (!base::is.raw(',
        body_name,
        ')) base::stop("Binary body must be a raw vector")'
      )
    } else if (identical(operation$body_media, 'text/plain')) {
      if (line_body) {
        paste0('.api_validation$text_input(', body_name, ')')
      } else {
        text_checks(text_operation, body_name)
      }
    } else if (form_media(operation$body_media)) {
      form_checks(operation$body, body_name, operation$body_media)
    } else {
      body_checks(whole$body, body_name)
    }
    if (length(checks)) {
      lines <- c(
        lines,
        paste0('  if (!base::missing(', body_name, ')) {'),
        paste0('    ', checks),
        if (identical(operation$body_media, 'application/json')) {
          paste0(
            '    if (base::is.null(',
            body_name,
            ')) ',
            body_name,
            ' <- jsonlite::unbox(NA)'
          )
        },
        '  }'
      )
    }
  }
  lines <- append(lines, missing_checks, after = 2L)
  lines <- c(lines, parameter_capture)
  if (!is.null(pg)) {
    lines <- c(
      lines,
      '  if (!base::is.logical(all_pages) || base::length(all_pages) != 1L || base::is.na(all_pages)) base::stop("all_pages must be TRUE or FALSE", call. = FALSE)',
      # Per-item paging repeats this check; fail once for the whole call first.
      if (!is.null(operation$iterate) && !identical(pg$mode, 'cursor')) {
        paste0(
          '  if (base::isTRUE(all_pages) && base::is.null(',
          deparse(as.name(page_formal), backtick = TRUE),
          ')) base::stop(',
          r_literal(paste0(
            'Supply ',
            page_formal,
            ' to start paging, or set all_pages = FALSE'
          )),
          ', call. = FALSE)'
        )
      }
    )
  }
  for (i in seq_along(params)) {
    if (
      params[[i]]$location == 'query' &&
        !isTRUE(params[[i]]$allow_empty_value)
    ) {
      lines <- c(
        lines,
        paste0(
          '  if (base::is.character(params[[',
          r_literal(formal_names[[i]]),
          ']]) && base::any(!base::nzchar(params[[',
          r_literal(formal_names[[i]]),
          ']]))) base::stop(',
          r_literal(paste('Empty query parameter:', input_names[[i]])),
          ')'
        )
      )
    }
  }
  if (!is.null(spec$cache)) {
    if (any(cache_internal_names() %in% state_parameters)) {
      stop('cache internal name collides with a client input')
    }
    if (
      !is.null(operation$iterate) ||
        !is.null(pg) ||
        !is.null(request_paging) ||
        isTRUE(spec$preserve_visibility) ||
        any(lengths(spec$hooks[[operation$name]]) > 0L)
    ) {
      stop(
        'cache requires an unhooked request mapping without operation batching, pagination or preserve_visibility'
      )
    }
    if (
      is.null(spec$request) ||
        !all(
          c('method', 'path', 'path_params', 'query', 'body') %in%
            names(spec$request$arguments)
        )
    ) {
      stop('cache requires complete native request bindings')
    }
    if (
      identical(spec$cache$mode, 'items') &&
        (!spec$cache$input %in% state_parameters ||
          spec$cache$input %in% deferred)
    ) {
      stop('cache.input must name an eager public input')
    }
  }
  per_request <- length(lines)
  hooks <- spec$hooks[[operation$name]] %or% list()
  if (length(private) && !length(hooks$pre_request)) {
    stop('private_params requires a pre-request hook')
  }
  if (!is.null(spec[['pre_params']]) && !length(hooks$pre_request)) {
    stop('pre_params requires a pre-request hook')
  }
  if (
    !is.null(spec[['post_params']]) &&
      (!length(hooks$post_response) ||
        identical(spec$post_state, 'hook_state'))
  ) {
    stop('post_params requires a post-response hook with post_state parameters')
  }
  if (
    !is.null(spec$post_result_null) &&
      (!identical(spec$post_state, 'hook_state') ||
        !length(hooks$post_response))
  ) {
    stop(
      'post_result_null requires a post-response hook with post_state hook_state'
    )
  }
  if (combined_post || original_post_params) {
    if (
      !length(hooks$post_response) ||
        (identical(spec$post_state, 'hook_state') &&
          (original_post_params || is.null(request_paging)))
    ) {
      stop(
        'post_response_scope and post_params_source require a post-response hook with post_state parameters'
      )
    }
  }
  if (combined_post && is.null(operation$iterate) && is.null(request_paging)) {
    stop(
      'post_response_scope combined requires batch.fan_out or batch.split'
    )
  }
  preserve_visibility <- isTRUE(spec$preserve_visibility)
  if (
    preserve_visibility &&
      (!is.null(operation$iterate) ||
        !is.null(pg) ||
        any(lengths(hooks) > 0L) ||
        isTRUE(spec$post_on_skip))
  ) {
    stop(
      'preserve_visibility requires an unbatched, unpaged wrapper without hooks'
    )
  }
  if (!is.null(spec$result_order)) {
    # The ordering wraps the wrapper's own result; these two return another way.
    if (preserve_visibility || !is.null(spec$cache)) {
      stop(
        'result_order cannot be combined with preserve_visibility or cache: ',
        operation$id
      )
    }
    if ('.specmill_order' %in% state_parameters) {
      stop(
        'result_order internal name collides with a client input: ',
        operation$id
      )
    }
  }
  if (length(hooks$pre_request)) {
    lines <- c(
      lines,
      if (!is.null(pg)) {
        c(
          paste0('  page_value <- params[[', r_literal(page_formal), ']]'),
          if (identical(pg$mode, 'offset')) {
            paste0(
              '  page_size_value <- params[[',
              r_literal(mapping[[paste('query', pg$size_parameter)]]),
              ']]'
            )
          }
        )
      },
      paste0(
        '  state <- ',
        callback,
        '(',
        r_literal(operation$name),
        ', "pre_request", base::list(params = ',
        if (is.null(spec[['pre_params']])) {
          'params'
        } else {
          paste0(
            'params[',
            r_literal(unlist(spec[['pre_params']], use.names = FALSE)),
            ']'
          )
        },
        '))'
      ),
      if (!isTRUE(spec$post_on_skip)) {
        '  if (base::isTRUE(state$skip_request)) base::return(state$result)'
      },
      '  changed <- base::intersect(base::names(params), base::names(state$params))',
      if (!is.null(spec[['pre_params']])) {
        paste0(
          '  changed <- base::intersect(changed, ',
          r_literal(unlist(spec[['pre_params']], use.names = FALSE)),
          ')'
        )
      },
      '  params[changed] <- state$params[changed]',
      if (!is.null(pg)) {
        paste0(
          '  if (!base::identical(params[[',
          r_literal(page_formal),
          ']], page_value)) base::stop("pre_request hooks must not change the pagination argument ',
          page_formal,
          ': the pages are requested by the wrapper", call. = FALSE)'
        )
      },
      if (!is.null(pg) && identical(pg$mode, 'offset')) {
        paste0(
          '  if (!base::identical(params[[',
          r_literal(mapping[[paste('query', pg$size_parameter)]]),
          ']], page_size_value)) base::stop("pre_request hooks must not change the pagination size argument", call. = FALSE)'
        )
      }
    )
  }
  if (line_body) {
    wire_body <- unname(operation$text_body_reference[[body_name]])
    lines <- c(
      lines,
      paste0('  ', wire_body, ' <- params[[', r_literal(body_name), ']]'),
      paste0('  if (!base::is.null(', wire_body, ')) {'),
      paste0('    ', text_checks(text_operation, wire_body)),
      '  }'
    )
  }
  request <- paste0(
    '  result <- ',
    helper,
    if (!is.null(operation$response_cache)) {
      # The cache companion keys on every helper argument and then calls it.
      paste0(
        '_cached(.operation = ',
        r_literal(operation$id),
        ', .settings = ',
        r_literal(operation$response_cache),
        ', method = '
      )
    } else {
      '(method = '
    },
    r_literal(operation$method),
    ', path = ',
    r_literal(operation$path),
    ', path_params = ',
    refs('path'),
    ', query = ',
    refs('query'),
    ', body = ',
    if (!is.null(operation$graphql)) {
      # Arguments travel as variables; omitted optional arguments are not sent.
      paste0(
        'base::c(base::list(query = ',
        r_literal(operation$graphql$document),
        ')',
        if (
          any(vapply(params, function(p) p$location == 'argument', logical(1)))
        ) {
          paste0(
            ', base::list(variables = base::Filter(base::Negate(base::is.null), ',
            refs('argument'),
            '))'
          )
        },
        ')'
      )
    } else if (is.null(body_name)) {
      'NULL'
    } else if (line_body) {
      wire_body
    } else {
      paste0('params[[', r_literal(body_name), ']]')
    },
    if ('response_policy' %in% transport_arguments(operation)) {
      paste0(', response_policy = ', r_literal(operation$response_policy))
    },
    if ('request_controls' %in% transport_arguments(operation)) {
      paste0(', request_controls = ', r_literal(operation$request_controls))
    },
    if ('server' %in% transport_arguments(operation)) {
      paste0(', server = ', r_literal(operation$server))
    },
    if ('server_resolver' %in% transport_arguments(operation)) {
      paste0(', server_resolver = ', r_literal(operation$server_resolver))
    },
    if ('auth' %in% transport_arguments(operation)) {
      paste0(', auth = ', r_literal(oauth_wrapper_auth(operation$auth)))
    },
    if ('headers' %in% transport_arguments(operation)) {
      paste0(', headers = ', refs('header'))
    },
    if ('cookies' %in% transport_arguments(operation)) {
      paste0(', cookies = ', refs('cookie'))
    },
    if ('parameter_serialization' %in% transport_arguments(operation)) {
      metadata <- lapply(Filter(extended_parameter, params), function(p) {
        p$required <- isTRUE(p$public_required %or% p$required)
        p[c(
          'name',
          'location',
          'schema',
          'style',
          'explode',
          'collection_format',
          'required'
        )]
      })
      paste0(', parameter_serialization = ', r_literal(metadata))
    },
    if ('query_serialization' %in% transport_arguments(operation)) {
      arrays <- Filter(
        function(p) {
          p$location == 'query' &&
            identical(p$schema$type, 'array') &&
            !extended_parameter(p)
        },
        params
      )
      paste0(
        ', query_serialization = ',
        r_literal(setNames(
          lapply(arrays, function(p) {
            if (isTRUE(p$explode)) 'explode' else 'comma'
          }),
          vapply(arrays, `[[`, character(1), 'name')
        ))
      )
    },
    if ('body_media' %in% transport_arguments(operation)) {
      paste0(', body_media = ', r_literal(operation$body_media))
    },
    if (form_media(operation$body_media)) {
      paste0(
        ', body_encoding = ',
        r_literal(operation$body_encoding),
        ', form_schema = ',
        r_literal(operation$body)
      )
    },
    if ('batch' %in% transport_arguments(operation)) {
      paste0(
        ', batch = ',
        r_literal(transport_batch)
      )
    },
    ')'
  )
  if (!is.null(spec[['request']])) {
    arguments <- spec[['request']]$arguments
    request <- paste0(
      '  result <- ',
      helper,
      '(',
      paste(
        vapply(
          names(arguments),
          function(name) {
            paste0(
              r_literal(name),
              ' = ',
              request_binding(
                arguments[[name]],
                state_parameters,
                length(hooks$pre_request) > 0L,
                operation,
                spec$callbacks %or% new.env(parent = emptyenv())
              )
            )
          },
          character(1)
        ),
        collapse = ', '
      ),
      ')'
    )
    if (!is.null(request_paging)) {
      request <- render_request_pagination(
        request,
        operation,
        spec,
        state_parameters,
        length(hooks$pre_request) > 0L
      )
    }
  }
  if (!is.null(spec$route_guard) && !identical(spec$route_guard, FALSE)) {
    if (!length(operation$routes)) {
      stop('route_guard requires declared routes: ', operation$id)
    }
    route_fields <- if (isTRUE(spec$route_guard)) {
      list(method = 'method', path = 'path')
    } else {
      spec$route_guard
    }
    call <- parse(text = request)[[1L]][[3L]]
    arguments <- as.list(call)[-1L]
    if (!all(unlist(route_fields, use.names = FALSE) %in% names(arguments))) {
      stop(
        'route_guard names must identify mapped helper arguments: ',
        operation$id
      )
    }
    variable <- tail(
      make.unique(c(
        formal_names,
        helper,
        callback,
        'params',
        'state',
        'result',
        '.route_args'
      )),
      1L
    )
    call[[1L]] <- quote(base::list)
    method <- paste0(variable, '[[', r_literal(route_fields$method), ']]')
    path <- paste0(variable, '[[', r_literal(route_fields$path), ']]')
    request <- c(
      paste0('  ', variable, ' <- ', paste(deparse(call), collapse = '\n')),
      vapply(
        c(method, path),
        function(value) {
          paste0(
            '  if (!base::is.character(',
            value,
            ') || base::length(',
            value,
            ') != 1L || base::is.na(',
            value,
            ')) base::stop("Invalid guarded route")'
          )
        },
        character(1)
      ),
      paste0(
        '  if (!base::paste(',
        method,
        ', ',
        path,
        ') %in% ',
        r_literal(unique(vapply(operation$routes, `[[`, character(1), 'key'))),
        ') base::stop("Undeclared guarded route")'
      ),
      paste0(
        '  result <- base::do.call(',
        helper,
        ', ',
        variable,
        ', quote = TRUE)'
      )
    )
  }
  if (isTRUE(spec$post_on_skip)) {
    if (!length(hooks$pre_request)) {
      stop('post_on_skip requires a pre-request hook')
    }
    request <- c(
      '  if (base::isTRUE(state$skip_request)) {',
      '    result <- state$result',
      '  } else {',
      paste0('  ', request),
      '  }'
    )
  }
  if (preserve_visibility && is.null(spec$result_formatter)) {
    assigned <- startsWith(request, '  result <- ')
    stopifnot(sum(assigned) == 1L)
    request[assigned] <- sub('^  result <- ', '  ', request[assigned])
  }
  parallel_batch <- !is.null(operation$iterate$concurrency)
  if (parallel_batch) {
    if ('.specmill_prepare' %in% state_parameters) {
      stop(
        'batch.concurrency internal name collides with a client input: ',
        operation$id
      )
    }
    if (
      !is.null(pg) ||
        !is.null(request_paging) ||
        !is.null(spec$cache) ||
        preserve_visibility ||
        (!is.null(spec$route_guard) && !isFALSE(spec$route_guard))
    ) {
      stop(
        'batch.concurrency requires native unpaged requests without cache, route_guard or preserve_visibility: ',
        operation$id
      )
    }
    if ('.prepare' %in% names(spec[['request']]$arguments)) {
      stop(
        'batch.concurrency reserves request.arguments..prepare: ',
        operation$id
      )
    }
    # The native call is one generated assignment. Carry preparation explicitly.
    assigned <- which(startsWith(trimws(request), 'result <- '))
    stopifnot(length(assigned) == 1L)
    request[assigned] <- paste0(
      substr(request[assigned], 1L, nchar(request[assigned]) - 1L),
      ', .prepare = .specmill_prepare)'
    )
  }
  promise <- isTRUE(spec$async)
  if (promise) {
    if (
      !is.null(operation$iterate) ||
        !is.null(pg) ||
        !is.null(request_paging) ||
        !is.null(spec$cache) ||
        !is.null(operation$response_cache) ||
        preserve_visibility ||
        (!is.null(spec$route_guard) && !isFALSE(spec$route_guard)) ||
        isTRUE(spec$post_on_skip) ||
        !is.null(spec$result_formatter) ||
        !is.null(spec$result_order) ||
        combined_post ||
        any(grepl(
          '^oauth2',
          unlist(lapply(operation$auth, lapply, `[[`, 'type'))
        ))
    ) {
      stop(
        'async requires one native request without batch, pagination, cache, route_guard, preserve_visibility, post_on_skip, result_formatter, result_order, combined post_response or OAuth: ',
        operation$id
      )
    }
    if ('.async' %in% names(spec[['request']]$arguments)) {
      stop('async reserves request.arguments..async: ', operation$id)
    }
    assigned <- which(startsWith(trimws(request), 'result <- '))
    stopifnot(length(assigned) == 1L)
    request[assigned] <- paste0(
      substr(request[assigned], 1L, nchar(request[assigned]) - 1L),
      ', .async = TRUE)'
    )
    operation$async <- TRUE
  }
  lines <- c(lines, request)
  completion_start <- length(lines)
  post_response_lines <- character()
  if (length(hooks$post_response)) {
    post_start <- length(lines)
    if (identical(spec$post_state, 'hook_state')) {
      if (!length(hooks$pre_request)) {
        stop('post_state hook_state requires a pre-request hook')
      }
      lines <- c(
        lines,
        if (identical(spec$post_result_null, 'remove')) {
          '  state$result <- result'
        } else {
          '  state["result"] <- base::list(result)'
        }
      )
    }
    lines <- c(
      lines,
      paste0(
        '  result <- ',
        callback,
        '(',
        r_literal(operation$name),
        if (identical(spec$post_state, 'hook_state')) {
          ', "post_response", state)'
        } else {
          paste0(
            ', "post_response", base::list(result = result, params = ',
            if (is.null(spec[['post_params']])) {
              if (original_post_params) original_params_name else 'params'
            } else {
              paste0(
                if (original_post_params) {
                  paste0(original_params_name, '[')
                } else {
                  'params['
                },
                r_literal(unlist(spec[['post_params']], use.names = FALSE)),
                ']'
              )
            },
            '))'
          )
        }
      )
    )
    if (combined_post) {
      post_response_lines <- tail(lines, -post_start)
      lines <- head(lines, post_start)
    }
  }
  if (!preserve_visibility) {
    lines <- c(lines, '  result')
  }
  if (parallel_batch || promise) {
    lines <- c(
      head(lines, completion_start),
      paste0('  ', helper, '_then(result, function(result) {'),
      paste0('  ', tail(lines, -completion_start)),
      '  })'
    )
  }
  if (
    length(hooks$post_combine) &&
      is.null(operation$iterate) &&
      is.null(pg)
  ) {
    stop(
      'post_combine requires batch.fan_out, batch.split or pagination: ',
      operation$id
    )
  }
  # post_combine runs once on the combined result, with the caller's full params.
  # An attribute the combine step records is restored if the hook drops it.
  post_combine_lines <- function(attribute) {
    c(
      paste0('  kept <- base::attr(result, "', attribute, '", exact = TRUE)'),
      paste0(
        '  result <- ',
        callback,
        '(',
        r_literal(operation$name),
        ', "post_combine", base::list(result = result, params = params))'
      ),
      paste0(
        '  if (!base::is.null(kept) && !base::is.null(result) && base::is.null(base::attr(result, "',
        attribute,
        '", exact = TRUE))) base::attr(result, "',
        attribute,
        '") <- kept'
      ),
      '  result'
    )
  }
  # One request per page, with hooks and policy per page; the pages are combined.
  # all_pages = FALSE is the plain single request.
  pages_lines <- function(indent, assign = '') {
    callback_reference <- function(name) {
      if (is.null(name)) {
        return('NULL')
      }
      paste0(
        'base::get(',
        r_literal(name),
        ', envir = base::environment(',
        helper,
        '_pages), ',
        'mode = "function", inherits = FALSE)'
      )
    }
    paste0(
      indent,
      c(
        if (is.null(pg$items)) {
          'if (!base::isTRUE(all_pages)) base::return(send(params))'
        } else {
          c(
            'if (!base::isTRUE(all_pages)) {',
            '  result <- send(params)',
            '  if (base::inherits(result, "httr2_request")) base::return(result)',
            paste0(
              '  base::return(',
              callback_reference(pg$items),
              '(result))'
            ),
            '}'
          )
        },
        if (!identical(pg$mode, 'cursor')) {
          paste0(
            'if (base::is.null(params[[',
            r_literal(page_formal),
            ']])) base::stop(',
            r_literal(paste0(
              'Supply ',
              page_formal,
              ' to start paging, or set all_pages = FALSE'
            )),
            ', call. = FALSE)'
          )
        },
        paste0(
          if (isFALSE(pg$metadata)) 'result <- ' else assign,
          helper,
          '_pages(function(page) {'
        ),
        '  params[base::names(page)] <- page',
        '  send(params)',
        paste0(
          '}, ',
          r_literal(page_formal),
          ', params[[',
          r_literal(page_formal),
          ']], max_pages, completed = ',
          if (identical(pg$completed, 'empty')) {
            'NULL'
          } else {
            callback_reference(pg$completed)
          },
          if (
            pg$mode %in%
              c('cursor', 'offset') ||
              !is.null(pg$items) ||
              !is.null(pg$on_limit) ||
              pg$error_policy != 'stop' ||
              !pg$warn_limits ||
              !pg$warn_errors ||
              !pg$stop_on_empty
          ) {
            paste0(
              ', mode = ',
              r_literal(pg$mode),
              if (identical(pg$mode, 'offset')) {
                paste0(
                  ', size_parameter = ',
                  r_literal(mapping[[paste('query', pg$size_parameter)]]),
                  ', page_size = params[[',
                  r_literal(mapping[[paste('query', pg$size_parameter)]]),
                  ']]'
                )
              },
              ', next_cursor = ',
              callback_reference(pg$next_cursor),
              ', items = ',
              callback_reference(pg$items),
              ', error_policy = ',
              r_literal(pg$error_policy),
              ', warn_limits = ',
              r_literal(pg$warn_limits),
              ', warn_errors = ',
              r_literal(pg$warn_errors),
              ', stop_on_empty = ',
              r_literal(pg$stop_on_empty),
              ', on_limit = ',
              callback_reference(pg$on_limit)
            )
          },
          ')'
        ),
        if (isFALSE(pg$metadata)) {
          c(
            'if (!base::inherits(result, "httr2_request") && !base::is.null(result)) base::attr(result, "pagination") <- NULL',
            'result'
          )
        }
      )
    )
  }
  if (!is.null(operation$iterate)) {
    # Hooks and the request run once per item or chunk; the helper combines results.
    # With pagination, each item pages to completion inside the callback.
    input <- operation$iterate$input %or%
      if (is.null(fan_out)) body_name else fan_out_name
    keep_metadata <- !isFALSE(operation$iterate$metadata)
    combine <- length(hooks$post_combine) > 0L ||
      !keep_metadata ||
      !is.null(spec$result_formatter) ||
      combined_post
    lines <- c(
      head(lines, per_request),
      if (parallel_batch) {
        '  send <- function(params, .specmill_prepare = FALSE) {'
      } else {
        '  send <- function(params) {'
      },
      paste0('  ', tail(lines, -per_request)),
      '  }',
      if (!is.null(pg)) {
        c('  fetch <- function(params) {', pages_lines('    '), '  }')
      },
      paste0(
        '  ',
        if (combine) 'result <- ',
        helper,
        if (parallel_batch) {
          '_each(function(chunk, .specmill_prepare = FALSE) {'
        } else {
          '_each(function(chunk) {'
        }
      ),
      paste0('    params[', r_literal(input), '] <- base::list(chunk)'),
      if (parallel_batch) {
        '    send(params, .specmill_prepare)'
      } else if (is.null(pg)) {
        '    send(params)'
      } else {
        '    fetch(params)'
      },
      paste0(
        '  }, params[[',
        r_literal(input),
        ']], ',
        if (!is.null(fan_out)) {
          '1L'
        } else if (dynamic_limit) {
          limit_name
        } else {
          r_literal(as.integer(operation$batch$max_items))
        },
        ', on_error = ',
        r_literal(operation$iterate$on_error),
        if (parallel_batch) {
          paste0(', concurrency = ', r_literal(operation$iterate$concurrency))
        },
        if (!is.null(operation$iterate$empty)) {
          paste0(', empty = ', operation$iterate$empty)
        },
        if (!is.null(operation$iterate$warning)) {
          paste0(
            ', warning = ',
            if (isFALSE(operation$iterate$warning)) {
              'FALSE'
            } else if (isTRUE(operation$iterate$fallback_warning)) {
              # A formatter that returns NULL gets the text <helper>_each()
              # uses when no formatter is set.
              paste0(
                'function(e, chunk) { message <- base::get(',
                r_literal(operation$iterate$warning),
                ', envir = base::environment(',
                helper,
                '_each), ',
                'mode = "function", inherits = FALSE)(e, chunk); ',
                'if (base::is.null(message)) base::paste0("Request for ", ',
                'base::paste(base::as.character(base::unlist(chunk)), collapse = ", "), ',
                '" failed: ", base::conditionMessage(e)) else message }'
              )
            } else {
              paste0(
                'base::get(',
                r_literal(operation$iterate$warning),
                ', envir = base::parent.env(base::environment()), ',
                'mode = "function", inherits = FALSE)'
              )
            }
          )
        },
        ')'
      ),
      if (parallel_batch && combine) {
        '  if (base::is.list(result) && base::any(base::vapply(result, base::inherits, base::logical(1), "httr2_request"))) base::return(result)'
      },
      if (!keep_metadata) '  base::attr(result, "failed") <- NULL',
      if (length(hooks$post_combine)) {
        post_combine_lines('failed')
      } else if (combine) {
        '  result'
      }
    )
  } else if (!is.null(pg)) {
    # post_combine runs once.
    lines <- c(
      head(lines, per_request),
      '  send <- function(params) {',
      paste0('  ', tail(lines, -per_request)),
      '  }',
      pages_lines('  ', 'result <- '),
      '  if (base::inherits(result, "httr2_request")) base::return(result)',
      if (length(hooks$post_combine)) {
        post_combine_lines('pagination')
      } else {
        '  result'
      }
    )
  }
  if (identical(spec$cache$mode, 'items')) {
    lines <- cache_iteration(lines, per_request, spec)
  }
  if (!is.null(spec$result_formatter)) {
    lines <- c(
      lines,
      '  if (base::inherits(result, "httr2_request")) base::return(result)',
      if (
        !is.null(request_paging) && isTRUE(spec$post_on_skip) && !combined_post
      ) {
        '  if (base::isTRUE(state$skip_request)) base::return(result)'
      },
      paste0(
        if (
          !is.null(request_paging) && isTRUE(spec$post_on_skip) && combined_post
        ) {
          '  if (!base::isTRUE(state$skip_request)) '
        },
        if (combined_post || !is.null(spec$cache)) {
          '  result <- base::get('
        } else {
          '  base::get('
        },
        r_literal(spec$result_formatter),
        ', envir = base::parent.env(base::environment()), ',
        'mode = "function", inherits = FALSE)(base::list(result = result, params = params',
        if (identical(spec$cache$mode, 'items')) {
          ', pending = cache_state$pending'
        },
        '))'
      )
    )
  }
  if (combined_post) {
    lines <- c(
      lines,
      '  if (base::inherits(result, "httr2_request")) base::return(result)',
      post_response_lines,
      '  result'
    )
  }
  if (!is.null(spec$cache)) {
    lines <- c(
      head(lines, per_request),
      cache_setup(operation, spec, state_parameters),
      tail(lines, -per_request),
      cache_finish(spec)
    )
  }
  code <- paste(c(lines, '}'), collapse = '\n')
  if (!is.null(spec$result_order)) {
    code <- order_wrapper_result(code, spec$result_order, operation$name)
  }
  if (isTRUE(spec$documentation)) {
    code <- paste(
      operation_documentation(operation, spec$docs %or% list()),
      code,
      sep = '\n'
    )
  }
  trim_line_ends(code)
}

# Drops end-of-line whitespace from rendered code, leaving lines that end inside
# a multi-line string literal untouched.
trim_line_ends <- function(code) {
  lines <- strsplit(code, '\n', fixed = TRUE)[[1L]]
  tokens <- utils::getParseData(parse(text = code, keep.source = TRUE))
  open <- tokens[tokens$token == 'STR_CONST' & tokens$line2 > tokens$line1, ]
  inside <- unlist(Map(
    function(from, to) seq(from, to - 1L),
    open$line1,
    open$line2
  ))
  trim <- setdiff(seq_along(lines), inside)
  lines[trim] <- sub('[ \t]+$', '', lines[trim])
  paste(lines, collapse = '\n')
}

#' Plan, generate, and check client output
#'
#' Generate wrappers, documentation, and supplied fixed contract tests from YAML
#' or a legacy R-list specification.
#'
#' @param root Explicit existing client root directory.
#' @param spec Client specification with files, helper, optional hooks and renderer.
#' @param mode Check or plan without writes; apply validated output.
#' @param config Project YAML path relative to root, or client hook configuration for hook validation.
#' @param callbacks Explicit environment containing named development callbacks.
#' @param adopt Reviewed legacy files as a named list of relative paths and SHA-256 hashes of UTF-8/LF text without a final newline. Changed hashes fail; lifecycle and mixed-file protection still apply.
#' @param artifacts Output kinds to reconcile. Defaults to all; thin wrapper/test commands can select their own artifacts while retaining one generation contract.
#' @param validation `TRUE` or `FALSE`. By default, use project YAML or legacy specification `validation`, falling back to required validation. `FALSE` explicitly skips validation and is recorded in the result.
#' @param deferrals Optional list with `enroll` (a named character vector of one-line reasons keyed by operation identity, \verb{<service id> <METHOD> <path>}) and `clear` (operation identities to retry). Enrollment is recorded on apply only; plan and check never write it. See the maintenance vignette.
#' @param prune Optional, opt-in removal of owned output; the default preserves it. Operation identities (\verb{<service id> <METHOD> <path>}) remove that operation's R file, tests and help page (within the selected `artifacts`), regenerate `NAMESPACE` when documentation is generated, and drop its ownership records; the identity may name a service since removed from the configuration, and an enrolled deferral identity also matches the retired owner of the same route. An operation that is still generated, owns no output, or shares a file with other operations is refused. `"all"` removes every manifest-owned, unmodified output after an \verb{Are you sure? [y/N]} prompt. Edited and unowned files are never deleted. Plan and check never write. See the maintenance vignette.
#' @param confirm Only for `prune = "all"`: `TRUE` skips the prompt (needed in non-interactive sessions), `FALSE` cancels, `NULL` (default) asks interactively and aborts when not interactive.
#' @param absent_overrides `"error"` (default) rejects absent operations in
#'   `names`, `operations`, `selection.include` or `routes` and absent names in
#'   `exclude_parameters`. With `"warn"`, only the missing entries are skipped
#'   with a warning. Matching exclusions still apply and invalid parameter
#'   locations still fail. See the maintenance vignette.
#' @section Shared parameter policy:
#'   `parameter_rules` reports the applicable catalogue fields, effective
#'   sources, exceptions, incompatible inputs and changes since wrapper apply.
#'   An incomplete shared example includes a reason and produces no help call.
#'   An operation's own documentation examples keep their order and inputs.
#'   A reviewed `default` changes what an optional query argument sends when
#'   omitted. Plan shows the previous and proposed values and their sources.
#'   Review `impact` and `causes` for changes to requests, local exceptions,
#'   schema constraints and query serialization. A `masked` upstream default
#'   can change while the effective default stays the same. Conflicting
#'   defaults have no winner.
#'   Resolve blocked rows before applying or checking the client.
#'   Review `public_renames` for changes to named calls, including the
#'   old and proposed formals, original wire fields and affected files.
#'   A reviewed [public argument rename](https://seanthimons.github.io/specmill/articles/maintenance.html#apply-a-public-argument-rename)
#'   changes the R interface and generated callers. Original API names,
#'   locations and serialization stay intact. Apply and check reject blocked
#'   references and collisions. Migrate client-owned callers separately.
#'   See [inspect_parameters()] and the [catalogue guide](https://seanthimons.github.io/specmill/articles/maintenance.html#share-parameter-descriptions).
#' @section Automatic offline tests:
#'   Set `automatic_tests: true` in project YAML to generate offline tests for
#'   eligible public wrappers. The `automatic_tests` result lists the service,
#'   route, wrapper, layer, case, file, test name and reason for missing cases.
#'   It reports test presence and freshness. Pass results to [testing_report()]
#'   to check execution. Generation keeps automatic cases separate from reviewed
#'   fixed contracts, hook cases and recordings.
#'   The wrapper tests replace the request helper. With a known, unmodified
#'   helper the HTTP tests also exercise real serialization and decoding on
#'   loopback. Declare testthat, withr, callr and httpuv in client Suggests.
#'   Run these tests with `testthat::test_local()` in the client package.
#' @return A list of class `specmill_generation` with files (file/path/action records), schema_changes (changed source hashes, added endpoints, unselected additions, removed endpoints and their previous configured functions), configured operations, excluded operations with reasons, drift, diagnostics, server_diagnostics, mapping_diagnostics, retained_diagnostics, unused_hooks, inventory, retained_sources, and manifest (toolkit version, input hashes, policy versions). Printing separates selected and excluded operations and reports removals and protections. Operations outside a service's include list remain in inventory but are omitted from the excluded summary to avoid repeating other services' endpoints. File actions include write, unchanged, protected, remove, and retained. Check errors on actions other than unchanged or retained.
#'   A wrapper plan with `sitrep` enabled also includes a `probe_candidates`
#'   data frame. It flags changed or removed approvals for review. Generation
#'   never approves new probes or sends diagnostic requests.
#' @details Supply exactly one of spec and config. Check is the default and errors
#'   when reconciled output is stale or protected; plan returns file actions
#'   without modifying the client; apply reconciles verified owned output. Both
#'   read-only modes stage candidate output. Development callbacks must be
#'   deterministic and are resolved only in callbacks. Unsupported operations
#'   remain diagnostics and never authorize removal. Check success does not
#'   establish complete schema support or passing tests. Adoption accepts only
#'   individually reviewed current hashes and does not override lifecycle or
#'   mixed-file protection.
#' @section Portable generated output:
#'   Generated R, Rd and contract-test filenames are limited to 100 bytes including
#'   the package archive prefix. Long stems receive a deterministic 16-digit
#'   SHA-256 suffix. Public function names and help aliases stay unchanged. Short
#'   explicit API names or output filenames remain supported. A package name too
#'   long to leave space for a filename fails with a diagnostic.
#'
#'   Existing generated files move only when their manifest hashes still match;
#'   client edits and protected lifecycle badges block a move. Repeated generation
#'   uses the same filenames. Unicode in executable schema literals uses R escapes
#'   that preserve the original runtime strings; documentation text remains UTF-8.
#' @section Required schema validation:
#'   Check mode warns before translation when a current schema differs from the
#'   last applied manifest's input hash. The warning identifies the schema and
#'   previous and current SHA-256 hashes. When an endpoint inventory is recorded,
#'   it lists added and removed method/path pairs, additions outside current
#'   selection policy, and previous configured function names affected by removals.
#'   The same report is available in `schema_changes` and printed with a plan.
#'   Parameter and response compatibility are not inferred. Removed endpoints do
#'   not authorize deleting functions. Newly referenced schemas report an
#'   unrecorded previous hash. First generation and manifests without input hashes
#'   have no comparison baseline. Check never rebuilds functions; review plan file
#'   actions before apply. Successful application records the new baseline. Hash
#'   changes need not change generated functions. These warnings require calling
#'   the generation check and are not automatically attached to package build or
#'   check commands.
#'
#'   The manifest stores the endpoint inventory and configured function names with
#'   its existing hashes. Older manifests need a reviewed apply to record this
#'   inventory. Until then, a changed schema reports that endpoint comparison is
#'   unavailable. Schema files removed from configuration or renamed are not paired
#'   automatically. Check and plan never update this baseline.
#'
#'   Every source schema is checked with [`validate_schema`] before operation
#'   translation. Validation runs locally and uploads nothing. Plans expose reports
#'   in `validation` and blockers in existing diagnostics; apply and check refuse
#'   validation blockers. Located errors block affected operations. Shared or
#'   unlocated errors and unsupported coverage block the source document, even when
#'   its operations were policy-excluded. Explicit request mappings and retained
#'   implementations cannot bypass this gate.
#'
#'   Plans and checks do not write client output. Schemas with external references
#'   must be bundled first. An explicit `validation = FALSE` is an auditable escape
#'   for reviewed legacy workflows, not a declaration that the schema is compliant.
#' @seealso [Step-by-step guide](https://seanthimons.github.io/specmill/articles/maintenance.html).
#' @export
generate_client <- function(
  root,
  spec = NULL,
  mode = c('check', 'plan', 'apply'),
  config = NULL,
  callbacks = new.env(parent = emptyenv()),
  adopt = list(),
  artifacts = c('wrappers', 'tests', 'documentation'),
  validation = NULL,
  deferrals = NULL,
  prune = NULL,
  confirm = NULL,
  absent_overrides = c('error', 'warn')
) {
  mode <- match.arg(mode)
  absent_overrides <- match.arg(absent_overrides)
  deferral_request <- deferral_arguments(deferrals)
  prune <- prune_request(prune)
  prune_confirm(confirm)
  authentication <- NULL
  sitrep <- NULL
  probe_review_rows <- NULL
  if (
    !is.character(artifacts) ||
      !length(artifacts) ||
      anyNA(artifacts) ||
      length(setdiff(artifacts, c('wrappers', 'tests', 'documentation')))
  ) {
    stop('Unknown or empty generation artifacts')
  }
  root <- normalizePath(root, winslash = '/', mustWork = TRUE)
  if (identical(prune, 'all')) {
    return(purge_client(root, mode, confirm))
  }
  config_fields(adopt, names(adopt), 'adoption hashes')
  for (name in names(adopt)) {
    config_string(adopt[[name]], 'adoption hash')
    if (
      !grepl('^[0-9a-f]{64}$', adopt[[name]]) ||
        !identical(output_hash(project_path(root, name)), adopt[[name]])
    ) {
      stop('Reviewed adoption hash differs: ', name)
    }
  }
  if (is.null(spec) == is.null(config)) {
    stop('Supply exactly one of spec or config')
  }
  if (!is.null(config)) {
    project <- load_project(root, config, callbacks, absent_overrides)
    authentication <- project$authentication
    sitrep <- project$sitrep
    services <- project$services
    inputs <- project$inputs
    formatter <- project$formatter
  } else {
    if (!is.list(spec)) {
      stop('spec must be a list')
    }
    # `$policy` would partial-match `policy_version` when policy is absent.
    spec[['policy']] <- spec[['policy']] %or% list()
    spec[['policy']]$absent_override_mode <- absent_overrides
    services <- list(spec)
    inputs <- spec$files
    formatter <- spec$formatter
  }
  configured_validation <- if (!is.null(config)) {
    project$validation
  } else {
    spec$validation %or% TRUE
  }
  validation <- schema_validation_policy(validation %or% configured_validation)
  schema_files <- unique(normalizePath(
    unlist(lapply(services, `[[`, 'files'), use.names = FALSE),
    winslash = '/',
    mustWork = TRUE
  ))
  # Runtime definitions and documentation are generation inputs too.
  input_directories <- c(
    'R',
    if (
      any(vapply(services, function(x) isTRUE(x$documentation), logical(1)))
    ) {
      c('man', 'data', 'inst')
    }
  )
  runtime_inputs <- function() {
    c(
      unlist(
        lapply(input_directories, function(name) {
          list.files(file.path(root, name), recursive = TRUE, full.names = TRUE)
        }),
        use.names = FALSE
      ),
      file.path(
        root,
        intersect(
          c('DESCRIPTION', 'NAMESPACE', 'LICENSE', 'air.toml', '.air.toml'),
          list.files(root, all.files = TRUE)
        )
      )
    )
  }
  runtime_paths <- runtime_inputs()
  inputs <- unique(c(inputs, runtime_paths))
  input_hash <- function(path) {
    if (
      grepl('\\.(R|Rd|yml|yaml|json|svg|toml)$', path) ||
        basename(path) %in% c('DESCRIPTION', 'NAMESPACE', 'LICENSE', 'WORDLIST')
    ) {
      output_hash(path)
    } else {
      digest::digest(file = path, algo = 'sha256')
    }
  }
  input_hashes <- vapply(
    inputs,
    input_hash,
    character(1)
  )
  manifest_path <- project_path(root, '.specmill/manifest.json')
  baseline <- if (file.exists(manifest_path)) {
    jsonlite::read_json(manifest_path)
  } else {
    list()
  }
  schema_inputs <- inputs[match(
    schema_files,
    normalizePath(inputs, winslash = '/', mustWork = TRUE)
  )]
  schema_labels <- ifelse(
    startsWith(schema_inputs, paste0(root, '/')),
    substring(schema_inputs, nchar(root) + 2L),
    basename(schema_inputs)
  )
  schema_inventory <- generation_schema_inventory(schema_files, schema_labels)
  schema_changes <- if (length(baseline$inputs)) {
    generation_schema_changes(
      schema_files,
      schema_labels,
      vapply(schema_files, input_hash, character(1)),
      baseline,
      schema_inventory,
      services
    )
  } else {
    list()
  }
  if (mode == 'check') {
    for (change in schema_changes) {
      warning(format_schema_change(change), call. = FALSE)
    }
  }
  callback_hash <- function() {
    digest::digest(
      lapply(as.list(callbacks), function(x) {
        if (is.function(x)) list(deparse(formals(x)), deparse(body(x))) else x
      }),
      algo = 'sha256'
    )
  }
  callbacks_before <- callback_hash()
  drift <- list()
  validation_reports <- stats::setNames(
    lapply(schema_files, function(file) {
      if (!validation) {
        return(list(
          source = file,
          status = 'skipped',
          reason = 'Schema validation was explicitly disabled.'
        ))
      }
      validate_schema(file)
    }),
    schema_files
  )
  parsed <- if (!validation) {
    lapply(services, read_service_operations)
  } else {
    lapply(services, validated_service_operations, reports = validation_reports)
  }
  for (service_result in parsed) {
    for (view in service_result$reviewed_validation) {
      validation_reports[[view$source]]$reviewed[[view$service]] <- view
    }
  }
  # Contract-change deferral: withhold enrolled revisions before generation.
  schema_label <- function(file) {
    schema_labels[match(normalizePath(file, winslash = '/'), schema_files)]
  }
  stored_deferrals <- baseline$deferrals %or% list()
  all_inventory <- do.call(c, unname(lapply(parsed, `[[`, 'inventory')))
  all_diagnostics <- do.call(c, unname(lapply(parsed, `[[`, 'diagnostics')))
  find_entries <- function(id, label = NULL) {
    Filter(
      function(x) {
        identical(x$id, id) &&
          (is.null(label) || identical(schema_label(x$source), label))
      },
      all_inventory
    )
  }
  # Only a diagnostic scoped to one operation can be deferred with it.
  document_blocked <- function(source) {
    any(vapply(
      all_diagnostics,
      function(x) {
        identical(x$source, source) && grepl('^(SCHEMA|PATH) ', x$key)
      },
      logical(1)
    ))
  }
  recorded_functions <- function(entry, label) {
    named <- Filter(
      function(op) identical(op$id, entry$id),
      unlist(
        lapply(parsed, `[[`, 'operations'),
        recursive = FALSE
      )
    )
    if (length(named)) {
      return(named[[1L]]$name)
    }
    as.character(unlist(
      baseline$schema_inventory[[label]]$functions[[entry$key]]
    ))
  }
  deferral_report <- list()
  deferral_records <- list()
  deferral_pending <- character()
  deferral_opaque <- list()
  withheld <- character()
  for (id in names(stored_deferrals)) {
    record <- stored_deferrals[[id]]
    if (!is.list(record)) {
      # Unusable metadata is preserved byte for byte and reported as uncertain.
      if (id %in% c(deferral_request$clear, names(deferral_request$enroll))) {
        if (id %in% deferral_request$clear) {
          deferral_report[[id]] <- list(state = 'cleared')
        }
        next
      }
      deferral_opaque[[id]] <- record
      deferral_report[[id]] <- list(
        state = 'uncertain',
        detail = 'enrollment metadata is missing or from an incompatible version'
      )
      next
    }
    label <- record$source
    entries <- if (is.character(label) && length(label) == 1L) {
      find_entries(id, label)
    } else {
      list()
    }
    fingerprint <- if (length(entries)) {
      tryCatch(
        operation_fingerprint(entries[[1L]]$source, record$key),
        error = function(e) NULL
      )
    }
    status <- deferral_state(
      record,
      fingerprint,
      id %in% deferral_request$clear
    )
    if (identical(status$state, 'uncertain') && !length(entries)) {
      status$detail <- 'the operation is not in the current schemas (renamed, removed or moved source)'
    }
    if (id %in% names(deferral_request$enroll)) {
      next
    }
    if (deferral_record(record)) {
      record$functions <- as.character(unlist(record$functions))
      record$version <- deferral_fingerprint_version
    }
    deferral_report[[id]] <- status
    if (status$state %in% c('deferred', 'uncertain')) {
      deferral_records[[id]] <- record
      if (length(entries)) withheld <- c(withheld, id)
    } else if (identical(status$state, 'retry')) {
      deferral_records[[id]] <- record
      deferral_pending <- c(deferral_pending, id)
      deferral_report[[id]]$fingerprint <- fingerprint
    }
  }
  for (unknown in setdiff(deferral_request$clear, names(stored_deferrals))) {
    stop('Cannot clear a deferral that is not enrolled: ', unknown)
  }
  for (id in names(deferral_request$enroll)) {
    entries <- find_entries(id)
    entries <- Filter(function(x) x$status != 'excluded', entries)
    if (length(entries) != 1L) {
      stop(
        'Deferral enrollment needs exactly one selected operation with ID: ',
        id
      )
    }
    entry <- entries[[1L]]
    label <- schema_label(entry$source)
    if (document_blocked(entry$source)) {
      stop('A document-level finding blocks ', id, '; it cannot be deferred')
    }
    fingerprint <- tryCatch(
      operation_fingerprint(entry$source, entry$key),
      error = function(e) {
        stop(
          'Cannot fingerprint ',
          id,
          ' for deferral: ',
          conditionMessage(e),
          call. = FALSE
        )
      }
    )
    deferral_records[[id]] <- list(
      key = entry$key,
      source = label,
      reason = deferral_request$enroll[[id]],
      fingerprint = fingerprint,
      version = deferral_fingerprint_version,
      functions = unique(c(
        recorded_functions(entry, label),
        if (is.list(stored_deferrals[[id]])) {
          as.character(unlist(stored_deferrals[[id]]$functions))
        }
      ))
    )
    deferral_report[[id]] <- list(
      state = 'enrolled',
      detail = deferral_request$enroll[[id]]
    )
    withheld <- c(withheld, id)
  }
  withhold_operations <- function(result) {
    keep <- function(x) !x$id %in% withheld
    for (field in c(
      'operations',
      'diagnostics',
      'mapping_diagnostics',
      'retained_diagnostics',
      'server_diagnostics'
    )) {
      result[[field]] <- Filter(keep, result[[field]])
    }
    result
  }
  parsed <- lapply(parsed, withhold_operations)
  operations <- do.call(c, unname(lapply(parsed, `[[`, 'operations')))
  diagnostics <- do.call(c, unname(lapply(parsed, `[[`, 'diagnostics')))
  inventory <- do.call(c, unname(lapply(parsed, `[[`, 'inventory')))
  # A retried revision that is still blocked may be re-enrolled only when its
  # service opted in to the typed diagnostic codes of every finding.
  absorb_retries <- function() {
    for (id in deferral_pending) {
      found <- Filter(function(x) identical(x$id, id), diagnostics)
      if (!length(found)) {
        next
      }
      record <- deferral_records[[id]]
      service <- Find(
        function(x) identical(x$id, found[[1L]]$service),
        services
      )
      codes <- vapply(
        found,
        function(x) x$code %or% 'unclassified_error',
        character(1)
      )
      reason <- paste(
        unique(vapply(found, function(x) x$reason %or% '', character(1))),
        collapse = '; '
      )
      if (
        length(service$deferral_codes) && all(codes %in% service$deferral_codes)
      ) {
        record$fingerprint <- deferral_report[[id]]$fingerprint
        record$reason <- substr(
          gsub(
            '[\r\n]+',
            ' ',
            paste0(
              'Automatic (',
              paste(unique(codes), collapse = ', '),
              '): ',
              reason
            )
          ),
          1L,
          500L
        )
        deferral_records[[id]] <<- record
        deferral_report[[id]] <<- list(state = 'auto_enrolled', detail = reason)
        withheld <<- c(withheld, id)
        diagnostics <<- Filter(function(x) !identical(x$id, id), diagnostics)
      } else {
        deferral_report[[id]] <<- list(state = 'retry_blocked', detail = reason)
      }
      deferral_pending <<- setdiff(deferral_pending, id)
    }
  }
  absorb_retries()
  operation_names <- vapply(operations, `[[`, character(1), 'name')
  if (anyDuplicated(tolower(operation_names))) {
    stop('Operation names collide across services (including case)')
  }
  reserved <- unlist(
    lapply(services, function(x) c(x$helper, x$hook_callback %or% 'run_hook')),
    use.names = FALSE
  )
  if (!is.null(authentication)) {
    helpers <- c('api_auth', 'api_token', 'set_api_token')
    if (any(vapply(authentication, is.list, logical(1)))) {
      helpers <- c(helpers, 'api_login', 'api_logout')
    }
    if (
      any(operation_names %in% helpers) ||
        any(startsWith(operation_names, 'api_oauth_'))
    ) {
      stop('Operation collides with authentication helper')
    }
  }
  if (any(operation_names %in% reserved)) {
    stop('Wrapper name collides with a helper or callback')
  }
  runtime_definitions <- client_definitions(root)
  if (!is.null(sitrep)) {
    check_sitrep_name(root, project$package, operation_names, baseline$files)
  }
  controls <- names(Filter(
    function(x) basename(x$file_path) == 'api_options.R',
    runtime_definitions
  ))
  if (any(operation_names %in% controls)) {
    stop(
      'Operation collides with a client session control; supply a name override'
    )
  }
  companions <- unlist(
    lapply(services, function(x) {
      paste0(
        x$helper,
        c(
          '_then',
          '_decode',
          '_delimited',
          '_records',
          '_table',
          '_each',
          '_combine',
          '_pages',
          '_build',
          '_batched',
          '_cached',
          '_cache_clear',
          '_cache_dir',
          '_cache_store',
          '_paginated',
          '_pagination_token',
          '_paginated_links'
        )
      )
    }),
    use.names = FALSE
  )
  if (
    any(operation_names %in% intersect(companions, names(runtime_definitions)))
  ) {
    stop('Operation collides with a client companion; supply a name override')
  }
  # The batch flag, the cache stores and the async notice are not plain function
  # definitions, so they never appear among them.
  if (
    any(
      operation_names %in%
        outer(
          vapply(services, function(x) x$helper %or% '', character(1)),
          c('_batch_state', '_cache_state', '_async_notice'),
          paste0
        )
    )
  ) {
    stop('Operation collides with a client companion; supply a name override')
  }
  # Public literals stay plain unless the package shadows a base data constructor.
  guard_literals <- any(
    c(operation_names, names(runtime_definitions), imported_names(root)) %in%
      literal_constructors
  )
  if (
    !is.null(config) &&
      !all(reserved %in% c(names(runtime_definitions), 'run_hook'))
  ) {
    stop('Configured helper or callback has no client runtime definition')
  }
  if (mode != 'plan' && length(diagnostics)) {
    stop(
      'Unsupported selected operations; inspect plan diagnostics before generation'
    )
  }
  desired <- list()
  owners <- list()
  configured_operations <- list()
  rule_records <- list()
  prior_rules <- operation_rule_history(baseline$parameter_rules)
  prior_bindings <- parameter_rule_index(baseline$argument_bindings)
  bindings <- Filter(
    function(x) x$operation_id %in% withheld,
    baseline$argument_bindings %or% list()
  )
  query_baselines <- Filter(
    function(x) x$operation_id %in% withheld,
    baseline$query_baselines %or% list()
  )
  default_blocked <- list()
  retained_sources <- character()
  source_names <- list()
  portable_rename_ids <- character()
  split_sources <- character()
  portable_sources <- list()
  previous <- baseline$files %or% list()
  testing_entries <- list()
  automatic <- !is.null(config) &&
    project$automatic_tests &&
    'tests' %in% artifacts
  automatic_cases <- list()
  automatic_report <- NULL
  uncached <- list()
  sequential <- list()
  for (i in seq_along(services)) {
    service <- services[[i]]
    renderer <- service$renderer %or% render_operation
    for (op in parsed[[i]]$operations) {
      configured <- configure_operation(op, service, prior_bindings)
      bindings <- c(bindings, configured$argument_bindings)
      op <- configured$operation
      if (
        !is.null(op$response_cache) &&
          !paste0(configured$spec$helper, '_cached') %in%
            names(runtime_definitions)
      ) {
        stop(
          'response_cache needs the cache companion in the client request helper: ',
          paste0(configured$spec$helper, '_cached'),
          ' is missing'
        )
      }
      if (!is.null(op$uncached_by)) {
        uncached[[op$id]] <- op$uncached_by
      }
      if (
        !is.null(op$response_policy) &&
          (!op$response_policy %in% names(runtime_definitions) ||
            op$response_policy %in% operation_names)
      ) {
        stop(
          'Missing client response policy or wrapper collision: ',
          op$response_policy
        )
      }
      validator <- configured$spec$validate_inputs
      if (
        !is.null(validator) &&
          (!validator %in% names(runtime_definitions) ||
            validator %in% operation_names)
      ) {
        stop(
          'Missing client validate_inputs function or wrapper collision: ',
          validator
        )
      }
      result_formatter <- configured$spec$result_formatter
      if (
        !is.null(result_formatter) &&
          (!result_formatter %in% names(runtime_definitions) ||
            result_formatter %in% operation_names)
      ) {
        stop(
          'Missing client result_formatter function or wrapper collision: ',
          result_formatter
        )
      }
      cache <- configured$spec$cache
      if (!is.null(cache)) {
        for (name in cache_callbacks(cache)) {
          if (
            !name %in% names(runtime_definitions) || name %in% operation_names
          ) {
            stop('Missing client cache callback or wrapper collision: ', name)
          }
        }
        if (identical(cache$mode, 'items') && !is.null(config)) {
          metadata <- read.dcf(project_path(root, 'DESCRIPTION'))[1L, ]
          imports <- if ('Imports' %in% names(metadata)) {
            trimws(sub(
              ' *\\(.*',
              '',
              strsplit(metadata[['Imports']], ',')[[1L]]
            ))
          } else {
            character()
          }
          if (!'purrr' %in% imports) {
            stop(
              'cache items mode requires purrr in client DESCRIPTION Imports'
            )
          }
        }
      }
      request_pagination <- configured$spec$request$pagination
      if (!is.null(request_pagination)) {
        for (name in unlist(
          request_pagination[c('items', 'completed', 'advance')],
          use.names = FALSE
        )) {
          if (
            !name %in% names(runtime_definitions) || name %in% operation_names
          ) {
            stop(
              'Missing client request.pagination callback or wrapper collision: ',
              name
            )
          }
        }
        helper <- configured$spec$helper
        needed <- paste0(helper, c('_pages', '_paginated', '_combine'))
        adapter <- runtime_definitions[[paste0(helper, '_pages')]]
        if (
          !is.null(config) &&
            (!all(needed %in% names(runtime_definitions)) ||
              !all(
                c('size_parameter', 'page_size', 'advance') %in%
                  names(tg_formal_records(adapter$expr))
              ))
        ) {
          stop(
            'request.pagination needs the current client pagination companions; adopt the current helper template: ',
            op$id
          )
        }
      }
      retry_policy <- op$request_controls$retry_policy
      if (
        !is.null(retry_policy) &&
          (!retry_policy %in% names(runtime_definitions) ||
            retry_policy %in% operation_names)
      ) {
        stop('Missing client retry policy or wrapper collision: ', retry_policy)
      }
      resolver <- op$server_resolver$name
      if (
        !is.null(resolver) &&
          (!resolver %in% names(runtime_definitions) ||
            resolver %in% operation_names)
      ) {
        stop('Missing client server resolver or wrapper collision: ', resolver)
      }
      op$guard_literals <- guard_literals
      operation_spec <- configured$spec
      op <- configure_batch_limits(op, operation_spec, service)
      if (
        !is.null(op$iterate$empty) &&
          (!op$iterate$empty %in% names(runtime_definitions) ||
            op$iterate$empty %in% operation_names)
      ) {
        stop(
          'Missing client batch.empty function or wrapper collision: ',
          op$iterate$empty
        )
      }
      if (
        !is.null(op$iterate) &&
          !is.null(config) &&
          !all(
            paste0(operation_spec$helper, c('_each', '_combine')) %in%
              names(runtime_definitions)
          )
      ) {
        stop(
          'batch.fan_out and batch.split need ',
          operation_spec$helper,
          '_each() and ',
          operation_spec$helper,
          '_combine() in the client helper file: ',
          op$id,
          '. Compare the helper with the current template and adopt them.'
        )
      }
      # A ceiling of 1 is the plain sequential wrapper, which no option can raise.
      if (isTRUE(op$iterate$concurrency == 1)) {
        op$iterate$concurrency <- NULL
      }
      if (!is.null(op$iterate$concurrency)) {
        request_mapping <- operation_spec[['request']]
        parallel_controls <- op$request_controls
        if (!is.null(request_mapping)) {
          # A complete mapping replaces the generated call, including its controls.
          binding <- request_mapping$arguments[['request_controls']]
          parallel_controls <- binding$value
          if (!is.null(parallel_controls)) {
            validate_settings(list(request_controls = parallel_controls), op$id)
          }
        }
        # Inherited ceilings apply only where they fit; operation-level ones must fit.
        blocker <- if (
          !is.null(service$operations[[op$key]]$batch$concurrency)
        ) {
          NULL
        } else if (
          !is.null(
            pagination_settings(
              op,
              operation_spec[['pagination']] %or% list(),
              service$operations[[op$key]][['pagination']] %or% list()
            )
          ) ||
            !is.null(operation_spec$request$pagination)
        ) {
          'pagination'
        } else if (
          !is.null(operation_spec$cache) || !is.null(op$response_cache)
        ) {
          'cache'
        } else if (
          !is.null(operation_spec$route_guard) &&
            !isFALSE(operation_spec$route_guard)
        ) {
          'route_guard'
        } else if (isTRUE(operation_spec$preserve_visibility)) {
          'preserve_visibility'
        } else if (
          !is.null(request_mapping) && is.null(parallel_controls$throttle)
        ) {
          'mapped request_controls.throttle'
        } else if (isTRUE(parallel_controls$max_retries > 0)) {
          'max_retries'
        }
        if (!is.null(blocker)) {
          sequential[[op$id]] <- blocker
          op$iterate$concurrency <- NULL
        }
      }
      if (!is.null(op$iterate$concurrency)) {
        if (is.null(parallel_controls$throttle)) {
          stop(
            'batch.concurrency requires request_controls.throttle',
            if (!is.null(request_mapping)) {
              ' in request.arguments.request_controls.value'
            },
            ': ',
            op$id
          )
        }
        if (isTRUE(parallel_controls$max_retries > 0)) {
          stop('batch.concurrency requires max_retries = 0: ', op$id)
        }
      }
      if (!is.null(op$iterate$concurrency) && !is.null(config)) {
        runner <- runtime_definitions[[paste0(operation_spec$helper, '_each')]]
        native <- runtime_definitions[[operation_spec$helper]]
        if (
          !paste0(operation_spec$helper, '_then') %in%
            names(runtime_definitions) ||
            !'concurrency' %in% names(formals(eval(runner$expr, baseenv()))) ||
            # The session kill switch: an older helper would ignore it silently.
            !any(grepl(
              'policy$concurrency',
              deparse(runner$expr),
              fixed = TRUE
            )) ||
            !'.prepare' %in% names(formals(eval(native$expr, baseenv())))
        ) {
          stop(
            'batch.concurrency needs the current client helper with _then(), .prepare and concurrency option support: ',
            op$id,
            '. Compare the helper with the current template and adopt it.'
          )
        }
      }
      if (isTRUE(operation_spec$async) && !is.null(config)) {
        native <- runtime_definitions[[operation_spec$helper]]
        if (
          !paste0(operation_spec$helper, '_then') %in%
            names(runtime_definitions) ||
            !'.async' %in% names(formals(eval(native$expr, baseenv())))
        ) {
          stop(
            'async needs the current client helper with _then() and .async support: ',
            op$id,
            '. Compare the helper with the current template and adopt it.'
          )
        }
      }
      if (!is.null(op$iterate$warning)) {
        warning_formatter <- op$iterate$warning
        if (
          is.character(warning_formatter) &&
            (!warning_formatter %in% names(runtime_definitions) ||
              warning_formatter %in% operation_names)
        ) {
          stop(
            'Missing client batch.warning function or wrapper collision: ',
            warning_formatter
          )
        }
        runner <- runtime_definitions[[paste0(operation_spec$helper, '_each')]]
        if (
          !is.null(config) &&
            !'warning' %in% names(formals(eval(runner$expr, baseenv())))
        ) {
          stop(
            'batch.warning needs the current ',
            operation_spec$helper,
            '_each() helper with a warning argument: ',
            op$id
          )
        }
      }
      op$paginate <- pagination_settings(
        op,
        operation_spec[['pagination']] %or% list(),
        service$operations[[op$key]][['pagination']] %or% list()
      )
      if (!is.null(op$paginate)) {
        if (identical(operation_spec$implementation, 'existing')) {
          stop('pagination requires a generated implementation: ', op$id)
        }
        # Cursors may be numbers at run time, so a client cursor input must be
        # checked against its declared type before the first request.
        if (
          identical(op$paginate$mode, 'cursor') &&
            identical(op$paginate$location, 'client')
        ) {
          for (index in seq_along(op$parameters)) {
            if (
              identical(op$parameters[[index]]$name, op$paginate$parameter) &&
                identical(op$parameters[[index]]$location, 'client')
            ) {
              op$parameters[[index]]$constrained <- TRUE
            }
          }
        }
        taken <- c(
          parameter_names(op$parameters),
          if (!is.null(op$body)) body_argument_name(op)
        )
        if (any(c('all_pages', 'max_pages') %in% taken)) {
          stop(
            'pagination adds the arguments all_pages and max_pages, which ',
            'collide with an argument of ',
            op$id
          )
        }
        for (callback in c(
          if (!identical(op$paginate$completed, 'empty')) op$paginate$completed,
          op$paginate$next_cursor,
          op$paginate$items,
          op$paginate$on_limit
        )) {
          if (
            !callback %in% names(runtime_definitions) ||
              callback %in% operation_names
          ) {
            stop(
              'Missing client pagination callback or wrapper collision: ',
              callback
            )
          }
        }
        op <- apply_pagination_defaults(op)
        helper <- operation_spec$helper
        extended <- op$paginate$mode %in%
          c('cursor', 'offset') ||
          !is.null(op$paginate$items) ||
          !is.null(op$paginate$on_limit) ||
          op$paginate$error_policy != 'stop' ||
          !op$paginate$warn_limits ||
          !op$paginate$warn_errors ||
          !op$paginate$stop_on_empty
        adapter <- runtime_definitions[[paste0(helper, '_pages')]]
        if (extended && !is.null(config) && !is.null(adapter)) {
          accepted <- names(tg_formal_records(adapter$expr))
          required <- c(
            'mode',
            'next_cursor',
            'items',
            'error_policy',
            'warn_limits',
            'warn_errors',
            'stop_on_empty',
            'on_limit',
            if (identical(op$paginate$mode, 'offset')) {
              c('size_parameter', 'page_size')
            }
          )
          if (!'...' %in% accepted && !all(required %in% accepted)) {
            stop(
              'Cursor/extended pagination needs the current ',
              helper,
              '_pages() adapter; adopt the current helper template: ',
              op$id
            )
          }
        }
        needed <- paste0(helper, c('_paginated', '_combine', '_pages'))
        engine <- runtime_definitions[[paste0(helper, '_paginated')]]
        if (
          extended &&
            !is.null(config) &&
            !is.null(engine) &&
            !all(
              c('warn_errors', 'stop_on_empty') %in%
                names(tg_formal_records(engine$expr))
            )
        ) {
          stop(
            'Extended pagination needs the current ',
            helper,
            '_paginated() companion: ',
            op$id
          )
        }
        if (
          !is.null(config) &&
            (!all(needed %in% names(runtime_definitions)) ||
              !grepl(
                'offset mode requires size_parameter',
                paste(deparse(engine$expr), collapse = '\n'),
                fixed = TRUE
              ))
        ) {
          stop(
            'pagination needs ',
            paste0(needed, '()', collapse = ', '),
            ' in the client helper file, including a ',
            helper,
            '_paginated() that allows page mode without a size: ',
            op$id,
            '. Initialize the client with the pagination companion, or compare ',
            'the helper with the current template and adopt them.'
          )
        }
      }
      if (!is.null(authentication) && is.null(operation_spec[['request']])) {
        credential_map <- service$authentication
        envvars <- if (is.null(credential_map)) {
          authentication
        } else {
          setNames(
            authentication[unlist(credential_map)],
            names(credential_map)
          )
        }
        op$auth <- client_operation_authentication(op, envvars)
        if (!is.null(credential_map)) {
          op$auth <- lapply(op$auth, function(requirement) {
            lapply(requirement, function(scheme) {
              scheme$scheme <- credential_map[[scheme$scheme]] %or%
                scheme$scheme
              scheme
            })
          })
        }
      }
      if (!is.null(service$prepare)) {
        prepared <- service$prepare(op)
        if (
          !identical(
            prepared[c('id', 'name', 'service', 'key')],
            op[c('id', 'name', 'service', 'key')]
          )
        ) {
          stop(
            'Preparation callback must preserve operation identity and configured name'
          )
        }
        op <- prepared
      }
      default_diagnostics <- if (
        identical(renderer, render_operation) &&
          !identical(operation_spec$implementation, 'existing')
      ) {
        parameter_default_diagnostics(
          op,
          native_transport = is.null(operation_spec[['request']]),
          rules = configured$parameter_rules
        )
      } else {
        list()
      }
      rule_records <- c(
        rule_records,
        operation_rule_records(
          configured,
          service,
          prior_rules,
          default_diagnostics
        )
      )
      if (length(default_diagnostics)) {
        diagnostics <- c(diagnostics, default_diagnostics)
        prior <- if (
          length(baseline$schema_inventory) && length(op$source) == 1L
        ) {
          baseline$schema_inventory[[schema_label(op$source)]]$functions[[
            op$key
          ]]
        }
        default_blocked[[op$id]] <- unique(c(op$name, unlist(prior)))
        for (j in seq_along(inventory)) {
          if (identical(inventory[[j]]$id, op$id)) {
            inventory[[j]]$status <- 'unsupported'
            inventory[[j]]$classification <- 'review_required'
            inventory[[j]]$code <- default_diagnostics[[1L]]$code
            inventory[[j]]$source_location <- default_diagnostics[[
              1L
            ]]$source_location
            inventory[[j]]$guidance <- default_diagnostics[[1L]]$guidance
            inventory[[j]]$reason <- paste(
              vapply(default_diagnostics, `[[`, character(1), 'reason'),
              collapse = '; '
            )
          }
        }
        next
      }
      if (
        !is.null(config) &&
          'wrappers' %in% artifacts &&
          identical(renderer, render_operation)
      ) {
        query_baselines <- c(
          query_baselines,
          unruled_query_defaults(op, configured, service)
        )
      }
      configured_operations[[op$name]] <- op
      file <- operation_spec[['file']] %or% paste0('R/', op$name, '.R')
      original_file <- file
      file <- portable_output_path(root, file)
      if (
        !is.null(portable_sources[[file]]) &&
          !identical(portable_sources[[file]], original_file)
      ) {
        stop('Portable wrapper filenames collide: ', file)
      }
      portable_sources[[file]] <- original_file
      path <- project_path(root, file)
      if (!grepl('^R/[^/]+\\.R$', file)) {
        stop('Wrapper file must be directly inside R/')
      }
      definition <- runtime_definitions[[op$name]]
      if (!is.null(definition) && !identical(definition$file_path, path)) {
        old_file <- substring(definition$file_path, nchar(root) + 2L)
        # An unedited owned file may hand a definition to any generated file, so
        # a service id or grouping change can split it.
        owned_move <- !is.null(previous[[old_file]]) &&
          !identical(operation_spec$implementation, 'existing') &&
          identical(
            output_hash(definition$file_path),
            previous[[old_file]]$hash
          )
        if (owned_move) {
          portable_rename_ids <- union(portable_rename_ids, op$id)
          split_sources <- union(split_sources, old_file)
        }
        if (!owned_move) {
          stop(
            'Wrapper collides with an existing definition in ',
            definition$file_path
          )
        }
      }
      rd_file <- portable_output_path(root, paste0('man/', op$name, '.Rd'))
      if (
        !is.null(portable_sources[[rd_file]]) &&
          !identical(portable_sources[[rd_file]], op$name)
      ) {
        stop('Portable documentation filenames collide: ', rd_file)
      }
      portable_sources[[rd_file]] <- op$name
      if (!identical(rd_file, paste0('man/', op$name, '.Rd'))) {
        op$rdname <- tools::file_path_sans_ext(basename(rd_file))
      }
      code <- renderer(op, operation_spec)
      if (!is.null(definition)) {
        original_formals <- as.list(formals(eval(definition$expr, baseenv())))
        candidate_formals <- as.list(formals(eval(
          parse(text = code)[[1L]][[3L]],
          baseenv()
        )))
        if (
          has_protected_lifecycle(path) &&
            !owned_output(path, previous[[file]]) &&
            !identical(original_formals, candidate_formals)
        ) {
          stop('Protected implementation public contract differs: ', op$name)
        }
        for (parameter in union(
          names(original_formals),
          names(candidate_formals)
        )) {
          if (
            !identical(
              original_formals[parameter],
              candidate_formals[parameter]
            )
          ) {
            drift[[length(drift) + 1L]] <- list(
              endpoint = op$id,
              parameter = parameter
            )
          }
        }
        if (
          setequal(names(original_formals), names(candidate_formals)) &&
            !identical(names(original_formals), names(candidate_formals))
        ) {
          drift[[length(drift) + 1L]] <- list(
            endpoint = op$id,
            parameter = '<order>'
          )
        }
      }
      if (identical(operation_spec$implementation, 'existing')) {
        if (is.null(definition)) {
          stop('Missing existing implementation: ', op$name)
        }
        candidate <- eval(parse(text = code)[[1L]][[3L]], baseenv())
        original <- eval(definition$expr, baseenv())
        if (!identical(formals(candidate), formals(original))) {
          stop('Existing implementation public contract differs: ', op$name)
        }
        retained_sources <- union(retained_sources, file)
      } else {
        desired[[file]] <- paste(c(desired[[file]], code), collapse = '\n\n')
        owners[[file]] <- c(owners[[file]], op$id)
        source_names[[file]] <- c(source_names[[file]], op$name)
      }
      if (!is.null(config)) {
        helper_definition <- runtime_definitions[[operation_spec$helper]]
        if (is.null(helper_definition)) {
          stop('Missing client helper: ', operation_spec$helper)
        }
        preserve_errors <- isTRUE(op$request_controls$preserve_errors) ||
          isTRUE(
            operation_spec$request$arguments$request_controls$value$preserve_errors
          )
        if (
          preserve_errors &&
            !any(grepl(
              'preserve_errors',
              deparse(helper_definition$expr),
              fixed = TRUE
            ))
        ) {
          stop(
            'request_controls.preserve_errors needs the current client helper template: ',
            op$id
          )
        }
        error_hint <- !is.null(op$request_controls$error_hint) ||
          !is.null(
            operation_spec$request$arguments$request_controls$value$error_hint
          )
        if (
          error_hint &&
            !any(grepl(
              'error_hint',
              deparse(helper_definition$expr),
              fixed = TRUE
            ))
        ) {
          stop(
            'request_controls.error_hint needs the current client helper template: ',
            op$id
          )
        }
        if (
          preserve_errors &&
            !paste0(operation_spec$helper, '_decode') %in%
              names(runtime_definitions)
        ) {
          stop(
            'request_controls.preserve_errors needs the current client decoder companion: ',
            op$id
          )
        }
        helper_formals <- tg_formal_records(helper_definition$expr)
        required_arguments <- names(Filter(
          function(x) isTRUE(x$required),
          helper_formals
        ))
        sent_arguments <- if (is.null(operation_spec[['request']])) {
          c(
            'method',
            'path',
            'path_params',
            'query',
            'body',
            transport_arguments(op)
          )
        } else {
          names(operation_spec[['request']]$arguments)
        }
        missing_arguments <- setdiff(required_arguments, sent_arguments)
        if (length(missing_arguments)) {
          stop(
            'Missing required helper arguments for ',
            op$id,
            ': ',
            paste(missing_arguments, collapse = ', ')
          )
        }
        if (
          !'...' %in% names(helper_formals) &&
            length(setdiff(sent_arguments, names(helper_formals)))
        ) {
          stop(
            'Unknown helper arguments for ',
            op$id,
            ': ',
            paste(
              setdiff(sent_arguments, names(helper_formals)),
              collapse = ', '
            ),
            '. Review and update the client-owned helper or use a complete request mapping.'
          )
        }
      }
      if (automatic) {
        automatic_cases[[op$id]] <- automatic_operation(
          op,
          operation_spec,
          runtime_definitions
        )
      }
      contract <- fixed_contract(service, op)
      if (!is.null(contract)) {
        if (
          !is.null(config) &&
            'calls' %in% names(contract) &&
            length(setdiff(
              vapply(contract$calls, `[[`, character(1), 'helper'),
              names(runtime_definitions)
            ))
        ) {
          stop('Contract references a missing client helper: ', op$name)
        }
        test_file <- paste0(
          'tests/testthat/test-',
          if ('calls' %in% names(contract)) 'contract-',
          op$name,
          '.R'
        )
        test_file <- portable_output_path(root, test_file)
        if (test_file %in% names(desired)) {
          stop('Portable test filenames collide: ', test_file)
        }
        desired[[test_file]] <- render_contract(op, operation_spec, contract)
        owners[[test_file]] <- op$id
      }
      if (!is.null(service$testing)) {
        testing_entries[[service$id]][[op$name]] <- list(
          id = op$id,
          key = op$key,
          record = list(name = op$name, contract_declared = !is.null(contract)),
          configured = list(operation = op, spec = operation_spec)
        )
      }
    }
  }
  if (mode != 'plan' && length(default_blocked)) {
    errors <- Filter(function(x) x$id %in% names(default_blocked), diagnostics)
    stop(
      'Invalid selected operation defaults. ',
      paste(
        vapply(errors, function(x) paste(x$id, x$reason), character(1)),
        collapse = '\n'
      ),
      call. = FALSE
    )
  }
  if (length(uncached)) {
    # An inherited response_cache never blocks generation, so say what it skipped.
    warning(
      'response_cache from defaults was not applied to ',
      paste0(names(uncached), ' (', unlist(uncached), ')', collapse = '; '),
      call. = FALSE
    )
  }
  if (length(sequential)) {
    warning(
      'batch.concurrency from defaults was not applied to ',
      paste0(names(sequential), ' (', unlist(sequential), ')', collapse = '; '),
      call. = FALSE
    )
  }
  absorb_retries()
  if (!is.null(config) && 'tests' %in% artifacts) {
    # A blocked operation has no renderable entry. Keep its scenarios in
    # the read-only plan, without enrolling it as a deferred operation.
    held_names <- unlist(
      lapply(
        deferral_records[intersect(withheld, names(deferral_records))],
        `[[`,
        'functions'
      ),
      use.names = FALSE
    )
    replay <- replay_outputs(
      root,
      services,
      parsed,
      testing_entries,
      runtime_definitions,
      authentication,
      c(held_names, unlist(default_blocked, use.names = FALSE)),
      union(withheld, names(default_blocked)),
      previous
    )
    for (file in names(replay$files)) {
      if (file %in% names(desired)) {
        stop('Portable test filenames collide: ', file)
      }
      desired[[file]] <- replay$files[[file]]
      owners[[file]] <- replay$owners[[file]]
    }
  }
  for (id in deferral_pending) {
    selected <- any(vapply(
      configured_operations,
      function(x) identical(x$id, id),
      logical(1)
    ))
    deferral_report[[id]] <- if (selected) {
      list(
        state = 'retry_recovered',
        detail = 'generated from the changed contract; apply to commit'
      )
    } else {
      list(
        state = 'uncertain',
        detail = 'the retried operation is no longer selected for generation'
      )
    }
  }
  inventory <- lapply(inventory, function(x) {
    if (x$id %in% withheld) {
      x$status <- 'deferred'
      x$classification <- 'deferred'
      x$reason <- paste('Deferred:', deferral_records[[x$id]]$reason)
    }
    x
  })
  if (automatic) {
    suite <- automatic_outputs(
      root,
      inventory,
      automatic_cases,
      project$package,
      previous,
      runtime_definitions
    )
    automatic_report <- suite$report
    if (NROW(automatic_report)) {
      policy_files <- vapply(services, `[[`, character(1), 'policy_file')
      automatic_report$policy_file <- unname(policy_files[
        automatic_report$service
      ])
    }
    for (file in names(suite$files)) {
      if (file %in% names(desired)) {
        if (file == replay_runner_file) {
          next
        }
        stop('Portable test filenames collide: ', file)
      }
      desired[[file]] <- suite$files[[file]]
      owners[[file]] <- paste('specmill automatic', file)
    }
  }
  # Compare effective security across services after applying reviewed corrections.
  if (!is.null(authentication)) {
    warn_unsecured_operations(configured_operations)
  }
  if (length(intersect(retained_sources, names(source_names)))) {
    stop('Cannot replace a file containing a retained implementation')
  }
  manifest_path <- project_path(root, '.specmill/manifest.json')
  previous <- if (file.exists(manifest_path)) {
    jsonlite::read_json(manifest_path)$files
  } else {
    list()
  }
  # A deferred function keeps its place in a file that a healthy sibling rewrites.
  for (id in intersect(withheld, names(deferral_records))) {
    holders <- names(previous)[vapply(
      previous,
      function(x) id %in% unlist(x$operations),
      logical(1)
    )]
    for (file in intersect(holders, names(desired))) {
      if (!startsWith(file, 'R/')) {
        next
      }
      for (name in deferral_records[[id]]$functions) {
        text <- if (!name %in% source_names[[file]]) {
          deferral_member_text(project_path(root, file), name)
        }
        if (!is.null(text)) {
          desired[[file]] <- paste(c(desired[[file]], text), collapse = '\n\n')
          source_names[[file]] <- c(source_names[[file]], name)
        }
      }
      owners[[file]] <- union(owners[[file]], id)
    }
  }
  named_ids <- unlist(
    lapply(seq_along(services), function(i) {
      keys <- names(services[[i]][['policy']]$names)
      vapply(
        Filter(function(op) op$key %in% keys, parsed[[i]]$operations),
        `[[`,
        character(1),
        'id'
      )
    }),
    use.names = FALSE
  )
  portable_moves <- names(previous)[vapply(
    names(previous),
    function(file) {
      target <- portable_output_path(root, file)
      !identical(target, file) &&
        target %in% names(desired) &&
        setequal(unlist(previous[[file]]$operations), owners[[target]])
    },
    logical(1)
  )]
  portable_rename_ids <- union(
    portable_rename_ids,
    unlist(
      lapply(
        previous[portable_moves],
        `[[`,
        'operations'
      ),
      use.names = FALSE
    )
  )
  named_ids <- union(named_ids, portable_rename_ids)
  named_ids <- setdiff(named_ids, names(default_blocked))
  excluded <- vapply(
    Filter(function(x) x$status == 'excluded', inventory),
    `[[`,
    character(1),
    'id'
  )
  grouped_rename_ids <- character()
  protected_groups <- list()
  for (file in names(source_names)) {
    path <- project_path(root, file)
    if (!file.exists(path)) {
      next
    }
    definitions <- tg_find_function_defs_in_file(path)
    if (
      has_protected_lifecycle(path) &&
        !owned_output(path, previous[[file]]) &&
        length(setdiff(source_names[[file]], names(definitions)))
    ) {
      stop(
        'Protected grouped source cannot add selected implementations: ',
        file
      )
    }
    expressions <- as.list(parse(path))
    extra_names <- setdiff(names(definitions), source_names[[file]])
    if (length(extra_names) && !is.null(previous[[file]])) {
      ids <- unlist(previous[[file]]$operations)
      unmapped <- Filter(
        function(op) op$id %in% setdiff(ids, named_ids),
        configured_operations
      )
      unmapped_names <- vapply(unmapped, `[[`, character(1), 'name')
      if (
        length(intersect(ids, union(named_ids, excluded))) &&
          # Every operation the old file held is still written to some file.
          all(
            setdiff(ids, excluded) %in%
              unlist(
                owners[startsWith(names(owners), 'R/')],
                use.names = FALSE
              )
          ) &&
          length(definitions) == length(ids) &&
          all(unmapped_names %in% names(definitions)) &&
          identical(output_hash(path), previous[[file]]$hash)
      ) {
        extra_names <- character()
        grouped_rename_ids <- union(grouped_rename_ids, ids)
      }
    }
    if (
      length(extra_names) ||
        length(expressions) != length(definitions)
    ) {
      # Account for blocked operations alongside retired ones. A read-only
      # plan may explain an owned group, but must never adopt unknown code.
      blocked <- intersect(
        extra_names,
        unlist(
          default_blocked[unlist(previous[[file]]$operations)],
          use.names = FALSE
        )
      )
      retired <- setdiff(extra_names, blocked)
      if (
        mode == 'plan' &&
          length(extra_names) &&
          length(expressions) == length(definitions) &&
          identical(output_hash(path), previous[[file]]$hash) &&
          (!length(retired) ||
            (length(baseline$parameter_rules) &&
              removed_rule_wrappers(
                retired,
                previous[[file]],
                baseline,
                schema_changes
              )))
      ) {
        protected_groups[[file]] <- paste(
          if (length(blocked)) {
            'Resolve invalid defaults before rewriting this grouped file:'
          } else {
            'Review retired wrappers before rewriting this grouped file:'
          },
          paste(extra_names, collapse = ', ')
        )
      } else {
        stop('Mixed file contains undeclared definitions or other code: ', file)
      }
    }
  }
  if (!is.null(authentication)) {
    if ('R/api_auth.R' %in% names(desired)) {
      stop('Authentication helper file conflicts with wrappers')
    }
    template <- file_text(system.file(
      'templates/authentication.R',
      package = 'specmill',
      mustWork = TRUE
    ))
    oauth <- oauth_settings(authentication, configured_operations)
    if (length(oauth)) {
      # Sign-in functions are exported only when a credential uses OAuth.
      template <- paste(
        template,
        file_text(system.file(
          'templates/oauth.R',
          package = 'specmill',
          mustWork = TRUE
        )),
        sep = '\n'
      )
    }
    template <- gsub('AUTH_OAUTH', r_literal(oauth), template, fixed = TRUE)
    desired[['R/api_auth.R']] <- gsub(
      'AUTH_ENVVARS',
      r_literal(Filter(is.character, authentication)),
      template,
      fixed = TRUE
    )
    owners[['R/api_auth.R']] <- 'specmill authentication'
  }
  if (!is.null(sitrep)) {
    if ('r/api_sitrep.r' %in% tolower(names(desired))) {
      stop('Wrapper file collides with R/api_sitrep.R')
    }
    transports <- if (mode == 'plan' || length(sitrep$probes)) {
      sitrep_transports(project, configured_operations, runtime_definitions)
    }
    if (mode == 'plan') {
      probe_review_rows <- probe_candidates(
        project,
        configured_operations,
        transports
      )
    }
    desired[['R/api_sitrep.R']] <- render_sitrep(
      project,
      configured_operations,
      runtime_definitions,
      transports
    )
    owners[['R/api_sitrep.R']] <- 'specmill sitrep'
    if (tolower(sitrep_checks_file) %in% tolower(names(desired))) {
      stop('Wrapper file collides with R/sitrep_checks.R')
    }
    if (!file.exists(project_path(root, sitrep_checks_file))) {
      desired[[sitrep_checks_file]] <- file_text(system.file(
        'templates/sitrep-checks.R',
        package = 'specmill',
        mustWork = TRUE
      ))
      owners[[sitrep_checks_file]] <- character()
    }
  }
  wrapper_sources <- desired[grepl('^R/', names(desired))]
  if (any(grepl('.api_validation$', wrapper_sources, fixed = TRUE))) {
    if ('R/api_validation.R' %in% names(desired)) {
      stop('Validation helper file conflicts with wrappers')
    }
    desired[['R/api_validation.R']] <- validation_runtime()
    owners[['R/api_validation.R']] <- 'specmill validation'
  }
  attr(desired, 'operations') <- owners
  attr(desired, 'routes') <- stats::setNames(
    lapply(
      Filter(function(op) length(op$routes), configured_operations),
      `[[`,
      'routes'
    ),
    vapply(
      Filter(function(op) length(op$routes), configured_operations),
      `[[`,
      character(1),
      'id'
    )
  )
  response_sources <- Filter(
    function(op) length(op$response_sources),
    configured_operations
  )
  opaque_operations <- Filter(
    function(op) !is.null(op$opaque_body),
    configured_operations
  )
  attr(desired, 'opaque_bodies') <- stats::setNames(
    lapply(opaque_operations, `[[`, 'opaque_body'),
    vapply(opaque_operations, `[[`, character(1), 'id')
  )
  attr(desired, 'response_sources') <- stats::setNames(
    lapply(response_sources, `[[`, 'response_sources'),
    vapply(response_sources, `[[`, character(1), 'id')
  )
  if (!is.null(formatter)) {
    desired <- format_output(root, desired, formatter, mode)
  }
  labels <- ifelse(
    startsWith(inputs, paste0(root, '/')),
    substring(inputs, nchar(root) + 2L),
    basename(inputs)
  )
  attr(desired, 'inputs') <- as.list(stats::setNames(input_hashes, labels))
  removals <- character()
  renamed <- character()
  if (file.exists(manifest_path)) {
    removals <- names(Filter(
      function(x) {
        length(x$operations) && all(unlist(x$operations) %in% excluded)
      },
      previous
    ))
    removals <- setdiff(removals, names(desired))
    # Only an explicit name mapping authorizes moving an existing owned output.
    relocated <- names(Filter(
      function(x) {
        ids <- unlist(x$operations)
        length(ids) && all(ids %in% named_ids)
      },
      previous
    ))
    relocated <- grep('^(R/|tests/)', relocated, value = TRUE)
    renamed <- setdiff(relocated, c(names(desired), removals))
    # A replacement of the same artifact kind must exist for every old owner.
    renamed <- Filter(
      function(path) {
        prefix <- if (startsWith(path, 'tests/')) {
          'tests/'
        } else if (startsWith(path, 'man/')) {
          'man/'
        } else {
          'R/'
        }
        replacements <- attr(desired, 'operations')[startsWith(
          names(desired),
          prefix
        )]
        all(unlist(previous[[path]]$operations) %in% unlist(replacements))
      },
      renamed
    )
    for (path in renamed) {
      original <- project_path(root, path)
      if (
        file.exists(original) &&
          !identical(output_hash(original), previous[[path]]$hash)
      ) {
        stop('Protected original blocks configured rename: ', path)
      }
    }
    removals <- union(removals, renamed)
  }
  # Scenario tests and their replay helper belong to declarations, not to
  # operations; apply removes them only while their bytes are unchanged.
  declared_outputs <- names(Filter(
    function(x) {
      any(grepl(
        '^specmill (scenario|replay|hook|automatic)',
        unlist(x$operations)
      ))
    },
    previous
  ))
  removals <- union(removals, setdiff(declared_outputs, names(desired)))
  if (length(prune)) {
    removals <- union(
      removals,
      prune_removals(
        prune,
        previous,
        stored_deferrals,
        unlist(attr(desired, 'operations'), use.names = FALSE),
        names(desired)
      )
    )
  }
  if (any(vapply(services, function(x) isTRUE(x$documentation), logical(1)))) {
    desired <- document_output(root, desired, removals)
    if (length(previous)) {
      old_docs <- setdiff(
        grep('^man/', names(previous), value = TRUE),
        names(desired)
      )
      for (path in old_docs) {
        ids <- unlist(previous[[path]]$operations)
        replacement_ids <- unlist(attr(desired, 'operations')[startsWith(
          names(desired),
          'man/'
        )])
        if (
          length(ids) &&
            (all(ids %in% union(named_ids, grouped_rename_ids)) ||
              (!identical(portable_output_path(root, path), path) &&
                portable_output_path(root, path) %in% names(desired))) &&
            all(ids %in% union(replacement_ids, excluded))
        ) {
          if (
            !identical(
              output_hash(project_path(root, path)),
              previous[[path]]$hash
            )
          ) {
            stop('Protected documentation blocks configured rename: ', path)
          }
          removals <- union(removals, path)
        }
      }
    }
  }
  # Documentation can recreate NAMESPACE after all its previous owners are excluded.
  removals <- setdiff(removals, names(desired))
  # A moved definition would otherwise exist twice: in the new file and in an
  # old owned file that is neither rewritten nor removed.
  orphaned <- setdiff(split_sources, c(names(desired), removals))
  if (length(orphaned)) {
    stop(
      'Owned file still holds definitions moved to other files: ',
      paste(orphaned, collapse = ', ')
    )
  }
  selected_artifact <- function(paths) {
    paths <- paths %or% character()
    kind <- ifelse(
      startsWith(paths, 'R/'),
      'wrappers',
      ifelse(startsWith(paths, 'tests/'), 'tests', 'documentation')
    )
    kind %in% artifacts
  }
  metadata <- attributes(desired)
  desired <- desired[selected_artifact(names(desired))]
  for (name in setdiff(names(metadata), 'names')) {
    attr(desired, name) <- metadata[[name]]
  }
  attr(desired, 'operations') <- attr(desired, 'operations')[names(desired)]
  removals <- removals[selected_artifact(removals)]
  # Record hashes of the resulting source inputs so a second apply is a no-op.
  generated_inputs <- names(desired)[grepl(
    '^(R/|man/|NAMESPACE$)',
    names(desired)
  )]
  attr(desired, 'inputs')[generated_inputs] <- lapply(
    desired[generated_inputs],
    text_hash
  )
  attr(desired, 'inputs') <- attr(desired, 'inputs')[sort(
    setdiff(
      names(attr(desired, 'inputs')),
      removals
    ),
    method = 'radix'
  )]
  for (operation in configured_operations) {
    routes <- c(
      list(list(source = operation$source, key = operation$key)),
      operation$routes
    )
    for (route in routes) {
      source <- if (fs::is_absolute_path(route$source)) {
        route$source
      } else {
        project_path(root, route$source)
      }
      index <- match(
        normalizePath(source, winslash = '/', mustWork = TRUE),
        schema_files
      )
      if (is.na(index)) {
        next
      }
      label <- schema_labels[[index]]
      if (is.null(schema_inventory[[label]])) {
        next
      }
      functions <- schema_inventory[[label]]$functions[[route$key]]
      schema_inventory[[label]]$functions[[route$key]] <- as.list(unique(c(
        unlist(functions),
        operation$name
      )))
    }
  }
  for (id in intersect(withheld, names(deferral_records))) {
    record <- deferral_records[[id]]
    if (
      length(record$functions) && !is.null(schema_inventory[[record$source]])
    ) {
      schema_inventory[[record$source]]$functions[[record$key]] <- as.list(
        unique(c(
          unlist(schema_inventory[[record$source]]$functions[[record$key]]),
          record$functions
        ))
      )
    }
  }
  final_deferrals <- deferral_records
  for (id in names(deferral_report)) {
    state <- deferral_report[[id]]$state
    if (state %in% c('retry_recovered', 'cleared')) {
      final_deferrals[[id]] <- NULL
    }
    # State advances only with the wrapper output it describes.
    if (
      !'wrappers' %in% artifacts &&
        state %in% c('retry_recovered', 'cleared', 'auto_enrolled')
    ) {
      final_deferrals[[id]] <- stored_deferrals[[id]]
    }
  }
  final_deferrals[names(deferral_opaque)] <- deferral_opaque
  attr(desired, 'deferrals') <- final_deferrals[sort(
    as.character(names(final_deferrals)),
    method = 'radix'
  )]
  rule_snapshot <- parameter_rule_snapshot(
    if (!is.null(config)) project$parameter_rules,
    rule_records,
    baseline,
    withheld,
    public_name_context(root, baseline, callbacks, runtime_definitions),
    inventory
  )
  if (mode != 'plan') {
    check_public_renames(rule_snapshot$public_renames)
  }
  blocked_rules <- rule_snapshot$report[
    rule_snapshot$report$blocked,
    ,
    drop = FALSE
  ]
  if (mode != 'plan' && nrow(blocked_rules)) {
    stop(
      'Review changed query defaults before applying. ',
      paste(
        blocked_rules$operation_id,
        blocked_rules$source,
        blocked_rules$reason,
        collapse = '\n'
      ),
      call. = FALSE
    )
  }
  if ('wrappers' %in% artifacts && !is.null(config)) {
    attr(desired, 'parameter_rules') <- rule_snapshot$records
    attr(desired, 'argument_bindings') <- bindings %or% list()
    attr(desired, 'query_baselines') <- query_baselines
  }
  attr(desired, 'schema_inventory') <- schema_inventory
  source_importers <- importer_source_provenance(
    schema_files,
    schema_labels,
    services
  )
  attr(desired, 'importers') <- source_importers
  attr(desired, 'callbacks') <- callbacks_before
  unused_hooks <- list()
  if (any(vapply(services, function(x) length(x$hooks) > 0L, logical(1)))) {
    wrapper_functions <- lapply(runtime_definitions, function(x) {
      eval(x$expr, baseenv())
    })
    replaced_sources <- union(removals, names(desired))
    for (name in replaced_sources[grepl('^R/.*\\.R$', replaced_sources)]) {
      if (!file.exists(project_path(root, name))) {
        next
      }
      removed <- names(tg_find_function_defs_in_file(project_path(root, name)))
      wrapper_functions[removed] <- NULL
    }
    for (name in names(desired)[grepl('\\.R$', names(desired))]) {
      for (expression in as.list(parse(text = desired[[name]]))) {
        if (
          is.call(expression) &&
            identical(expression[[1L]], as.name('<-')) &&
            is.symbol(expression[[2L]]) &&
            is.call(expression[[3L]]) &&
            identical(expression[[3L]][[1L]], as.name('function'))
        ) {
          wrapper_functions[[as.character(expression[[2L]])]] <- eval(
            expression[[3L]],
            baseenv()
          )
        }
      }
    }
    hook_environment <- list2env(wrapper_functions, parent = emptyenv())
    for (service in services) {
      if (!length(service$hooks)) {
        next
      }
      declarations <- service$hooks
      if (!is.null(service$hook_config)) {
        unused_hooks[[service$id]] <- setdiff(
          names(declarations),
          names(wrapper_functions)
        )
        declarations <- declarations[intersect(
          names(declarations),
          names(wrapper_functions)
        )]
      }
      callback <- service$hook_callback %or% 'run_hook'
      combining <- names(Filter(
        function(x) length(x$post_combine) > 0L,
        declarations
      ))
      executor <- runtime_definitions[[callback]]
      if (
        length(combining) &&
          !is.null(executor) &&
          !any(grepl('post_combine', deparse(executor$expr), fixed = TRUE))
      ) {
        stop(
          'post_combine is configured for ',
          paste(combining, collapse = ', '),
          ' but the hook executor ',
          callback,
          '() does not accept that stage. Add "post_combine" to its allowed ',
          'stages and return data$result for it (see vignette("hooks")), or ',
          'remove post_combine from the hook configuration.',
          call. = FALSE
        )
      }
      validation <- validate_hooks(
        declarations,
        wrapper_functions,
        hook_environment,
        callback
      )
      if (!validation$valid) stop(paste(validation$errors, collapse = '\n'))
    }
  }
  validate_inputs <- function() {
    if (
      !identical(runtime_paths, runtime_inputs()) ||
        (!is.null(config) &&
          !identical(
            project$inputs,
            load_project(root, config, callbacks, absent_overrides)$inputs
          ))
    ) {
      stop('Stale input plan; generation input files changed')
    }
    input_hashes_after <- vapply(inputs, input_hash, character(1))
    if (!identical(input_hashes, input_hashes_after)) {
      stop(
        'Stale input plan; inputs changed during generation: ',
        paste(labels[input_hashes != input_hashes_after], collapse = ', ')
      )
    }
    if (!identical(callbacks_before, callback_hash())) {
      stop('Stale input plan; callback definitions changed during generation')
    }
  }
  validate_inputs()
  deferral_lines <- format_deferrals(deferral_report)
  if (length(deferral_lines)) {
    message(paste(
      c('Contract-change deferrals:', deferral_lines),
      collapse = '\n'
    ))
  }
  uncertain <- names(Filter(
    function(x) x$state == 'uncertain',
    deferral_report
  ))
  if (mode == 'check' && length(uncertain)) {
    stop(
      'Deferral cannot be verified; the enrollment is kept. Review, then clear or re-enroll: ',
      paste(uncertain, collapse = ', ')
    )
  }
  if (mode != 'plan' && length(diagnostics)) {
    stop(
      'Invalid selected operation defaults; inspect plan diagnostics before generation'
    )
  }
  if (!is.null(sitrep) && sitrep_checks_file %in% names(desired)) {
    attr(desired, 'create_only') <- sitrep_checks_file
  }
  # Unsupported operations never remove previous output or manual files.
  result <- apply_files(
    root,
    desired,
    remove = removals,
    mode = mode,
    headers = '# Generated with specmill; do not edit by hand.',
    owned = function(path) {
      relative <- substring(path, nchar(root) + 2L)
      !is.null(adopt[[relative]]) &&
        identical(output_hash(path), adopt[[relative]])
    },
    validate = validate_inputs
  )
  if (length(protected_groups)) {
    result <- lapply(result, function(entry) {
      reason <- protected_groups[[entry$file]]
      if (!is.null(reason)) {
        entry$action <- 'protected'
        entry$reason <- reason
      }
      entry
    })
  }
  if (
    mode == 'check' &&
      any(vapply(
        result,
        function(x) !x$action %in% c('unchanged', 'retained'),
        logical(1)
      ))
  ) {
    changes <- Filter(
      function(x) !x$action %in% c('unchanged', 'retained'),
      result
    )
    stop(
      'Generated output is stale or protected; inspect plan: ',
      paste(
        vapply(utils::head(changes, 8L), `[[`, character(1), 'file'),
        collapse = ', '
      )
    )
  }
  structure(
    list(
      files = result,
      schema_changes = schema_changes,
      probe_candidates = probe_review_rows,
      parameter_rules = rule_snapshot$report,
      public_renames = rule_snapshot$public_renames,
      deferrals = deferral_report,
      automatic_tests = automatic_file_status(root, automatic_report, desired),
      excluded = Filter(
        function(x) {
          x$status == 'excluded' && x$reason != 'Not in service include'
        },
        inventory
      ),
      operations = configured_operations,
      drift = drift,
      diagnostics = diagnostics,
      body_diagnostics = lapply(
        Filter(function(op) !is.null(op$opaque_body), operations),
        function(op) {
          c(op[c('id', 'service', 'key', 'source')], op$opaque_body)
        }
      ),
      validation = validation_reports,
      server_diagnostics = do.call(
        c,
        unname(lapply(parsed, `[[`, 'server_diagnostics'))
      ),
      mapping_diagnostics = do.call(
        c,
        unname(lapply(parsed, `[[`, 'mapping_diagnostics'))
      ),
      retained_diagnostics = do.call(
        c,
        unname(lapply(parsed, `[[`, 'retained_diagnostics'))
      ),
      unused_hooks = unused_hooks,
      inventory = inventory,
      retained_sources = retained_sources,
      manifest = list(
        toolkit_version = as.character(utils::packageVersion('specmill')),
        inputs = input_hashes,
        importers = source_importers,
        policy_version = vapply(
          services,
          function(x) x$policy_version %or% 'unspecified',
          character(1)
        )
      )
    ),
    class = c('specmill_generation', 'list')
  )
}

#' @rdname generate_client
#' @param x A generation result.
#' @param ... Unused additional print arguments.
#' @export
print.specmill_generation <- function(x, ...) {
  for (change in x$schema_changes) {
    cat(format_schema_change(change), '\n\n')
  }
  if (!is.null(x$probe_candidates)) {
    rows <- x$probe_candidates
    for (i in which(rows$status %in% c('changed', 'removed'))) {
      cat(
        'Review sitrep probe ',
        rows$id[[i]],
        ' (',
        rows$status[[i]],
        ')\n',
        sep = ''
      )
    }
  }
  if (isTRUE(nrow(x$parameter_rules) > 0L)) {
    print_parameter_rules(x$parameter_rules)
  }
  if (isTRUE(nrow(x$public_renames) > 0L)) {
    print_public_renames(x$public_renames)
  }
  if (length(x$validation)) {
    cat('Schema validation\n')
    for (report in x$validation) {
      cat('  ', basename(report$source), ': ', report$status, '\n', sep = '')
      for (finding in report$findings) {
        if (identical(finding$level, 'warning')) {
          cat('    warning: ', finding$message, '\n', sep = '')
        }
      }
    }
  }
  print_automatic_cases(x$automatic_tests)
  cat('Selected operations (', length(x$operations), ')\n', sep = '')
  for (op in x$operations) {
    cat('  ', op$service, ': ', op$key, ' -> ', op$name, '\n', sep = '')
  }
  cat('\nExcluded operations (', length(x$excluded), ')\n', sep = '')
  for (op in x$excluded) {
    cat('  ', op$service, ': ', op$key, ' - ', op$reason, '\n', sep = '')
  }
  cat('\nFiles to remove\n')
  for (file in Filter(function(file) file$action == 'remove', x$files)) {
    cat('  ', file$file, '\n', sep = '')
  }
  # A configured client resolver supplies the host for these operations (#339).
  resolved <- vapply(
    Filter(function(op) !is.null(op$server_resolver), x$operations),
    function(op) paste(op$id, op$key),
    character(1)
  )
  unresolved <- Filter(
    function(diagnostic) !paste(diagnostic$id, diagnostic$key) %in% resolved,
    x$server_diagnostics
  )
  if (length(unresolved)) {
    cat(
      'Server selection requires an override for live calls.',
      'A base_url supplied during initialization also works.\n'
    )
    for (diagnostic in unresolved) {
      cat('  ', diagnostic$key, ': ', diagnostic$reason, '\n', sep = '')
    }
  }
  if (length(x$body_diagnostics)) {
    cat('Opaque JSON bodies (schema shape is not validated locally):\n')
    for (diagnostic in x$body_diagnostics) {
      cat(
        '  ',
        diagnostic$key,
        ': ',
        diagnostic$reference,
        ' ',
        diagnostic$source_location,
        '\n',
        sep = ''
      )
    }
  }
  if (length(x$diagnostics)) {
    cat('\nDiagnostics\n')
    for (diagnostic in x$diagnostics) {
      cat(
        '  [',
        diagnostic$classification %or% 'review_required',
        '] ',
        diagnostic$service,
        ': ',
        diagnostic$key,
        ' - ',
        diagnostic$reason,
        '\n',
        sep = ''
      )
      if (!is.null(diagnostic$source_location)) {
        cat(
          '    ',
          diagnostic$source,
          ' ',
          diagnostic$source_location,
          '\n',
          sep = ''
        )
        cat('    ', diagnostic$guidance, '\n', sep = '')
      }
    }
  }
  protected <- Filter(
    function(file) file$action %in% c('protected', 'retained'),
    x$files
  )
  if (length(protected)) {
    cat('\nProtected or retained files\n')
    print(protected)
  }
  invisible(x)
}

# Fixed expectations are supplied by the client, independently of wrapper parsing.
#' Check a fixed request and successful result
#'
#' Call a wrapper and require exact equality with independently supplied captured
#' request and result expectations.
#'
#' @param call Zero-argument function that calls the wrapper.
#' @param expected Independent fixed expected request records.
#' @param capture Zero-argument function returning captured requests.
#' @param result Expected successful result.
#' @return Invisibly TRUE on success; raises an error on a request/result mismatch or a failing call.
#' @details The call executes first; errors propagate. Both the captured request
#'   and final result use identical() semantics, including types and classes.
#'   Supply a recorder or mock so an offline check does not contact a service.
#' @seealso [Step-by-step guide](https://seanthimons.github.io/specmill/articles/testing.html).
#' @examples
#' captured <- NULL
#' call <- function() {
#'   captured <<- list(method = 'GET', path = '/items')
#'   list(count = 0L)
#' }
#' check_requests(call, list(method = 'GET', path = '/items'),
#'   function() captured, list(count = 0L))
#' @export
check_requests <- function(call, expected, capture, result) {
  actual <- call()
  stopifnot(identical(capture(), expected), identical(actual, result))
  invisible(TRUE)
}

# Wrappers name the OAuth credential and its required scopes; endpoints live
# once in AUTH_OAUTH.
oauth_wrapper_auth <- function(auth) {
  lapply(auth, function(requirement) {
    lapply(requirement, function(scheme) {
      scheme$flow <- NULL
      scheme
    })
  })
}

# Generated OAuth settings per reviewed credential: endpoints from the schema,
# every scope an operation requires plus reviewed extras, and the origins of
# the servers its operations call (tokens are sent nowhere else).
oauth_settings <- function(authentication, operations) {
  credentials <- names(Filter(is.list, authentication))
  settings <- lapply(credentials, function(credential) {
    oauth <- authentication[[credential]]$oauth
    uses <- list()
    origins <- character()
    for (op in operations) {
      used <- FALSE
      for (requirement in op$auth) {
        for (scheme in requirement) {
          if (
            identical(scheme$type, 'oauth2_code') &&
              identical(scheme$scheme, credential)
          ) {
            uses[[length(uses) + 1L]] <- scheme
            used <- TRUE
          }
        }
      }
      url <- op$server$url
      if (used && is.character(url) && length(url) == 1L) {
        origins <- c(origins, sub('^(https?://[^/]+).*$', '\\1', url))
      }
    }
    endpoint <- function(name) {
      urls <- unique(unlist(lapply(uses, function(x) x$flow[[name]])))
      if (length(urls) > 1L) {
        stop('Operations disagree on the OAuth ', name, ' for ', credential)
      }
      if (!length(urls) && length(uses) && is.null(oauth$discovery)) {
        stop(
          'OAuth credential ',
          credential,
          ' needs a schema ',
          name,
          ' or a discovery function'
        )
      }
      if (length(urls)) urls else NULL
    }
    scopes <- unlist(c(
      lapply(uses, function(x) unlist(x$scopes)),
      oauth$scopes
    ))
    list(
      client_id = oauth$client_id,
      redirect_uri = oauth$redirect_uri %or% 'http://localhost:1410/',
      auth_url = endpoint('auth_url'),
      token_url = endpoint('token_url'),
      scopes = sort(unique(as.character(scopes)), method = 'radix'),
      discovery = oauth$discovery,
      origins = sort(unique(origins), method = 'radix')
    )
  })
  stats::setNames(settings, credentials)
}
