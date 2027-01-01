# Client-owned HTTP runtime from specmill.
api_request <- function(
  method,
  path,
  path_params,
  query,
  body,
  headers = base::list(),
  query_serialization = base::list(),
  body_media = 'application/json',
  auth = NULL,
  batch = base::list(),
  parameter_serialization = base::list(),
  cookies = base::list(),
  body_encoding = base::list(),
  form_schema = NULL,
  server = base::list(url = BASE_URL),
  server_resolver = NULL,
  request_controls = base::list(),
  response_policy = base::getOption(base::paste0(
    base::tolower(base::sub('_DRY_RUN$', '', DRY_RUN_ENV)),
    '.response_policy'
  )),
  .prepare = FALSE,
  .async = FALSE
) {
  # Call-level failures (credentials, server, options) are not per-item failures; api_request_each() never drops them.
  call_error <- function(...) {
    base::stop(base::errorCondition(
      base::paste0(...),
      class = 'specmill_call_error',
      call = NULL
    ))
  }
  if (
    base::is.character(response_policy) &&
      base::length(response_policy) == 1L &&
      !base::is.na(response_policy)
  ) {
    policy_name <- response_policy
    response_policy <- base::get0(
      policy_name,
      envir = base::parent.env(base::environment()),
      mode = 'function',
      inherits = FALSE
    )
    if (base::is.null(response_policy)) {
      call_error('Missing client response policy: ', policy_name)
    }
  }
  if (!base::is.null(response_policy) && !base::is.function(response_policy)) {
    call_error(
      'response_policy must be NULL, a function, or a client function name'
    )
  }
  # Policy attribution: an array body's items, else a sole path value, else a sole URL query value.
  inputs <- base::Filter(base::Negate(base::is.null), path_params)
  if (!base::length(inputs)) {
    inputs <- base::Filter(base::Negate(base::is.null), query)
  }
  policy_query <- if (
    base::length(body) &&
      !base::is.raw(body) &&
      (base::is.atomic(body) ||
        (base::is.list(body) && base::is.null(base::names(body))))
  ) {
    body
  } else if (base::length(inputs) == 1L) {
    inputs[[1L]]
  }
  # Runtime options use the same package prefix as the dry-run environment flag.
  option_prefix <- base::tolower(base::sub('_DRY_RUN$', '', DRY_RUN_ENV))
  controls <- base::getOption(
    base::paste0(option_prefix, '.request'),
    base::list()
  )
  verbose <- base::getOption(base::paste0(option_prefix, '.run_verbose'), FALSE)
  dry <- base::getOption(
    base::paste0(option_prefix, '.dry_run'),
    base::tolower(base::Sys.getenv(DRY_RUN_ENV)) %in%
      base::c('true', '1', 'yes')
  )
  for (flag in base::list(verbose = verbose, dry_run = dry)) {
    if (
      !base::is.logical(flag) || base::length(flag) != 1L || base::is.na(flag)
    ) {
      call_error('run_verbose and dry_run options must be TRUE or FALSE')
    }
  }
  if (
    !base::is.list(controls) ||
      (base::length(controls) &&
        (base::is.null(base::names(controls)) ||
          base::anyNA(base::names(controls)) ||
          base::anyDuplicated(base::names(controls)))) ||
      base::length(base::setdiff(
        base::names(controls),
        base::c(
          'base_url',
          'timeout',
          'max_retries',
          'retry_writes',
          'retry_policy',
          'preserve_errors',
          'throttle',
          'error_hint',
          'async'
        )
      ))
  ) {
    call_error(
      'Request controls must be a named list of base_url, timeout, max_retries, retry_writes, retry_policy, preserve_errors, throttle, error_hint, async'
    )
  }
  if (
    !base::is.null(controls$async) &&
      (!base::is.logical(controls$async) ||
        base::length(controls$async) != 1L ||
        base::is.na(controls$async))
  ) {
    call_error('async must be TRUE or FALSE')
  }
  for (name in base::c(
    'timeout',
    'max_retries',
    'retry_writes',
    'retry_policy',
    'preserve_errors',
    'throttle',
    'error_hint'
  )) {
    if (base::is.null(controls[[name]])) {
      controls[[name]] <- request_controls[[name]]
    }
  }
  timeout <- controls$timeout
  if (base::is.null(timeout)) {
    timeout <- 30
  }
  retries <- controls$max_retries
  if (base::is.null(retries)) {
    retries <- 0
  }
  writes <- controls$retry_writes
  if (base::is.null(writes)) {
    writes <- FALSE
  }
  if (
    !base::is.numeric(timeout) ||
      base::length(timeout) != 1L ||
      base::is.na(timeout) ||
      timeout <= 0
  ) {
    call_error(
      'timeout must be a positive number of seconds, or Inf for no limit'
    )
  }
  if (
    !base::is.numeric(retries) ||
      base::length(retries) != 1L ||
      !base::is.finite(retries) ||
      retries < 0 ||
      retries != base::trunc(retries) ||
      retries >= base::.Machine$integer.max
  ) {
    call_error(
      'max_retries must be a nonnegative integer below .Machine$integer.max'
    )
  }
  if (
    !base::is.logical(writes) ||
      base::length(writes) != 1L ||
      base::is.na(writes)
  ) {
    call_error('retry_writes must be TRUE or FALSE')
  }
  throttle <- controls$throttle
  if (!base::is.null(throttle)) {
    if (
      !base::is.list(throttle) ||
        base::is.null(base::names(throttle)) ||
        base::anyNA(base::names(throttle)) ||
        base::anyDuplicated(base::names(throttle)) ||
        base::length(base::setdiff(
          base::names(throttle),
          base::c('capacity', 'fill_time_s', 'realm')
        ))
    ) {
      call_error(
        'throttle must be a named list of capacity, fill_time_s and optional realm'
      )
    }
    for (field in base::c('capacity', 'fill_time_s')) {
      value <- throttle[[field]]
      if (
        !base::is.numeric(value) ||
          base::length(value) != 1L ||
          !base::is.finite(value) ||
          value <= 0 ||
          (field == 'capacity' && value != base::trunc(value))
      ) {
        call_error(
          'throttle.',
          field,
          ' must be one positive finite ',
          if (field == 'capacity') 'integer' else 'number'
        )
      }
    }
    if (
      !base::is.null(throttle$realm) &&
        (!base::is.character(throttle$realm) ||
          base::length(throttle$realm) != 1L ||
          base::is.na(throttle$realm) ||
          !base::nzchar(throttle$realm))
    ) {
      call_error('throttle.realm must be one nonempty string')
    }
  }
  preserve_errors <- controls$preserve_errors
  if (base::is.null(preserve_errors)) {
    preserve_errors <- FALSE
  }
  if (
    !base::is.logical(preserve_errors) ||
      base::length(preserve_errors) != 1L ||
      base::is.na(preserve_errors)
  ) {
    call_error('preserve_errors must be TRUE or FALSE')
  }
  # Client text appended to 5xx and transport failure messages.
  error_hint <- controls$error_hint
  if (
    !base::is.null(error_hint) &&
      (!base::is.character(error_hint) ||
        base::length(error_hint) != 1L ||
        base::is.na(error_hint) ||
        !base::nzchar(error_hint))
  ) {
    call_error('error_hint must be one nonempty string')
  }
  hint <- if (base::is.null(error_hint)) '' else base::paste0(' ', error_hint)
  retry_policy <- controls$retry_policy
  if (
    base::is.character(retry_policy) &&
      base::length(retry_policy) == 1L &&
      !base::is.na(retry_policy) &&
      base::identical(base::make.names(retry_policy), retry_policy)
  ) {
    retry_policy <- base::get0(
      retry_policy,
      envir = base::parent.env(base::environment()),
      mode = 'function',
      inherits = FALSE
    )
    if (base::is.null(retry_policy)) call_error('Missing client retry policy')
  }
  if (!base::is.null(retry_policy) && !base::is.function(retry_policy)) {
    call_error(
      'retry_policy must be NULL, a function, or a client function name'
    )
  }
  is_transient <- if (base::is.null(retry_policy)) {
    function(response) {
      httr2::resp_status(response) %in%
        base::c(408L, 429L, 500L, 502L, 503L, 504L)
    }
  } else {
    function(response) {
      transient <- base::tryCatch(retry_policy(response), error = function(e) {
        base::stop('Client retry policy failed', call. = FALSE)
      })
      if (
        !base::is.logical(transient) ||
          base::length(transient) != 1L ||
          base::is.na(transient)
      ) {
        base::stop(
          'Client retry policy must return TRUE or FALSE',
          call. = FALSE
        )
      }
      transient
    }
  }
  base_url_override <- NULL # Initialization override
  base_url <- controls$base_url
  if (base::is.null(base_url) && !base::is.null(server_resolver)) {
    # Client-owned resolver: function(key, server) returning an absolute base URL.
    resolver <- base::get0(
      server_resolver$name,
      envir = base::parent.env(base::environment()),
      mode = 'function',
      inherits = FALSE
    )
    if (base::is.null(resolver)) {
      call_error('Missing client server resolver: ', server_resolver$name)
    }
    base_url <- resolver(server_resolver$key, server)
    if (base::is.null(base_url)) {
      call_error('Server resolver must return a base URL')
    }
    # Relative schema servers are '' or /-rooted: '' keeps the resolver URL, a path replaces its path.
    if (
      base::is.character(base_url) &&
        base::length(base_url) == 1L &&
        !base::is.na(base_url) &&
        !base::is.null(server_resolver$relative) &&
        base::nzchar(server_resolver$relative)
    ) {
      base_url <- base::paste0(
        base::sub('^(https?://[^/]+).*$', '\\1', base_url),
        server_resolver$relative
      )
    }
  }
  if (base::is.null(base_url)) {
    base_url <- base_url_override
  }
  if (base::is.null(base_url)) {
    if (!base::is.null(server$diagnostic)) {
      call_error('Server selection: ', server$diagnostic)
    }
    base_url <- server$url
  }
  valid_url <- base::is.character(base_url) &&
    base::length(base_url) == 1L &&
    !base::is.na(base_url) &&
    base::grepl(
      '^https?://([A-Za-z0-9.-]+|\\[[0-9A-Fa-f:]+\\])(:[0-9]+)?(/[^?#]*)?$',
      base_url
    ) &&
    !base::grepl('[[:space:]{}\\\\]', base_url) &&
    !base::grepl('%(?![0-9A-Fa-f]{2})', base_url, perl = TRUE)
  if (valid_url) {
    valid_url <- !base::is.null(base::tryCatch(
      curl::curl_parse_url(base_url),
      error = function(e) NULL
    )) &&
      !base::grepl(':0$', base::sub('^https?://([^/]+).*$', '\\1', base_url))
  }
  if (!valid_url) {
    call_error(
      'base_url must be absolute HTTP(S) without credentials, query, fragment, or unresolved variables'
    )
  }
  # as.character() writes whole doubles such as 3e9 as '3e+09'; send exact digits.
  wire_text <- function(x) {
    if (
      base::is.numeric(x) &&
        base::length(x) == 1L &&
        base::is.finite(x) &&
        x == base::trunc(x)
    ) {
      base::sprintf('%.0f', x + 0)
    } else {
      base::as.character(x)
    }
  }
  encode_parameter <- function(value, p) {
    if (base::is.null(value)) {
      if (base::isTRUE(p$required)) {
        base::stop('Required parameter: ', p$name)
      }
      base::return(base::character())
    }
    # A union of scalar types encodes like any scalar.
    type <- if (base::length(p$schema$type) == 1L) p$schema$type else 'scalar'
    style <- p$style
    explode <- base::isTRUE(p$explode)
    scalar <- function(x, schema) {
      valid <- !base::is.object(x) &&
        base::is.null(base::dim(x)) &&
        base::is.null(base::names(x)) &&
        base::length(x) == 1L &&
        !base::anyNA(x) &&
        (base::is.character(x) ||
          base::is.logical(x) ||
          (base::is.numeric(x) && base::is.finite(x)))
      if (valid && !base::is.null(schema$type)) {
        valid <- base::any(base::vapply(
          schema$type,
          function(type) {
            base::switch(
              type,
              string = base::is.character(x),
              boolean = base::is.logical(x),
              number = base::is.numeric(x),
              integer = base::is.numeric(x) && x == base::trunc(x),
              FALSE
            )
          },
          base::logical(1)
        ))
      }
      if (!valid) {
        base::stop(
          'Parameter must contain finite, non-null scalars of its declared type: ',
          p$name
        )
      }
      if (base::is.logical(x)) {
        if (x) 'true' else 'false'
      } else {
        wire_text(x)
      }
    }
    if (base::is.object(value) || !base::is.null(base::dim(value))) {
      base::stop('Parameter must be a plain vector or list: ', p$name)
    }
    keys <- base::names(value)
    if (base::identical(type, 'object')) {
      if (
        !base::is.list(value) ||
          (base::length(value) && base::is.null(keys)) ||
          base::anyNA(keys) ||
          base::anyDuplicated(keys) ||
          base::any(!base::nzchar(keys))
      ) {
        base::stop('Object parameter must be a uniquely named list: ', p$name)
      }
      if (!base::all(base::unlist(p$schema$required) %in% keys)) {
        base::stop('Missing required parameter fields: ', p$name)
      }
      if (
        base::isFALSE(p$schema$additionalProperties) &&
          base::length(base::setdiff(keys, base::names(p$schema$properties)))
      ) {
        base::stop('Unknown parameter fields: ', p$name)
      }
      values <- base::vapply(
        base::seq_along(value),
        function(i) {
          child <- p$schema$properties[[keys[[i]]]]
          if (
            base::is.null(child) && base::is.list(p$schema$additionalProperties)
          ) {
            child <- p$schema$additionalProperties
          }
          scalar(value[[i]], child)
        },
        base::character(1)
      )
    } else if (base::identical(type, 'array')) {
      if (
        !base::is.null(keys) ||
          !(base::is.atomic(value) || base::is.list(value))
      ) {
        base::stop(
          'Array parameter must be an unnamed vector or list: ',
          p$name
        )
      }
      if (
        (!base::is.null(p$schema$minItems) &&
          base::length(value) < p$schema$minItems) ||
          (!base::is.null(p$schema$maxItems) &&
            base::length(value) > p$schema$maxItems)
      ) {
        base::stop('Invalid parameter array length: ', p$name)
      }
      values <- base::vapply(
        value,
        scalar,
        base::character(1),
        schema = p$schema$items
      )
    } else {
      values <- scalar(value, p$schema)
    }
    # URI templates do not define a distinct representation for an empty list/map.
    if (type %in% base::c('array', 'object') && !base::length(values)) {
      base::stop(
        'Empty parameter containers cannot be encoded unambiguously: ',
        p$name
      )
    }
    if (p$location == 'header') {
      if (base::any(base::grepl('[\r\n]', base::c(keys, values)))) {
        base::stop('Newlines are forbidden in header parameters')
      }
      separator <- if (base::is.null(p$collection_format)) {
        ','
      } else {
        base::switch(
          p$collection_format,
          ssv = ' ',
          tsv = '\t',
          pipes = '|',
          ','
        )
      }
      if (
        type %in%
          base::c('array', 'object') &&
          (base::any(base::grepl(
            separator,
            base::c(keys, values),
            fixed = TRUE
          )) ||
            (type == 'object' &&
              explode &&
              base::any(base::grepl('=', base::c(keys, values), fixed = TRUE))))
      ) {
        base::stop('Header parameter values contain serialization delimiters')
      }
      encode <- base::identity
    } else {
      separator <- if (base::identical(p$collection_format, 'tsv')) {
        '\t'
      } else if (
        style == 'spaceDelimited' || base::identical(p$collection_format, 'ssv')
      ) {
        ' '
      } else {
        NULL
      }
      if (
        !explode &&
          !base::is.null(separator) &&
          base::any(base::grepl(separator, base::c(keys, values), fixed = TRUE))
      ) {
        base::stop('Parameter values contain an ambiguous whitespace delimiter')
      }
      encode <- function(x) {
        utils::URLencode(base::enc2utf8(x), reserved = TRUE, repeated = TRUE)
      }
    }
    values <- base::vapply(
      values,
      encode,
      base::character(1),
      USE.NAMES = FALSE
    )
    keys <- base::vapply(keys, encode, base::character(1), USE.NAMES = FALSE)
    name <- encode(p$name)
    delimiter <- if (!base::is.null(p$collection_format)) {
      base::switch(
        p$collection_format,
        csv = ',',
        ssv = '%20',
        tsv = '%09',
        pipes = '|',
        multi = ','
      )
    } else {
      base::switch(style, spaceDelimited = '%20', pipeDelimited = '|', ',')
    }
    if (p$location == 'header') {
      delimiter <- if (!base::is.null(p$collection_format)) {
        base::switch(
          p$collection_format,
          ssv = ' ',
          tsv = '\t',
          pipes = '|',
          ','
        )
      } else {
        ','
      }
    }
    flat <- if (base::identical(type, 'object')) {
      base::as.vector(base::rbind(keys, values))
    } else {
      values
    }
    if (p$location %in% base::c('query', 'cookie')) {
      if (style == 'brackets') {
        base::return(base::paste0(name, '%5B%5D=', values))
      }
      if (style == 'deepObject') {
        base::return(base::paste0(name, '[', keys, ']=', values))
      }
      if (explode && base::identical(type, 'object')) {
        base::return(base::paste0(keys, '=', values))
      }
      if (explode && base::identical(type, 'array')) {
        base::return(base::paste0(name, '=', values))
      }
      base::return(base::paste0(
        name,
        '=',
        base::paste(flat, collapse = delimiter)
      ))
    }
    if (style == 'matrix') {
      if (explode && base::identical(type, 'object')) {
        base::return(base::paste0(
          ';',
          base::paste0(keys, '=', values, collapse = ';')
        ))
      }
      if (explode && base::identical(type, 'array')) {
        base::return(base::paste0(
          ';',
          base::paste0(name, '=', values, collapse = ';')
        ))
      }
      base::return(base::paste0(
        ';',
        name,
        if (base::length(flat) == 1L && flat == '') {
          ''
        } else {
          base::paste0('=', base::paste(flat, collapse = ','))
        }
      ))
    }
    if (base::identical(type, 'object') && explode) {
      flat <- base::paste0(keys, '=', values)
    }
    if (style == 'label' && explode) {
      # Escape literal dots before adding label separators.
      flat <- base::gsub('.', '%2E', flat, fixed = TRUE)
      delimiter <- '.'
    }
    base::paste0(
      if (style == 'label') '.' else '',
      base::paste(flat, collapse = delimiter)
    )
  }
  encoded_query <- base::list()
  encoded_cookies <- base::list()
  for (p in parameter_serialization) {
    values <- base::switch(
      p$location,
      path = path_params,
      query = query,
      header = headers,
      cookie = cookies
    )
    encoded <- encode_parameter(values[[p$name]], p)
    if (p$location == 'path') {
      path <- base::gsub(
        base::paste0('{', p$name, '}'),
        encoded,
        path,
        fixed = TRUE
      )
      path_params[p$name] <- NULL
    } else if (p$location == 'query') {
      encoded_query[[base::length(encoded_query) + 1L]] <- encoded
      query[p$name] <- NULL
    } else if (p$location == 'header') {
      headers[p$name] <- if (base::length(encoded)) {
        base::list(encoded)
      } else {
        base::list(NULL)
      }
    } else {
      encoded_cookies[[base::length(encoded_cookies) + 1L]] <- encoded
    }
  }
  for (limit in batch) {
    if (
      !base::is.numeric(limit) ||
        base::length(limit) != 1L ||
        base::is.na(limit) ||
        !base::is.finite(limit) ||
        limit < 1 ||
        limit != base::floor(limit)
    ) {
      base::stop('Batch limits must be positive integers')
    }
  }
  if (!base::is.null(batch$max_items) && !base::is.null(body)) {
    # Split oversized input with the selected client-owned batching companion, or:
    # lapply(split(items, ceiling(seq_along(items) / size)), fn, ...)
    if (!base::is.list(body) || !base::is.null(base::names(body))) {
      base::stop('Batch body must be an unnamed list of items')
    }
    if (base::length(body) > batch$max_items) {
      base::stop(
        'Batch exceeds max_items (',
        batch$max_items,
        '); split the input into smaller requests'
      )
    }
  }
  for (name in base::names(path_params)) {
    value <- base::enc2utf8(wire_text(path_params[[name]]))
    encoded <- utils::URLencode(value, reserved = TRUE, repeated = TRUE)
    path <- base::gsub(
      base::paste0('{', name, '}'),
      encoded,
      path,
      fixed = TRUE
    )
  }
  request <- httr2::request(base_url)
  request <- httr2::req_method(request, method)
  query <- base::Filter(base::Negate(base::is.null), query)
  for (name in base::names(query)) {
    serialization <- query_serialization[[name]]
    if (base::is.null(serialization)) {
      serialization <- 'error'
    }
    if (name %in% base::names(query_serialization)) {
      if (!serialization %in% base::c('comma', 'explode')) {
        base::stop('Unsupported query array serialization')
      }
      if (!base::is.character(query[[name]]) || base::anyNA(query[[name]])) {
        base::stop(
          'Query array must be a character vector without missing values'
        )
      }
      encoded_query[[base::length(encoded_query) + 1L]] <- encode_parameter(
        query[[name]],
        base::list(
          name = name,
          location = 'query',
          schema = base::list(
            type = 'array',
            items = base::list(type = 'string')
          ),
          style = 'form',
          explode = serialization == 'explode'
        )
      )
    } else {
      request <- base::do.call(
        httr2::req_url_query,
        base::c(base::list(request, .multi = serialization), query[name])
      )
    }
  }
  headers <- base::Filter(base::Negate(base::is.null), headers)
  if (base::length(headers)) {
    request <- base::do.call(
      httr2::req_headers,
      base::c(base::list(request), headers)
    )
  }
  suffix <- if (base::grepl('?', request$url, fixed = TRUE)) {
    base::sub('^[^?]*', '', request$url)
  } else {
    ''
  }
  request <- httr2::req_url(
    request,
    base::paste0(
      base::sub('/+$', '', base_url),
      '/',
      base::sub('^/+', '', path),
      suffix
    )
  )
  encoded_query <- base::unlist(encoded_query, use.names = FALSE)
  encoded_cookies <- base::unlist(encoded_cookies, use.names = FALSE)
  if (base::length(encoded_cookies)) {
    prior <- request$headers[['Cookie']]
    request <- httr2::req_headers(
      request,
      Cookie = base::paste(base::c(prior, encoded_cookies), collapse = '; ')
    )
  }
  if (
    !base::is.null(body) &&
      body_media %in%
        base::c('application/x-www-form-urlencoded', 'multipart/form-data')
  ) {
    if (
      !base::is.list(body) ||
        (base::length(body) && base::is.null(base::names(body)))
    ) {
      base::stop('Form body must be a named list')
    }
    parts <- base::list()
    pairs <- base::character()
    for (name in base::names(body)) {
      field <- form_schema$properties[[name]]
      if (
        base::is.null(field) && base::is.list(form_schema$additionalProperties)
      ) {
        field <- form_schema$additionalProperties
      }
      free <- base::is.null(field) &&
        base::isTRUE(form_schema$additionalProperties)
      if (base::is.null(field$type) && !free) {
        base::stop('Form field needs a declared schema: ', name)
      }
      value <- body[[name]]
      if (
        free &&
          (base::is.object(value) ||
            !base::is.null(base::dim(value)) ||
            !base::is.null(base::names(value)) ||
            base::length(value) != 1L ||
            base::anyNA(value) ||
            !base::typeof(value) %in%
              base::c('character', 'logical', 'integer', 'double') ||
            (base::is.numeric(value) && !base::is.finite(value)))
      ) {
        base::stop(
          'Free-form form fields must be finite scalar strings, numbers or booleans: ',
          name
        )
      }
      if (base::is.null(value)) {
        base::stop('Null form fields cannot be encoded')
      }
      enc <- body_encoding[[name]]
      if (base::is.null(enc)) {
        enc <- base::list()
      }
      if (body_media == 'application/x-www-form-urlencoded') {
        style <- enc$style
        if (base::is.null(style)) {
          style <- 'form'
        }
        explode <- enc$explode
        if (base::is.null(explode)) {
          explode <- style == 'form'
        }
        if (!base::is.null(enc$collection_format)) {
          explode <- enc$collection_format == 'multi'
        }
        pairs <- base::c(
          pairs,
          encode_parameter(
            value,
            base::list(
              name = name,
              location = 'query',
              schema = field,
              style = style,
              explode = explode,
              collection_format = enc$collection_format
            )
          )
        )
      } else {
        array <- base::identical(field$type, 'array')
        values <- if (array) value else base::list(value)
        if (!base::length(values)) {
          base::stop('Empty multipart arrays cannot be encoded unambiguously')
        }
        item <- if (array) field$items else field
        content_type <- enc$contentType
        if (base::is.null(content_type)) {
          content_type <- if (base::identical(item$format, 'binary')) {
            'application/octet-stream'
          } else if (base::identical(item$type, 'object')) {
            'application/json'
          } else {
            'text/plain'
          }
        }
        scalar <- function(x) {
          if (base::is.logical(x)) {
            if (x) 'true' else 'false'
          } else {
            wire_text(x)
          }
        }
        if (
          array &&
            !base::is.null(enc$collection_format) &&
            enc$collection_format != 'multi'
        ) {
          delimiter <- base::switch(
            enc$collection_format,
            csv = ',',
            ssv = ' ',
            tsv = '\t',
            pipes = '|'
          )
          tokens <- base::vapply(values, scalar, base::character(1))
          if (base::any(base::grepl(delimiter, tokens, fixed = TRUE))) {
            base::stop('Multipart values contain a serialization delimiter')
          }
          values <- base::list(base::paste(tokens, collapse = delimiter))
        }
        for (part in values) {
          if (base::identical(item$format, 'binary')) {
            if (base::inherits(part, 'form_file')) {
              part$type <- content_type
            } else if (base::is.raw(part)) {
              part <- curl::form_data(part, type = content_type)
            } else {
              base::stop('Binary form fields require raw or curl::form_file()')
            }
          } else if (content_type == 'application/json') {
            part <- curl::form_data(
              base::as.character(jsonlite::toJSON(
                part,
                auto_unbox = TRUE,
                null = 'null',
                digits = 22
              )),
              type = content_type
            )
          } else {
            part <- curl::form_data(scalar(part), type = content_type)
          }
          parts <- base::c(parts, stats::setNames(base::list(part), name))
        }
      }
    }
    if (body_media == 'application/x-www-form-urlencoded') {
      request <- httr2::req_body_raw(
        request,
        base::paste(pairs, collapse = '&'),
        type = body_media
      )
    } else {
      request <- base::do.call(
        httr2::req_body_multipart,
        base::c(base::list(request), parts)
      )
    }
  } else if (!base::is.null(body)) {
    if (base::identical(body_media, 'text/plain')) {
      if (
        !base::is.character(body) ||
          base::is.object(body) ||
          !base::is.null(base::dim(body)) ||
          !base::is.null(base::names(body)) ||
          base::length(body) != 1L ||
          base::anyNA(body)
      ) {
        base::stop(
          'Plain-text body must be one nonmissing character string',
          call. = FALSE
        )
      }
      body <- base::charToRaw(base::enc2utf8(body))
    }
    if (!base::is.null(batch$max_bytes)) {
      bytes <- if (base::identical(body_media, 'application/json')) {
        base::charToRaw(base::enc2utf8(base::as.character(jsonlite::toJSON(
          body,
          auto_unbox = TRUE,
          null = 'null',
          digits = 22
        ))))
      } else {
        body
      }
      if (!base::is.raw(bytes)) {
        base::stop('Binary body must be a raw vector')
      }
      if (base::length(bytes) > batch$max_bytes) {
        base::stop('Batch exceeds max_bytes (', batch$max_bytes, ')')
      }
      request <- httr2::req_body_raw(request, bytes, type = body_media)
    } else if (base::identical(body_media, 'text/plain')) {
      request <- httr2::req_body_raw(request, body, type = body_media)
    } else if (base::identical(body_media, 'application/octet-stream')) {
      if (!base::is.raw(body)) {
        base::stop('Binary body must be a raw vector')
      }
      request <- httr2::req_body_raw(request, body, type = body_media)
    } else if (base::identical(body_media, 'application/json')) {
      request <- httr2::req_body_json(
        request,
        body,
        auto_unbox = TRUE,
        null = 'null'
      )
    } else {
      base::stop('Unsupported request body media type')
    }
  }
  if (!base::is.null(auth)) {
    authenticate <- base::get0(
      'api_auth',
      envir = base::environment(),
      mode = 'function',
      inherits = TRUE
    )
    if (base::is.null(authenticate)) {
      call_error('Authentication scaffolding is missing')
    }
    request <- authenticate(request, auth)
  }
  if (base::length(encoded_cookies)) {
    request <- httr2::req_headers(request, .redact = 'Cookie')
  }
  # Append encoded tokens last: query authentication must not decode/re-encode them.
  if (base::length(encoded_query)) {
    request <- httr2::req_url(
      request,
      base::paste0(
        request$url,
        if (base::grepl('?', request$url, fixed = TRUE)) '&' else '?',
        base::paste(encoded_query, collapse = '&')
      )
    )
  }
  if (base::is.finite(timeout)) {
    request <- httr2::req_timeout(request, timeout)
  }
  if (
    retries > 0 &&
      (base::toupper(method) %in%
        base::c('GET', 'HEAD', 'OPTIONS', 'PUT', 'DELETE') ||
        writes)
  ) {
    request <- httr2::req_retry(
      request,
      max_tries = retries + 1,
      is_transient = is_transient
    )
  }
  if (!base::is.null(throttle)) {
    request <- httr2::req_throttle(
      request,
      capacity = throttle$capacity,
      fill_time_s = throttle$fill_time_s,
      realm = throttle$realm
    )
  }
  if (verbose) {
    base::message(
      base::toupper(method),
      if (dry) ' request (dry run)' else ' request'
    )
  }
  if (dry) {
    base::return(request)
  }
  request <- httr2::req_error(request, is_error = function(response) FALSE)
  complete <- function(response) {
    if (base::inherits(response, 'httr2_failure')) {
      if (preserve_errors) {
        base::stop(response)
      }
      if (
        base::is.finite(timeout) &&
          base::inherits(response$parent, 'curl_error_operation_timedout')
      ) {
        base::stop(
          'HTTP request failed before a response was received: timeout of ',
          timeout,
          ' s reached (raise request_controls.timeout, or use Inf for no limit)',
          hint,
          call. = FALSE
        )
      }
      # timeout = Inf lifts the response limit only; curl keeps its own connect timeout.
      if (base::inherits(response$parent, 'curl_error_operation_timedout')) {
        base::stop(
          'HTTP request failed before a response was received: the connection was not established within curl\'s connect timeout, which timeout = Inf does not lift',
          hint,
          call. = FALSE
        )
      }
      base::stop(
        'HTTP request failed before a response was received (connection, TLS, or timeout failure)',
        hint,
        call. = FALSE
      )
    }
    if (base::inherits(response, 'error')) {
      base::stop(response)
    }
    if (verbose) {
      base::message('HTTP ', httr2::resp_status(response))
    }
    api_request_decode(
      response,
      method,
      response_policy,
      policy_query,
      preserve_errors,
      error_hint = error_hint
    )
  }
  if (base::isTRUE(.prepare)) {
    if (retries > 0) {
      call_error('Parallel batches require max_retries = 0')
    }
    if (base::is.null(throttle)) {
      call_error('Parallel batches require request_controls.throttle')
    }
    base::return(base::structure(
      base::list(request = request, complete = complete),
      class = 'specmill_pending_request'
    ))
  }
  # Session opt-in for operations reviewed as async: return a promise of the decoded result.
  # httr2 applies neither the throttle nor retries to promise requests.
  if (base::isTRUE(.async) && base::isTRUE(controls$async)) {
    if (!base::requireNamespace('promises', quietly = TRUE)) {
      call_error('The async request option requires the promises package')
    }
    if (!base::is.null(throttle) || retries > 0) {
      api_request_async_notice()
    }
    base::return(promises::then(
      httr2::req_perform_promise(request),
      complete,
      complete
    ))
  }
  # Only transport failures are rewritten; mock, replay and other errors pass through unchanged.
  complete(base::tryCatch(
    httr2::req_perform(request),
    httr2_failure = base::identity
  ))
}

