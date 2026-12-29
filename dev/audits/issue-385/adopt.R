# Upgrade the disposable v0.5.17 client from legacy.R, keeping its test assets.
source('dev/audits/issue-385/benchmark.R')

adopt_client <- function(legacy, work) {
  stopifnot(dir.create(work))
  work <- normalizePath(work)
  stopifnot(file.copy(file.path(legacy, 'adopttrial'), work, recursive = TRUE))
  root <- file.path(work, 'adopttrial')
  lib <- client_library(work)
  hashes <- function() {
    tools::md5sum(file.path(
      root,
      c(
        'tests/testthat.R',
        'tests/testthat/test-manual.R',
        'tests/testthat/reviewed.yml',
        'tests/testthat/test-contract-get_item.R',
        '.specmill/helpers/api_request.json'
      )
    ))
  }
  before <- hashes()
  config <- file.path(root, 'specmill.yml')
  request <- file.path(root, 'R/api_request.R')
  original <- tools::md5sum(request)
  generate <- function(mode) {
    specmill::generate_client(root, config = 'specmill.yml', mode = mode)
  }
  first <- generate('apply')
  stopifnot(
    is.null(first$automatic_tests),
    identical(before, hashes()),
    !anyNA(before),
    identical(original, tools::md5sum(request)),
    !any(grepl('automatic', list.files(file.path(root, 'tests/testthat'))))
  )
  cat('Old policy retained the two original tests.\n')

  # Opt in explicitly. Runners and transport helpers are client-owned.
  desc <- file.path(root, 'DESCRIPTION')
  meta <- read.dcf(desc)
  meta[1, 'Suggests'] <- paste(
    'callr, httpuv,',
    sub('testthat', 'testthat (>= 3.2.0)', meta[1, 'Suggests'])
  )
  write.dcf(meta, desc)
  cat('\nautomatic_tests: true\n', file = config, append = TRUE)
  preview <- generate('plan')
  stopifnot(
    nrow(preview$automatic_tests) > 0,
    identical(original, tools::md5sum(request))
  )
  applied <- generate('apply')
  stopifnot(
    identical(before, hashes()),
    identical(original, tools::md5sum(request))
  )
  run <- client_tests(root, lib)
  bad <- subset(run$results, failed > 0 | error | skipped)
  stopifnot(identical(
    bad$test,
    'automatic adopttrial get_item http escape item_id'
  ))
  cat('The old transport failed its path escape case.\n')

  # Reviewed only for this frozen, unmodified helper. Keep the baseline,
  # and never replace customized code as part of normal generation.
  info <- specmill::inspect_client(root)$helpers$api_request
  stopifnot(info$baseline == 'known', info$upstream_changed, !info$customized)
  writeLines(info$comparison$proposed, request)
  approved <- tools::md5sum(request)
  updated <- generate('apply')
  again <- generate('check')
  stopifnot(
    identical(before, hashes()),
    identical(approved, tools::md5sum(request))
  )
  run <- client_tests(root, lib)
  results <- run$results
  stopifnot(all(
    c('test-manual.R', 'test-contract-get_item.R') %in% results$file
  ))
  tab <- endpoint_results(root, results, 4L)
  cat('test seconds', run$seconds, '\n')
  utils::write.csv(tab, file.path(work, 'endpoints.csv'), row.names = FALSE)

  # A passing sibling in this same file must not count for a missing case.
  path <- file.path(root, 'tests/testthat/test-automatic-adopttrial.R')
  bytes <- readBin(path, 'raw', file.size(path))
  on.exit(writeBin(bytes, path))
  lines <- readLines(path)
  target <- 'automatic adopttrial get_item wrapper vary language'
  start <- grep(target, lines, fixed = TRUE)
  stopifnot(length(start) == 1L)
  end <- min(which(seq_along(lines) > start & lines == '})'))
  writeLines(lines[-(start:end)], path)
  blocked <- tryCatch(
    specmill::testing_report(root, results = results, check_automatic = TRUE),
    error = conditionMessage
  )
  stopifnot(
    is.character(blocked),
    grepl(paste(target, 'missing'), blocked, fixed = TRUE)
  )
  cat(blocked, '\n')
  writeBin(bytes, path)
  on.exit(NULL)
  generate('check')
  stopifnot(identical(before, hashes()))
}

if (sys.nframe() == 0L) {
  args <- commandArgs(TRUE)
  stopifnot(length(args) == 2L)
  adopt_client(args[1], args[2])
}
