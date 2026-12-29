# One supervised loopback worker per test run. A finite script is installed
# before a call and removed on exit, including when an expectation fails.
.specmill_serve <- function(dir) {
  port <- httpuv::randomPort()
  handle <- function(req) {
    script <- file.path(dir, 'replies')
    if (!file.exists(script)) {
      return(list(status = 403L, body = 'No active case'))
    }
    replies <- readRDS(script)
    index <- length(list.files(dir, '^call-')) + 1L
    if (index > length(replies)) {
      file.create(file.path(dir, 'unexpected'))
      return(list(status = 409L, body = 'Unexpected request'))
    }
    headers <- as.list(req)
    headers <- headers[startsWith(names(headers), 'HTTP_')]
    saveRDS(
      list(
        method = req$REQUEST_METHOD,
        path = req$PATH_INFO,
        query = sub('^\\?', '', req$QUERY_STRING),
        headers = headers,
        media = req$CONTENT_TYPE,
        bytes = req$rook.input$read()
      ),
      file.path(dir, paste0('call-', index))
    )
    replies[[index]]
  }
  server <- httpuv::startServer('127.0.0.1', port, list(call = handle))
  on.exit(server$stop())
  tmp <- file.path(dir, 'pending')
  writeLines(as.character(port), tmp)
  stopifnot(file.rename(tmp, file.path(dir, 'ready')))
  repeat {
    httpuv::service(100)
  }
}

.specmill_server <- local({
  active <- NULL
  function() {
    if (!is.null(active) && active$worker$is_alive()) {
      return(active)
    }
    env <- testthat::teardown_env()
    dir <- withr::local_tempdir(.local_envir = env)
    worker <- callr::r_bg(.specmill_serve, list(dir), supervise = TRUE)
    withr::defer(worker$kill(), envir = env)
    ready <- file.path(dir, 'ready')
    for (attempt in seq_len(300L)) {
      if (file.exists(ready)) {
        break
      }
      if (!worker$is_alive()) {
        worker$get_result()
      }
      Sys.sleep(0.05)
    }
    if (!file.exists(ready)) {
      stop('Offline server startup timed out')
    }
    url <- paste0('http://127.0.0.1:', readLines(ready))
    active <<- list(worker = worker, dir = dir, url = url)
    active
  }
})

.specmill_reply <- function(
  status = 200L,
  body = '{"offline":true}',
  headers = list()
) {
  list(
    status = status,
    body = if (status == 204L) raw() else body,
    headers = c(
      list(
        'Content-Type' = 'application/json',
        'Retry-After' = '0',
        Connection = 'close'
      ),
      headers
    )
  )
}

.specmill_offline <- function(case, replies, env = parent.frame()) {
  server <- .specmill_server()
  script <- file.path(server$dir, 'replies')
  if (file.exists(script)) {
    stop('Nested offline requests are not supported')
  }
  stopifnot(length(replies) <= 32L)
  withr::defer(
    unlink(list.files(
      server$dir,
      '^(replies|call-|unexpected)',
      full.names = TRUE
    )),
    envir = env
  )
  saveRDS(replies, script)
  vars <- c(
    VCR_OFF = 'true',
    stats::setNames('false', paste0(toupper(case$prefix), '_RECORD'))
  )
  if (length(case$env)) {
    vars <- c(vars, case$env)
  }
  withr::local_envvar(vars, .local_envir = env)
  controls <- list(
    base_url = server$url,
    timeout = 5L,
    max_retries = 0L,
    async = FALSE,
    preserve_errors = FALSE,
    throttle = list(capacity = 100L, fill_time_s = 0.01, realm = server$url)
  )
  if (isTRUE(case$use_retry)) {
    controls$max_retries <- case$retry_override
  }
  opts <- list(
    request = controls,
    response_cache = FALSE,
    response_policy = NULL,
    dry_run = FALSE,
    run_verbose = FALSE
  )
  opts[[paste0(sub('^[.]', '', case$helper), '.batching')]] <- list(
    max_items = case$batch_limit,
    concurrency = 1L
  )
  names(opts) <- paste0(case$prefix, '.', names(opts))
  withr::local_options(opts, .local_envir = env)

  # Delegate to httr2 only for the exact worker origin. Do not permit proxies,
  # redirects, credential files, ambient mocks, recording or async transports.
  perform <- httr2::req_perform
  reject <- function(...) stop('Unexpected offline transport', call. = FALSE)
  if (
    !is.null(case$package) &&
      exists('api_oauth_read', asNamespace(case$package), inherits = FALSE)
  ) {
    testthat::local_mocked_bindings(
      api_oauth_read = reject,
      .package = case$package,
      .env = env
    )
  }
  guarded <- function(req, ...) {
    if (!isTRUE(startsWith(req$url, paste0(server$url, '/')))) {
      stop('Blocked non-loopback request', call. = FALSE)
    }
    req <- httr2::req_options(
      req,
      followlocation = FALSE,
      proxy = '',
      netrc = 0L
    )
    response <- perform(req, ..., mock = NULL, verbosity = 0L)
    if (httr2::resp_status(response) %in% 300:399) {
      stop('Blocked redirect')
    }
    response
  }
  testthat::local_mocked_bindings(
    req_perform = guarded,
    req_perform_parallel = reject,
    req_perform_promise = reject,
    .package = 'httr2',
    .env = env
  )
  function() {
    testthat::expect_false(file.exists(file.path(server$dir, 'unexpected')))
    n <- length(list.files(server$dir, '^call-'))
    lapply(seq_len(n), function(i) {
      readRDS(file.path(server$dir, paste0('call-', i)))
    })
  }
}