# Decode an already-received response without performing transport or changing hook execution.
api_request_decode <- function(
  response,
  method = 'GET',
  response_policy = NULL,
  policy_query = NULL,
  preserve_errors = FALSE,
  error_hint = NULL
) {
  if (
    !base::is.logical(preserve_errors) ||
      base::length(preserve_errors) != 1L ||
      base::is.na(preserve_errors)
  ) {
    base::stop(base::errorCondition(
      'preserve_errors must be TRUE or FALSE',
      class = 'specmill_call_error',
      call = NULL
    ))
  }
  status <- httr2::resp_status(response)
  media <- httr2::resp_header(response, 'content-type')
  if (base::is.null(media)) {
    media <- ''
  }
  media <- base::tolower(base::trimws(base::sub(';.*$', '', media)))
  diagnostic <- base::paste0(
    'HTTP ',
    status,
    if (base::nzchar(media)) base::paste0(' ', media) else ''
  )
  # Captures the final response. Policy return values, including NULL, are results.
  decode <- function(format = 'native', check_status = TRUE, col_classes = NA) {
    format <- base::match.arg(format, base::c('native', 'delimited'))
    if (
      !base::is.logical(check_status) ||
        base::length(check_status) != 1L ||
        base::is.na(check_status)
    ) {
      base::stop('check_status must be TRUE or FALSE', call. = FALSE)
    }
    if (check_status && status >= 400L) {
      if (preserve_errors && status != 401L) {
        httr2::resp_check_status(response)
      }
      failure <- base::paste0(diagnostic, ' response')
      # RFC 9457 problem details carry the server's own explanation; other error bodies are not guessed at.
      problem <- if (media == 'application/problem+json') {
        base::tryCatch(
          jsonlite::parse_json(httr2::resp_body_string(response)),
          error = function(e) NULL
        )
      }
      if (base::is.list(problem)) {
        # Server text is untrusted in shape, size and content: one nonempty string, control characters blanked, capped.
        member <- function(value) {
          if (
            base::is.character(value) &&
              base::length(value) == 1L &&
              !base::is.na(value) &&
              base::nzchar(value)
          ) {
            base::substr(base::gsub('[[:cntrl:]]+', ' ', value), 1L, 500L)
          }
        }
        explanation <- base::unique(base::c(
          member(problem[['title']]),
          member(problem[['detail']])
        ))
        request_id <- member(problem[['request_id']])
        if (base::is.null(request_id)) {
          request_id <- member(httr2::resp_header(response, 'x-request-id'))
        }
        failure <- base::paste0(
          failure,
          if (base::length(explanation)) {
            base::paste0(': ', base::paste(explanation, collapse = ': '))
          },
          if (!base::is.null(request_id)) {
            base::paste0(' (request id ', request_id, ')')
          }
        )
      }
      # A rejected credential applies to every item of a batch, so it stops the call rather than being dropped per item.
      base::stop(
        if (status == 401L) {
          base::errorCondition(
            failure,
            class = 'specmill_call_error',
            call = NULL
          )
        } else {
          base::simpleError(base::paste0(
            failure,
            if (status >= 500L && !base::is.null(error_hint)) {
              base::paste0(' ', error_hint)
            }
          ))
        }
      )
    }
    delimited <- format == 'delimited' &&
      media %in%
        base::c(
          'text/csv',
          'application/csv',
          'text/tab-separated-values',
          'text/tsv'
        )
    if (
      !httr2::resp_has_body(response) ||
        !base::length(httr2::resp_body_raw(response))
    ) {
      base::return(if (delimited) base::data.frame() else NULL)
    }
    if (delimited) {
      text <- httr2::resp_body_string(response)
      separator <- if (
        media %in% base::c('text/tab-separated-values', 'text/tsv')
      ) {
        '\t'
      } else {
        ','
      }
      connection <- base::textConnection(text)
      base::on.exit(base::close(connection), add = TRUE)
      # read.table otherwise infers row names when every row has an extra field.
      counts <- base::withCallingHandlers(
        utils::count.fields(
          connection,
          sep = separator,
          quote = '"',
          comment.char = ''
        ),
        warning = function(w) {
          base::stop(base::conditionMessage(w), call. = FALSE)
        }
      )
      counts <- counts[!base::is.na(counts)]
      if (!base::length(counts)) {
        base::return(base::data.frame())
      }
      if (base::any(counts != counts[[1L]])) {
        base::stop(
          'Malformed delimited response: inconsistent field counts',
          call. = FALSE
        )
      }
      base::return(base::withCallingHandlers(
        utils::read.table(
          text = text,
          header = TRUE,
          sep = separator,
          quote = '"',
          comment.char = '',
          check.names = FALSE,
          stringsAsFactors = FALSE,
          fill = FALSE,
          colClasses = col_classes
        ),
        warning = function(w) {
          base::stop(base::conditionMessage(w), call. = FALSE)
        }
      ))
    }
    if (base::grepl('(/json|\\+json)$', media)) {
      decoded <- base::tryCatch(
        jsonlite::fromJSON(
          httr2::resp_body_string(response),
          simplifyVector = FALSE
        ),
        error = base::identity
      )
      if (base::inherits(decoded, 'error')) {
        base::stop(
          'Cannot decode ',
          diagnostic,
          ' response as JSON',
          call. = FALSE
        )
      }
      base::return(decoded)
    }
    if (base::startsWith(media, 'text/') || media == 'image/svg+xml') {
      base::return(httr2::resp_body_string(response))
    }
    httr2::resp_body_raw(response)
  }
  if (base::is.null(response_policy)) {
    base::return(decode())
  }
  response_policy(
    response,
    base::c(
      base::list(
        method = base::toupper(method),
        status = status,
        media = media
      ),
      if (!base::is.null(policy_query)) base::list(query = policy_query)
    ),
    decode
  )
}

