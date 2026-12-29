# Additional frozen examples with partial HTTP coverage or input gaps.
source('dev/audits/issue-385/benchmark.R')

check_limits <- function(name, work) {
  stopifnot(dir.create(work))
  root <- file.path(normalizePath(work), 'testprobe')
  lib <- client_library(work)
  stress <- name == 'natural-products'
  schema <- system.file(
    if (stress) 'schema-stress' else 'configuration',
    paste0(name, '.json'),
    package = 'specmill',
    mustWork = TRUE
  )
  specmill::initialize_client(
    root,
    schema,
    package = 'testprobe',
    title = 'Offline Probe',
    author = list(
      given = 'Example',
      family = 'Maintainer',
      email = 'you@example.org'
    ),
    license = 'MIT + file LICENSE',
    group_by = if (stress) 'none' else 'tag',
    base_url = 'http://127.0.0.1:9'
  )
  if (stress) {
    # Reproduce the three default corrections in test-schema-stress.R.
    path <- file.path(root, 'apis/default.yml')
    service <- yaml::read_yaml(path)
    service$schemas$files <- as.list(service$schemas$files)
    service$operations <- list(
      'GET /chem/tanimoto' = list(
        parameters = list(
          'query nBits' = list(default = 2048L),
          'query radius' = list(default = 2L)
        )
      ),
      'GET /depict/2D_enhanced' = list(
        parameters = list('query arrow' = list(default = NULL))
      )
    )
    yaml::write_yaml(service, path)
  }
  applied <- specmill::generate_client(
    root,
    config = 'specmill.yml',
    mode = 'apply',
    validation = !stress
  )
  run <- client_tests(root, lib)
  results <- run$results
  stopifnot(
    !any(results$failed | results$error | results$skipped | results$warning),
    all(results$passed > 0L)
  )
  report <- specmill::testing_report(
    root,
    results = results,
    check_automatic = TRUE
  )
  rows <- do.call(rbind, lapply(report$services, function(x) x$automatic))
  wrappers <- subset(rows, layer == 'wrapper' & case == 'request' & passed)
  http <- subset(rows, layer == 'http' & case == 'request' & passed)
  gaps <- subset(rows, !is.na(reason))
  stopifnot(
    nrow(wrappers) == length(applied$operations),
    !anyDuplicated(wrappers$wrapper),
    nrow(wrappers) == (if (stress) 43L else 19L),
    nrow(http) == (if (stress) 43L else 11L),
    nrow(gaps) == 8L,
    !any(gaps$passed),
    if (stress) all(gaps$layer == 'wrapper') else all(gaps$layer == 'http')
  )
  cat(
    name,
    nrow(wrappers),
    'wrappers,',
    nrow(http),
    'HTTP requests,',
    nrow(results),
    'cases,',
    nrow(gaps),
    'review items\n'
  )
}

if (sys.nframe() == 0L) {
  work <- commandArgs(TRUE)[1]
  stopifnot(dir.create(work))
  for (name in c('petstore', 'natural-products')) {
    check_limits(name, file.path(work, name))
  }
}