# Compare distinct query fields in any order, preserving repeated values and
# their order within a field. Keep escapes intact, especially for delimiters.
.specmill_pairs <- function(actual, expected, separator = '&') {
  ordered <- function(x) {
    if (!length(x)) {
      return(character())
    }
    x[order(sub('=.*', '', x), method = 'radix')]
  }
  pairs <- if (length(actual) && nzchar(actual)) {
    strsplit(actual, separator, fixed = TRUE)[[1L]]
  }
  testthat::expect_identical(ordered(pairs), ordered(expected))
}

.specmill_json <- function(bytes, expected) {
  shape <- function(x) {
    if (is.null(x)) {
      return(NULL)
    }
    if (is.list(x)) {
      if (length(names(x))) {
        x <- x[order(names(x))]
      }
      return(lapply(x, shape))
    }
    if (length(x) != 1L || inherits(x, 'AsIs')) {
      return(lapply(as.list(unclass(x)), shape))
    }
    if (is.na(x)) {
      return(NULL)
    }
    unclass(x)
  }
  testthat::expect_equal(
    shape(jsonlite::parse_json(rawToChar(bytes))),
    shape(expected)
  )
}

.specmill_multipart <- function(bytes, type, expected) {
  boundary <- sub('^.*boundary="?([^";]+)"?.*$', '\\1', type)
  hits <- grepRaw(paste0('--', boundary), bytes, fixed = TRUE, all = TRUE)
  testthat::expect_length(hits, length(expected) + 1L)
  if (length(hits) != length(expected) + 1L) {
    return(invisible(NULL))
  }
  for (i in seq_along(expected)) {
    part <- expected[[i]]
    start <- hits[i] + nchar(boundary, type = 'bytes') + 4L
    finish <- hits[i + 1L] - 3L
    chunk <- bytes[start:finish]
    split <- grepRaw('\r\n\r\n', chunk, fixed = TRUE)
    testthat::expect_length(split, 1L)
    if (!length(split)) {
      next
    }
    header <- rawToChar(head(chunk, split - 1L))
    testthat::expect_match(
      header,
      paste0('name="', part$name, '"'),
      fixed = TRUE
    )
    testthat::expect_match(
      header,
      paste0('Content-Type: ', part$media),
      fixed = TRUE
    )
    value <- tail(chunk, -(split + 3L))
    if (part$media == 'application/json') {
      .specmill_json(value, part$value)
    } else {
      testthat::expect_identical(value, part$value)
    }
  }
}

.specmill_observe <- function(observed, expected) {
  testthat::expect_length(observed, length(expected))
  for (i in seq_len(min(length(observed), length(expected)))) {
    got <- observed[[i]]
    want <- expected[[i]]
    testthat::expect_identical(got$method, want$method)
    testthat::expect_identical(got$path, want$path)
    .specmill_pairs(got$query, want$query)
    if (!'authorization' %in% tolower(names(want$headers))) {
      testthat::expect_null(got$headers[['HTTP_AUTHORIZATION']])
    }
    for (name in names(want$headers)) {
      key <- paste0('HTTP_', toupper(gsub('-', '_', name, fixed = TRUE)))
      testthat::expect_identical(got$headers[[key]], want$headers[[name]])
    }
    .specmill_pairs(got$headers[['HTTP_COOKIE']], want$cookies, '; ')
    if (is.null(want$media)) {
      testthat::expect_length(got$bytes, 0L)
    } else {
      testthat::expect_identical(sub(';.*', '', got$media), want$media)
      switch(
        want$media,
        'application/json' = .specmill_json(got$bytes, want$body),
        'application/x-www-form-urlencoded' = .specmill_pairs(
          rawToChar(got$bytes),
          want$body
        ),
        'multipart/form-data' = .specmill_multipart(
          got$bytes,
          got$media,
          want$body
        ),
        testthat::expect_identical(got$bytes, want$body)
      )
    }
  }
}

.specmill_http <- function(case) {
  .specmill_callbacks(case)
  read <- .specmill_offline(case, list(.specmill_reply(case$status)))
  call <- function() {
    do.call(getExportedValue(case$package, case$wrapper), case$inputs)
  }
  if (case$status == 404L) {
    testthat::expect_error(call(), 'HTTP 404')
  } else if (case$status == 204L || case$wire$method == 'HEAD') {
    testthat::expect_null(call())
  } else {
    testthat::expect_identical(call(), list(offline = TRUE))
  }
  .specmill_observe(read(), list(case$wire))
}