# Select once in service defaults; actual response media chooses the delimiter.
api_request_delimited <- function(response, context, decode) {
  decode(format = 'delimited')
}

# Explicit collection formatting, suitable for an existing post_response hook.
api_request_records <- function(
  result,
  collection = base::character(),
  query = NULL,
  null_to_na = FALSE,
  keyed = FALSE
) {
  if (!base::is.character(collection) || base::anyNA(collection)) {
    base::stop('collection must be a character path')
  }
  for (field in collection) {
    if (!base::is.list(result) || !field %in% base::names(result)) {
      base::stop('Missing collection field: ', field)
    }
    result <- result[[field]]
  }
  records <- if (base::is.null(result) || !base::length(result)) {
    base::list()
  } else if (base::is.data.frame(result)) {
    base::lapply(base::seq_len(base::nrow(result)), function(i) {
      base::as.list(result[i, , drop = FALSE])
    })
  } else if (base::is.list(result)) {
    if (!keyed && !base::is.null(base::names(result))) {
      base::list(result)
    } else {
      result
    }
  } else {
    base::as.list(result)
  }
  if (
    !base::is.null(query) &&
      base::length(query) != 1L &&
      base::length(query) != base::length(records)
  ) {
    base::stop('query must have length one or match records')
  }
  formatted <- base::lapply(base::seq_along(records), function(i) {
    record <- records[[i]]
    if (null_to_na && base::is.list(record)) {
      record[base::vapply(record, base::is.null, base::logical(1))] <- NA
    }
    if (!base::is.null(query) && !base::is.null(record)) {
      base::attr(record, 'query') <- query[
        if (base::length(query) == 1L) 1L else i
      ]
    }
    record
  })
  stats::setNames(formatted, base::names(records))
}

