# Calculate the expected request from the public contract at generation time.
# No client code or request preparation is involved in these calculations.
automatic_text <- function(value) {
  if (is.logical(value)) {
    return(tolower(as.character(value)))
  }
  if (is.numeric(value) && value == trunc(value)) {
    return(format(value, scientific = FALSE, trim = TRUE))
  }
  enc2utf8(as.character(value))
}

automatic_tokens <- function(name, value, location, schema, rule) {
  if (is.null(value)) {
    return(character())
  }
  style <- rule$style %or% 'form'
  collection <- rule$collection_format
  explode <- if (is.null(collection)) {
    rule$explode %or% identical(style, 'form')
  } else {
    collection == 'multi'
  }
  delimiter <- switch(
    collection %or% style,
    spaceDelimited = ,
    ssv = ' ',
    tsv = '\t',
    pipeDelimited = ,
    pipes = '|',
    ','
  )
  header <- location == 'header'
  escape <- if (header) {
    identity
  } else {
    function(x) {
      text <- utils::URLencode(enc2utf8(x), reserved = TRUE, repeated = TRUE)
      if (style == 'label' && explode) {
        gsub('.', '%2E', text, fixed = TRUE)
      } else {
        text
      }
    }
  }
  if (!header && delimiter %in% c(' ', '\t')) {
    delimiter <- escape(delimiter)
  }
  key <- escape(name)
  fields <- vapply(names(value), escape, character(1), USE.NAMES = FALSE)
  values <- vapply(
    value,
    function(x) escape(automatic_text(x)),
    character(1),
    USE.NAMES = FALSE
  )
  object <- identical(schema$type, 'object')
  array <- identical(schema$type, 'array')
  if (style == 'deepObject') {
    return(paste0(key, '[', fields, ']=', values))
  }
  if (style == 'brackets') {
    return(paste0(key, '%5B%5D=', values))
  }
  if (object) {
    values <- if (explode) {
      paste0(fields, '=', values)
    } else {
      as.vector(rbind(fields, values))
    }
  }
  if (location %in% c('query', 'cookie') || style == 'matrix') {
    tokens <- if (object && explode) {
      values
    } else if (array && explode) {
      paste0(key, '=', values)
    } else {
      paste0(key, '=', paste(values, collapse = delimiter))
    }
    if (style != 'matrix') {
      return(tokens)
    }
    return(paste0(';', sub('=$', '', tokens), collapse = ''))
  }
  if (style == 'label') {
    return(paste0('.', paste(values, collapse = if (explode) '.' else ',')))
  }
  paste(values, collapse = delimiter)
}

automatic_form <- function(op, body) {
  parts <- list()
  for (name in names(body)) {
    value <- body[[name]]
    field <- op$body$properties[[name]] %or% op$body$additionalProperties
    if (!is.list(field)) {
      field <- list()
    }
    rule <- op$body_encoding[[name]]
    if (op$body_media == 'application/x-www-form-urlencoded') {
      parts <- c(parts, automatic_tokens(name, value, 'query', field, rule))
      next
    }
    array <- identical(field$type, 'array')
    item <- if (array) field$items else field
    media <- rule$contentType %or%
      if (identical(item$format, 'binary')) {
        'application/octet-stream'
      } else if (identical(item$type, 'object')) {
        'application/json'
      } else {
        'text/plain'
      }
    items <- if (array) value else list(value)
    if (
      array &&
        !is.null(rule$collection_format) &&
        rule$collection_format != 'multi'
    ) {
      items <- list(automatic_tokens(name, value, 'header', field, rule))
    }
    for (part in items) {
      if (!is.raw(part) && media != 'application/json') {
        part <- charToRaw(automatic_text(part))
      }
      parts[[length(parts) + 1L]] <- list(
        name = name,
        media = media,
        value = part
      )
    }
  }
  if (op$body_media == 'multipart/form-data') {
    parts
  } else {
    unlist(parts, use.names = FALSE)
  }
}

automatic_wire <- function(op, request, credentials = list(), env = NULL) {
  path <- request$path
  query <- cookies <- character()
  headers <- list()
  for (p in op$parameters) {
    source <- switch(
      p$location,
      path = 'path_params',
      header = 'headers',
      cookie = 'cookies',
      query = 'query'
    )
    if (is.null(source)) {
      next
    }
    value <- request[[source]][[p$name]]
    tokens <- automatic_tokens(p$name, value, p$location, p$schema, p)
    if (p$location == 'path') {
      path <- gsub(paste0('{', p$name, '}'), tokens, path, fixed = TRUE)
    } else if (p$location == 'query') {
      query <- c(query, tokens)
    } else if (p$location == 'cookie') {
      cookies <- c(cookies, tokens)
    } else {
      headers[p$name] <- list(if (length(tokens)) tokens)
    }
  }
  for (scheme in credentials) {
    token <- env[[scheme$envvar]]
    if (scheme$type == 'bearer') {
      headers[['Authorization']] <- paste('Bearer', token)
    } else if (scheme$location == 'header') {
      headers[[scheme$name]] <- token
    } else {
      key <- utils::URLencode(scheme$name, reserved = TRUE)
      pair <- paste0(key, '=', token)
      if (scheme$location == 'query') {
        query <- c(query[!startsWith(query, paste0(key, '='))], pair)
      } else {
        cookies <- c(cookies, pair)
      }
    }
  }
  body <- request$body
  media <- if (!is.null(body)) op$body_media %or% 'application/json'
  if (!is.null(media) && form_media(media)) {
    body <- automatic_form(op, body)
  } else if (identical(media, 'text/plain')) {
    body <- charToRaw(enc2utf8(body))
  }
  list(
    method = request$method,
    path = path,
    query = query,
    headers = headers,
    cookies = cookies,
    media = media,
    body = body
  )
}

automatic_http <- function(op, data, index = 1L) {
  gap <- function(reason) automatic_gap(reason, 'http')
  if (length(op$response_policy) || length(op$request_controls$retry_policy)) {
    return(gap('Custom response or retry policy needs reviewed replies'))
  }
  credentials <- list()
  if (length(op$auth) && all(lengths(op$auth) > 0L)) {
    schemes <- do.call(c, op$auth)
    if (
      !all(vapply(
        schemes,
        function(x) x$type %in% c('apiKey', 'bearer'),
        logical(1)
      ))
    ) {
      return(gap('Use reviewed, isolated authentication cases for this scheme'))
    }
    credentials <- op$auth[[index]]
    vars <- unique(vapply(schemes, '[[', character(1), 'envvar'))
    data$env <- setNames(rep(NA_character_, length(vars)), vars)
    active <- unique(vapply(credentials, '[[', character(1), 'envvar'))
    data$env[active] <- paste0('offline-', seq_along(active))
  }
  data$wire <- automatic_wire(op, data$request, credentials, data$env)
  data$request <- NULL
  automatic_case('http', 'request', data)
}
