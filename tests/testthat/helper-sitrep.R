sitrep_client <- function(
  root,
  package = 'Sample.Client',
  url = 'https://default.invalid/private'
) {
  schema <- tempfile(fileext = '.json')
  on.exit(unlink(schema), add = TRUE)
  document <- jsonlite::read_json(system.file(
    'catalogue/schema.json',
    package = 'specmill'
  ))
  if (!is.null(url)) {
    document$servers <- list(list(url = url))
  }
  jsonlite::write_json(document, schema, auto_unbox = TRUE)
  specmill::initialize_client(
    root,
    schema,
    package = package,
    title = 'Sample client',
    author = list(
      given = 'Test',
      family = 'Maintainer',
      email = 'test@example.org'
    ),
    license = 'MIT + file LICENSE'
  )
}

sitrep_generate <- function(root, mode = 'apply') {
  specmill::generate_client(
    root,
    config = 'specmill.yml',
    validation = FALSE,
    mode = mode
  )
}

sitrep_runtime <- function(root) {
  runtime <- new.env(parent = baseenv())
  for (path in list.files(file.path(root, 'R'), full.names = TRUE)) {
    sys.source(path, runtime)
  }
  runtime
}

# Route test-only public hostnames to localhost at the curl boundary. The
# production guard against loopback URLs remains active throughout the test.
sitrep_listener <- function(env = parent.frame()) {
  port_file <- withr::local_tempfile(.local_envir = env)
  calls <- withr::local_tempfile(.local_envir = env)
  file.create(calls)
  process <- callr::r_bg(
    function(port_file, calls) {
      port <- httpuv::randomPort()
      server <- httpuv::startServer(
        '127.0.0.1',
        port,
        list(call = function(req) {
          private <- c(
            req$HTTP_AUTHORIZATION,
            req$HTTP_COOKIE,
            req$HTTP_X_API_KEY,
            req$HTTP_PROXY_AUTHORIZATION,
            req$QUERY_STRING
          )
          cat(
            req$REQUEST_METHOD,
            req$PATH_INFO,
            length(req$rook.input$read()),
            any(nzchar(private)),
            '\n',
            file = calls,
            append = TRUE
          )
          status <- switch(
            basename(req$PATH_INFO),
            login = 401L,
            denied = 403L,
            unsupported = 405L,
            throttle = 429L,
            redirect = 302L,
            down = 503L,
            missing = 404L,
            200L
          )
          headers <- list(
            'Content-Type' = 'application/json',
            'X-Secret' = 'private-sentinel'
          )
          if (status == 302L) {
            headers$Location <- '/unapproved'
          }
          if (status == 429L) {
            headers[['Retry-After']] <- '1'
          }
          response <- list(
            status = status,
            headers = headers,
            body = 'private-sentinel, not JSON'
          )
          if (endsWith(req$PATH_INFO, '/slow')) {
            return(promises::promise(function(resolve, reject) {
              later::later(function() resolve(response), 12)
            }))
          }
          response
        })
      )
      on.exit(server$stop())
      # Publish only the complete port, never the empty file from open().
      pending <- paste0(port_file, '.pending')
      writeLines(as.character(port), pending)
      stopifnot(file.rename(pending, port_file))
      repeat {
        httpuv::service(100)
      }
    },
    list(port_file, calls),
    supervise = TRUE
  )
  withr::defer(process$kill(), envir = env)
  for (i in seq_len(200L)) {
    if (file.exists(port_file)) {
      break
    }
    if (!process$is_alive()) {
      process$get_result()
    }
    Sys.sleep(0.05)
  }
  port <- as.integer(readLines(port_file))
  stopifnot(length(port) == 1L, !is.na(port))
  closed <- httpuv::randomPort()
  new_handle <- curl::new_handle
  testthat::local_mocked_bindings(
    new_handle = function(...) {
      url <- list(...)$url
      if (
        !any(startsWith(
          url,
          paste0('http://probe.invalid:', c(port, closed), '/')
        ))
      ) {
        stop('No live network access in probe tests')
      }
      handle <- new_handle(...)
      curl::handle_setopt(
        handle,
        resolve = paste0('probe.invalid:', c(port, closed), ':127.0.0.1')
      )
      handle
    },
    .package = 'curl',
    .env = env
  )
  list(
    url = paste0('http://probe.invalid:', port),
    port = port,
    closed = paste0('http://probe.invalid:', closed),
    calls = function() trimws(readLines(calls))
  )
}

sitrep_probe_client <- function(
  root,
  url,
  routes = c(ready = 'GET'),
  override = NULL,
  origin = NULL
) {
  document <- list(
    openapi = '3.0.3',
    info = list(title = 'Sample', version = '1'),
    servers = list(list(url = url)),
    paths = list()
  )
  for (name in names(routes)) {
    operation <- list(
      operationId = paste0('probe_', name),
      responses = list('200' = list(description = 'OK'))
    )
    document$paths[[paste0('/', name)]] <- stats::setNames(
      list(operation),
      tolower(routes[[name]])
    )
  }
  schema <- tempfile(fileext = '.json')
  on.exit(unlink(schema))
  jsonlite::write_json(document, schema, auto_unbox = TRUE)
  specmill::initialize_client(
    root,
    schema,
    package = 'ProbeClient',
    title = 'Probe client',
    author = list(
      given = 'Test',
      family = 'Maintainer',
      email = 'test@example.org'
    ),
    license = 'MIT + file LICENSE',
    base_url = override,
    origin = origin
  )
}

sitrep_policy <- function(root, probes) {
  file <- file.path(root, 'specmill.yml')
  project <- yaml::read_yaml(file, handlers = list(seq = function(x) x))
  project$sitrep <- list(probes = probes)
  yaml::write_yaml(project, file)
}

approved_probe <- function(operation, api = 'ProbeClient', ...) {
  c(
    list(api = api),
    if (missing(operation)) {
      list(base_url = TRUE)
    } else {
      list(operation = operation)
    },
    list(...)
  )
}