# Selected compatibility table: collapse nested fields, then optionally recover types.
# Supply tibble::as_tibble as as_table only in a client that declares tibble in Imports.
api_request_table <- function(
  records,
  type_convert = TRUE,
  names_to = NULL,
  as_table = base::identity,
  build = NULL
) {
  table <- api_request_build(records, type_convert, names_to, as_table, build)
  # Inside a batched wrapper keep the records: api_request_combine() builds the table once over every request's records, so column types are not guessed per request.
  if (api_request_batch_state$active) {
    base::attr(table, 'api_request_source') <- base::list(
      records = records,
      type_convert = type_convert,
      names_to = names_to,
      as_table = as_table,
      build = build
    )
  }
  table
}

# Set while api_request_each() runs a request; saved and restored so batches can nest.
api_request_batch_state <- base::new.env(parent = base::emptyenv())
api_request_batch_state$active <- FALSE

# The table api_request_table() describes, without any batch bookkeeping. A client's own `build(records, type_convert, names_to)`
# replaces the built-in row construction and must return a data frame; it is called per request and again over all records when pages are combined.
api_request_build <- function(
  records,
  type_convert = TRUE,
  names_to = NULL,
  as_table = base::identity,
  build = NULL
) {
  if (!base::is.list(records) || !base::is.function(as_table)) {
    base::stop('Supply records as a list and as_table as a function')
  }
  if (!base::is.null(build)) {
    if (!base::is.function(build)) {
      base::stop('build must be NULL or a function')
    }
    result <- build(records, type_convert, names_to)
    if (!base::is.data.frame(result)) {
      base::stop('build must return a data frame')
    }
    base::return(as_table(result))
  }
  rows <- base::lapply(base::seq_along(records), function(i) {
    record <- records[[i]]
    if (base::is.null(record) || !base::length(record)) {
      base::return(NULL)
    }
    query <- base::attr(record, 'query', exact = TRUE)
    if (!base::is.list(record)) {
      record <- base::list(value = record)
    }
    if (
      base::is.null(base::names(record)) ||
        base::anyNA(base::names(record)) ||
        base::anyDuplicated(base::names(record))
    ) {
      base::stop('Table records must have unique field names')
    }
    row <- base::lapply(record, function(value) {
      if (base::is.null(value) || !base::length(value)) {
        NA_character_
      } else {
        base::paste(base::as.character(base::unlist(value)), collapse = '; ')
      }
    })
    if (!base::is.null(query)) {
      if ('query' %in% base::names(row)) {
        base::stop('Query attribution would replace a record field')
      }
      row$query <- base::as.character(query)
    }
    if (!base::is.null(names_to)) {
      if (
        !base::is.character(names_to) ||
          base::length(names_to) != 1L ||
          base::is.na(names_to) ||
          !base::nzchar(names_to) ||
          names_to %in% base::names(row)
      ) {
        base::stop('names_to must name a new column')
      }
      row[[names_to]] <- if (base::is.null(base::names(records))) {
        base::as.character(i)
      } else {
        base::names(records)[[i]]
      }
    }
    row
  })
  rows <- base::Filter(base::Negate(base::is.null), rows)
  if (!base::length(rows)) {
    base::return(as_table(base::data.frame()))
  }
  fields <- base::unique(base::unlist(
    base::lapply(rows, base::names),
    use.names = FALSE
  ))
  columns <- base::lapply(fields, function(field) {
    values <- base::vapply(
      rows,
      function(row) {
        value <- row[[field]]
        if (base::is.null(value)) {
          base::return(NA_character_)
        }
        value
      },
      base::character(1)
    )
    if (type_convert) utils::type.convert(values, as.is = TRUE) else values
  })
  result <- base::structure(
    stats::setNames(columns, fields),
    class = 'data.frame',
    row.names = base::seq_along(rows)
  )
  as_table(result)
}

