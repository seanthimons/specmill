# Exercise maintenance on a fresh copy of the adopted client.
source('dev/audits/issue-385/benchmark.R')

change_client <- function(adopted, work) {
  stopifnot(dir.create(work))
  work <- normalizePath(work)
  stopifnot(file.copy(file.path(adopted, 'adopttrial'), work, recursive = TRUE))
  root <- file.path(work, 'adopttrial')
  lib <- client_library(work)
  generate <- function(mode, ...) {
    specmill::generate_client(root, config = 'specmill.yml', mode = mode, ...)
  }
  schema <- file.path(root, 'schema/openapi.json')
  policy <- file.path(root, 'apis/default.yml')
  hashes <- function() {
    tools::md5sum(list.files(
      root,
      all.files = TRUE,
      recursive = TRUE,
      full.names = TRUE
    ))
  }
  protected <- file.path(
    root,
    c(
      'tests/testthat.R',
      'tests/testthat/test-manual.R',
      'tests/testthat/reviewed.yml',
      'tests/testthat/test-contract-get_item.R',
      'R/api_request.R',
      '.specmill/helpers/api_request.json'
    )
  )
  before <- tools::md5sum(protected)
  stopifnot(!anyNA(before))
  select <- function(route, name) {
    lines <- readLines(policy)
    lines <- append(
      lines,
      paste('  -', route),
      after = match('  include:', lines)
    )
    lines <- append(
      lines,
      paste0('  ', route, ': ', name),
      after = match('names:', lines)
    )
    writeLines(lines, policy)
  }
  doc <- jsonlite::read_json(schema)
  doc$paths[['/refresh']] <- NULL
  doc$paths[['/search']] <- list(
    get = list(
      operationId = 'search_items',
      responses = list('200' = list(description = 'Matches'))
    )
  )
  doc$paths[['/items']]$get$parameters[[2]] <- list(
    name = 'filter',
    'in' = 'query',
    schema = list(type = 'string')
  )
  jsonlite::write_json(doc, schema, auto_unbox = TRUE, pretty = TRUE)
  lines <- readLines(policy)
  writeLines(lines[!grepl('POST /refresh', lines, fixed = TRUE)], policy)
  unselected <- generate('plan')$schema_changes[['schema/openapi.json']]
  stopifnot(
    identical(unselected$added, 'GET /search'),
    identical(unselected$unselected, 'GET /search'),
    identical(names(unselected$removed), 'POST /refresh'),
    identical(unselected$affected_functions, 'refresh')
  )
  select('GET /search', 'search_items')
  retired <- 'adopttrial POST /refresh'
  pending <- hashes()
  plan <- generate('plan', prune = retired)
  removed <- vapply(
    Filter(function(x) x$action == 'remove', plan$files),
    '[[',
    '',
    'file'
  )
  stopifnot(
    identical(pending, hashes()),
    all(c('R/refresh.R', 'man/refresh.Rd') %in% removed),
    !any(plan$automatic_tests$route == 'POST /refresh'),
    any(plan$automatic_tests$route == 'GET /search'),
    'automatic adopttrial list_items wrapper vary filter' %in%
      plan$automatic_tests$test
  )
  generate('apply', prune = retired)
  generate('check')
  exported <- readLines(file.path(root, 'NAMESPACE'))
  stopifnot(
    !any(file.exists(file.path(root, c('R/refresh.R', 'man/refresh.Rd')))),
    !'export(refresh)' %in% exported,
    'export(search_items)' %in% exported,
    identical(before, tools::md5sum(protected))
  )
  run <- client_tests(root, lib)
  tab <- endpoint_results(root, run$results, 4L)
  stopifnot(
    'search_items' %in% tab$wrapper,
    !'refresh' %in% tab$wrapper,
    !any(grepl('adopttrial refresh ', run$results$test, fixed = TRUE))
  )
  applied <- hashes()
  generate('apply')
  stopifnot(identical(applied, hashes()))
  cat(
    'Added search, varied the new filter and retired refresh. Reapplying changed no files.\n'
  )

  # A malformed new operation must stay visible with no claim of coverage.
  doc$paths[['/invalid']] <- list(
    get = list(
      operationId = 'invalid',
      responses = list(
        '200' = list(
          content = list('text/plain' = list(schema = list(type = 'string')))
        )
      )
    )
  )
  jsonlite::write_json(doc, schema, auto_unbox = TRUE, pretty = TRUE)
  select('GET /invalid', 'invalid')
  pending <- hashes()
  plan <- generate('plan')
  gap <- subset(plan$automatic_tests, route == 'GET /invalid')
  service <- specmill::testing_report(root)$services$adopttrial
  stopifnot(
    nrow(gap) == 1L,
    is.na(gap$test),
    grepl('unsupported', gap$reason, fixed = TRUE),
    identical(gap$policy_file, 'apis/default.yml'),
    service$summary$selected == 5L,
    service$summary$automatic_eligible == 4L,
    service$summary$selected_unsupported == 1L,
    identical(pending, hashes())
  )
  print(gap[c('policy_file', 'route', 'reason')], row.names = FALSE)
}

if (sys.nframe() == 0L) {
  args <- commandArgs(TRUE)
  stopifnot(length(args) == 2L)
  change_client(args[1], args[2])
}