# Says once per session that promise requests skip the throttle and retries.
api_request_async_notice <- base::local({
  shown <- FALSE
  function() {
    if (!shown) {
      base::message(
        'Promise requests are not throttled or retried: request_controls.throttle and max_retries do not apply to them. Space out calls yourself. This message is shown once per session.'
      )
    }
    shown <<- TRUE
    base::invisible()
  }
})

# Attach the wrapper continuation without running response hooks during preparation.
api_request_then <- function(result, finish) {
  if (base::inherits(result, 'httr2_request')) {
    base::return(result)
  }
  if (base::inherits(result, 'promise')) {
    base::return(promises::then(result, finish))
  }
  if (!base::inherits(result, 'specmill_pending_request')) {
    base::return(finish(result))
  }
  complete <- result$complete
  result$complete <- function(response) {
    decoded <- complete(response)
    finish(decoded)
  }
  result
}

# Sends one request per item or chunk for batch.fan_out and batch.split wrappers.
# The <helper>.batching option's on_error, empty, max_items and concurrency override the generated defaults.
# on_error = 'drop' covers per-item failures only; errors classed specmill_call_error stop the call.
# When drop leaves no successes, `empty()` (the batch.empty client function) supplies the result instead of list().
api_request_each <- function(
  send,
  items,
  size,
  on_error = 'stop',
  empty = NULL,
  warning = NULL,
  concurrency = 1L
) {
  if (
    !base::is.numeric(concurrency) ||
      base::length(concurrency) != 1L ||
      !base::is.finite(concurrency) ||
      concurrency < 1 ||
      concurrency != base::floor(concurrency) ||
      concurrency > base::.Machine$integer.max
  ) {
    base::stop('batch.concurrency must be a positive R integer', call. = FALSE)
  }
  option_prefix <- base::tolower(base::sub('_DRY_RUN$', '', DRY_RUN_ENV))
  policy <- base::getOption(
    base::paste0(option_prefix, '.api_request.batching'),
    base::list()
  )
  if (!base::is.null(policy$on_error)) {
    on_error <- policy$on_error
  }
  if (!base::is.null(policy$empty)) {
    empty <- policy$empty
  }
  # max_items lowers a split wrapper's chunk size; the generated max_items is the cap. Fan-out (size 1) is unaffected.
  if (!base::is.null(policy$max_items) && size > 1L) {
    limit <- policy$max_items
    if (
      !base::is.numeric(limit) ||
        base::length(limit) != 1L ||
        base::is.na(limit) ||
        limit < 1 ||
        limit != base::floor(limit) ||
        limit > size
    ) {
      base::stop(
        'batching max_items must be a whole number from 1 to ',
        size,
        call. = FALSE
      )
    }
    size <- limit
  }
  # concurrency lowers a parallel wrapper's generated ceiling; 1 sends the batch sequentially.
  if (!base::is.null(policy$concurrency)) {
    limit <- policy$concurrency
    if (
      !base::is.numeric(limit) ||
        base::length(limit) != 1L ||
        base::is.na(limit) ||
        limit < 1 ||
        limit != base::floor(limit)
    ) {
      base::stop(
        'batching concurrency must be a whole number of at least 1',
        call. = FALSE
      )
    }
    # The option covers every wrapper, so it only ever lowers each one's own ceiling.
    concurrency <- base::min(limit, concurrency)
  }
  if (base::is.list(on_error)) {
    if (
      base::length(on_error) != 2L ||
        !base::setequal(base::names(on_error), base::c('single', 'multiple')) ||
        !base::all(base::vapply(
          on_error,
          function(choice) {
            base::identical(choice, 'stop') || base::identical(choice, 'drop')
          },
          base::logical(1)
        ))
    ) {
      base::stop(
        'on_error requires single and multiple stop/drop choices',
        call. = FALSE
      )
    }
  } else if (
    !base::identical(on_error, 'stop') && !base::identical(on_error, 'drop')
  ) {
    base::stop(
      'on_error must be stop or drop for fan_out and split wrappers',
      call. = FALSE
    )
  }
  # Input within one request (including empty or NULL) is sent unchanged, as an unbatched call would.
  chunks <- if (base::length(items) > size) {
    base::unname(base::split(
      items,
      base::ceiling(base::seq_along(items) / size)
    ))
  } else {
    base::list(items)
  }
  if (base::is.list(on_error)) {
    on_error <- on_error[[
      if (base::length(chunks) == 1L) 'single' else 'multiple'
    ]]
  }
  if (
    !base::is.null(warning) &&
      !base::isFALSE(warning) &&
      !base::is.function(warning)
  ) {
    base::stop(base::errorCondition(
      'batch.warning must be a function or FALSE',
      class = 'specmill_call_error',
      call = NULL
    ))
  }
  if (concurrency > 1L) {
    request_option <- base::paste0(option_prefix, '.request')
    controls <- base::getOption(request_option)
    retries <- if (base::is.list(controls)) controls[['max_retries']]
    # Leave invalid values for the request helper to report as call errors.
    if (
      base::is.numeric(retries) &&
        base::length(retries) == 1L &&
        base::is.finite(retries) &&
        retries > 0 &&
        retries == base::trunc(retries) &&
        retries < base::.Machine$integer.max
    ) {
      concurrency <- 1L
      if (!base::isTRUE(api_request_batch_state$retry_notice_shown)) {
        api_request_batch_state$retry_notice_shown <- TRUE
        base::message(
          'Running batches sequentially because ',
          request_option,
          ' enables max_retries.'
        )
      }
    }
  }
  failed <- base::character()
  run <- function(chunk, prepare = FALSE) {
    outer <- api_request_batch_state$active
    api_request_batch_state$active <- TRUE
    base::on.exit(
      {
        api_request_batch_state$active <- outer
      },
      add = TRUE
    )
    if (prepare) send(chunk, TRUE) else send(chunk)
  }
  pending <- NULL
  responses <- NULL
  if (concurrency > 1L) {
    if (utils::packageVersion('httr2') < '1.3.0') {
      base::stop('Parallel batches require httr2 >= 1.3.0', call. = FALSE)
    }
    pending <- base::lapply(chunks, function(chunk) {
      base::tryCatch(run(chunk, TRUE), error = function(e) {
        if (on_error == 'stop' || base::inherits(e, 'specmill_call_error')) {
          base::stop(e)
        }
        e
      })
    })
    selected <- base::which(base::vapply(
      pending,
      base::inherits,
      base::logical(1),
      'specmill_pending_request'
    ))
    if (base::length(selected)) {
      requests <- base::lapply(pending[selected], function(x) x$request)
      origins <- base::vapply(
        requests,
        function(x) base::sub('^(https?://[^/]+).*', '\\1', x$url),
        base::character(1)
      )
      if (base::length(base::unique(origins)) != 1L) {
        base::stop('Parallel batches require one service origin', call. = FALSE)
      }
      responses <- base::vector('list', base::length(chunks))
      # Bound each submission too: httr2 1.3.0 can exceed max_active by one.
      windows <- base::split(
        base::seq_along(requests),
        base::ceiling(base::seq_along(requests) / concurrency)
      )
      received <- base::do.call(
        base::c,
        base::unname(base::lapply(windows, function(indices) {
          group <- httr2::req_perform_parallel(
            requests[indices],
            max_active = concurrency,
            on_error = 'continue',
            progress = FALSE
          )
          if (
            base::length(group) != base::length(indices) ||
              base::any(base::vapply(group, base::is.null, base::logical(1)))
          ) {
            base::stop(
              'Parallel batch interrupted before every request completed',
              call. = FALSE
            )
          }
          group
        }))
      )
      responses[selected] <- received
    }
  }
  finish <- function(i) {
    if (base::is.null(pending)) {
      base::return(run(chunks[[i]]))
    }
    item <- pending[[i]]
    if (base::inherits(item, 'error')) {
      base::stop(item)
    }
    if (!base::inherits(item, 'specmill_pending_request')) {
      base::return(item)
    }
    outer <- api_request_batch_state$active
    api_request_batch_state$active <- TRUE
    base::on.exit(
      {
        api_request_batch_state$active <- outer
      },
      add = TRUE
    )
    item$complete(responses[[i]])
  }
  results <- base::lapply(base::seq_along(chunks), function(i) {
    chunk <- chunks[[i]]
    if (on_error == 'stop') {
      base::return(finish(i))
    }
    base::tryCatch(finish(i), error = function(e) {
      # Call-level errors (credentials, server, options) apply to every item: stop rather than drop.
      if (base::inherits(e, 'specmill_call_error')) {
        base::stop(e)
      }
      label <- base::paste(
        base::as.character(base::unlist(chunk)),
        collapse = ', '
      )
      message <- if (base::is.null(warning)) {
        base::paste0(
          'Request for ',
          label,
          ' failed: ',
          base::conditionMessage(e)
        )
      } else if (base::isFALSE(warning)) {
        NULL
      } else {
        base::tryCatch(warning(e, chunk), error = function(error) {
          base::class(error) <- base::unique(base::c(
            'specmill_call_error',
            base::class(error)
          ))
          base::stop(error)
        })
      }
      if (!base::is.null(message)) {
        if (
          !base::is.character(message) ||
            base::length(message) != 1L ||
            base::is.na(message) ||
            !base::nzchar(message)
        ) {
          base::stop(base::errorCondition(
            'batch.warning must return one nonempty string or NULL',
            class = 'specmill_call_error',
            call = NULL
          ))
        }
        base::warning(message, call. = FALSE)
      }
      failed[[label]] <<- base::conditionMessage(e)
      NULL
    })
  })
  result <- if (
    !base::is.null(empty) &&
      base::length(failed) &&
      base::all(base::vapply(results, base::is.null, base::logical(1)))
  ) {
    empty()
  } else {
    api_request_combine(results)
  }
  if (base::length(failed)) {
    base::attr(result, 'failed') <- failed
  }
  result
}

# Runs one request per page for a wrapper with page or cursor pagination. `send` takes the page argument as a named
# list and returns that page's result; <helper>_paginated() decides when to stop. The pages are combined like a
# batched wrapper's, so tables are typed once. Every control the pagination option could change is fixed here,
# so the shape of a wrapper's result never depends on it. A dry run returns its first prepared request.
api_request_pages <- function(
  send,
  parameter,
  start,
  max_pages,
  completed = NULL,
  mode = 'page',
  next_cursor = NULL,
  items = NULL,
  error_policy = 'stop',
  warn_limits = TRUE,
  warn_errors = TRUE,
  stop_on_empty = TRUE,
  on_limit = NULL,
  size_parameter = NULL,
  page_size = NULL,
  advance = NULL
) {
  for (callback in base::list(
    completed,
    next_cursor,
    items,
    on_limit,
    advance
  )) {
    if (!base::is.null(callback) && !base::is.function(callback)) {
      base::stop('Pagination callbacks must be functions', call. = FALSE)
    }
  }
  pages <- base::list()
  prepared <- NULL
  fetch <- function(...) {
    outer <- api_request_batch_state$active
    api_request_batch_state$active <- TRUE
    base::on.exit(
      {
        api_request_batch_state$active <- outer
      },
      add = TRUE
    )
    page <- send(base::lapply(base::list(...), function(x) {
      if (
        base::is.numeric(x) &&
          base::length(x) == 1L &&
          !base::is.na(x) &&
          x == base::trunc(x) &&
          base::abs(x) <= base::.Machine$integer.max
      ) {
        base::as.integer(x)
      } else {
        x
      }
    }))
    if (base::inherits(page, 'httr2_request')) {
      prepared <<- page
      return(base::list(response = NULL, items = base::list()))
    }
    selected <- if (base::is.null(items)) {
      page
    } else {
      base::tryCatch(items(page), error = function(e) {
        base::class(e) <- base::unique(base::c(
          'pagination_security_error',
          base::class(e)
        ))
        base::stop(e)
      })
    }
    pages[base::length(pages) + 1L] <<- base::list(selected)
    base::list(response = page, items = selected)
  }
  paginate <- base::get0('api_request_paginated', mode = 'function')
  if (base::is.null(paginate)) {
    base::stop(
      'Paging needs the pagination companion (api_request_paginated) in the client helper',
      call. = FALSE
    )
  }
  paged <- paginate(
    fetch,
    mode = mode,
    parameter = parameter,
    start = start,
    size_parameter = size_parameter,
    page_size = page_size,
    items = function(x) {
      if (base::is.null(x$items)) {
        base::return(base::list())
      }
      x$items
    },
    completed = function(x, state) {
      if (!base::is.null(prepared)) {
        TRUE
      } else if (base::is.null(completed)) {
        FALSE
      } else {
        completed(x$response, state)
      }
    },
    next_cursor = if (base::is.null(next_cursor)) {
      NULL
    } else {
      function(x) next_cursor(x$response)
    },
    max_pages = max_pages,
    max_items = NULL,
    advance = if (base::is.null(advance)) {
      NULL
    } else {
      function(x, position, page_size) advance(x$response, position, page_size)
    },
    format = NULL,
    stop_on_short = FALSE,
    error_policy = error_policy,
    warn_limits = warn_limits && base::is.null(on_limit),
    warn_errors = warn_errors,
    stop_on_empty = stop_on_empty,
    policy = base::list()
  )
  if (!base::is.null(prepared)) {
    base::return(prepared)
  }
  if (paged$stop_reason == 'request_error' && error_policy == 'empty') {
    pages <- base::list()
  }
  if (
    warn_limits && !base::is.null(on_limit) && base::length(pages) >= max_pages
  ) {
    on_limit(paged, max_pages)
  }
  result <- api_request_combine(pages)
  base::attr(result, 'pagination') <- base::list(
    requests = base::as.integer(paged$requests),
    item_count = base::as.integer(paged$item_count),
    stop_reason = paged$stop_reason
  )
  result
}

# Tables built by api_request_table() are rebuilt once over all requests' records, so types are guessed
# on the whole result (as_table functions that differ only in their environment count as the same). Otherwise data frames are stacked (missing columns become NA), or the result is one list of records.
api_request_combine <- function(results) {
  results <- base::Filter(base::Negate(base::is.null), results)
  # Attributes a policy attached to a page (for example the paging fields a completion rule reads) are not edits to its data.
  plain <- function(x) {
    for (name in base::setdiff(
      base::names(base::attributes(x)),
      base::c('names', 'row.names', 'class')
    )) {
      base::attr(x, name) <- NULL
    }
    x
  }
  # One result has nothing to combine, and like any combined result it carries no per-page attributes; inside an outer batch it keeps them, with its records, for that batch.
  if (base::length(results) == 1L && base::is.data.frame(results[[1L]])) {
    base::return(
      if (api_request_batch_state$active) {
        results[[1L]]
      } else {
        plain(results[[1L]])
      }
    )
  }
  sources <- base::lapply(results, function(x) {
    if (base::is.data.frame(x)) {
      base::attr(x, 'api_request_source', exact = TRUE)
    }
  })
  results <- base::lapply(results, function(x) {
    if (base::is.data.frame(x)) {
      base::attr(x, 'api_request_source') <- NULL
    }
    x
  })
  if (
    base::length(results) &&
      base::all(base::vapply(results, base::is.data.frame, base::logical(1)))
  ) {
    table_args <- base::lapply(sources, function(x) {
      x[base::c('type_convert', 'names_to', 'as_table', 'build')]
    })
    # Rebuild only when every table is exactly what api_request_table() would return for its own records with the
    # first request's options (no hook edited it, the options agree), and record names are consistent when they are used.
    named <- base::vapply(
      sources,
      function(x) {
        if (base::length(x$records)) {
          !base::is.null(base::names(x$records))
        } else {
          NA
        }
      },
      base::logical(1)
    )
    unchanged <- !base::any(base::vapply(
      sources,
      base::is.null,
      base::logical(1)
    )) &&
      base::all(base::vapply(
        table_args,
        base::identical,
        base::logical(1),
        table_args[[1L]],
        ignore.environment = TRUE
      )) &&
      (base::is.null(table_args[[1L]]$names_to) ||
        base::length(base::unique(named[!base::is.na(named)])) <= 1L) &&
      base::all(base::vapply(
        base::seq_along(results),
        function(i) {
          base::tryCatch(
            base::identical(
              plain(results[[i]]),
              plain(base::do.call(
                api_request_build,
                base::c(
                  base::list(records = sources[[i]]$records),
                  table_args[[1L]]
                )
              ))
            ),
            error = function(e) FALSE
          )
        },
        base::logical(1)
      ))
    if (unchanged) {
      base::return(base::do.call(
        api_request_table,
        base::c(
          base::list(
            records = base::do.call(
              base::c,
              base::unname(base::lapply(sources, function(x) x$records))
            )
          ),
          table_args[[1L]]
        )
      ))
    }
    columns <- base::unique(base::unlist(
      base::lapply(results, base::names),
      use.names = FALSE
    ))
    results <- base::lapply(results, function(x) {
      for (column in base::setdiff(columns, base::names(x))) {
        x[[column]] <- base::rep(NA, base::nrow(x))
      }
      x[columns]
    })
    base::return(base::do.call(base::rbind, base::unname(results)))
  }
  records <- base::lapply(results, function(x) {
    if (
      base::is.list(x) &&
        !base::is.data.frame(x) &&
        base::is.null(base::names(x))
    ) {
      x
    } else {
      base::list(x)
    }
  })
  base::do.call(
    base::c,
    base::c(base::list(base::list()), base::unname(records))
  )
}
