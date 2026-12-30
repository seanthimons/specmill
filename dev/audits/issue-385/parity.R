# Separate from the timed runs. Apply the pinned client's reviewed policy
# after confirming the public names generated from the paths match.
source('dev/audits/issue-385/benchmark.R')

check_aqs_policy <- function(pinned, work) {
  stopifnot(dir.create(work))
  work <- normalizePath(work)
  lib <- client_library(work)
  schema <- file.path(pinned, 'schema/openapi.json')
  smoke <- file.path(pinned, 'tests/smoke.R')
  stopifnot(
    digest::digest(file = schema, algo = 'sha256') ==
      '9bea55cacfff11a04e56b8e18a7477d6af3ea284042d10d7322da049413a092b',
    digest::digest(file = smoke, algo = 'sha256') ==
      'e5509250ed4fa777e5ea0f5806d7c08a2dfd43f31e1b85155de534fa1a7930eb'
  )
  root <- file.path(work, 'aqsually')
  specmill::initialize_client(
    root,
    schema,
    package = 'aqsually',
    title = 'AQS Client Trial',
    author = list(
      given = 'Example',
      family = 'Maintainer',
      email = 'you@example.org'
    ),
    license = 'MIT + file LICENSE',
    naming = 'path',
    name_case = 'snake_case'
  )
  config <- file.path(root, 'specmill.yml')
  lines <- readLines(config)
  stopifnot(sum(grepl('AQSUALLY_AQS_API_AUTH', lines)) == 1L)
  writeLines(sub('AQSUALLY_AQS_API_AUTH', 'AQS_KEY', lines), config)
  services <- yaml::read_yaml(config)$services
  names_checked <- corrections <- excluded <- files <- 0L
  for (service in services) {
    old <- file.path(pinned, service)
    path <- file.path(root, service)
    policy <- yaml::read_yaml(old)
    stopifnot(identical(policy$names, yaml::read_yaml(path)$names))
    names_checked <- names_checked + length(policy$names)
    if (!length(policy$operations)) {
      next
    }
    for (item in policy$operations) {
      stopifnot(identical(item$exclude_parameters, 'key'))
      excluded <- excluded + 1L
      corrections <- corrections + !is.null(item$security_correction)
    }
    # The pinned files end with operations. Keep original YAML sequences.
    previous <- readLines(old)
    at <- match('operations:', previous)
    lines <- readLines(path)
    place <- match('operations: {}', lines)
    lines[place] <- paste(previous[at:length(previous)], collapse = '\n')
    writeLines(lines, path)
    stopifnot(identical(yaml::read_yaml(path)$operations, policy$operations))
    files <- files + 1L
  }
  stopifnot(
    length(services) == 17L,
    names_checked == 79L,
    files == 15L,
    excluded == 76L,
    corrections == 12L
  )
  generate <- function(mode) {
    specmill::generate_client(root, config = 'specmill.yml', mode = mode)
  }
  plan <- generate('plan')
  stopifnot(!length(plan$diagnostics))
  generate('apply')
  stopifnot(file.copy(smoke, file.path(root, 'tests/smoke.R')))
  generate('check')
  run <- client_tests(root, lib)
  tab <- endpoint_results(root, run$results, 79L)
  cat('test seconds', run$seconds, '\n')
  utils::write.csv(tab, file.path(work, 'endpoints.csv'), row.names = FALSE)
  again <- generate('apply')
  stopifnot(
    all(vapply(again$files, function(f) f$action == 'unchanged', logical(1))),
    identical(readLines(smoke), readLines(file.path(root, 'tests/smoke.R')))
  )
  cat('79 matching names, 76 key exclusions and 12 security corrections.\n')
}

if (sys.nframe() == 0L) {
  args <- commandArgs(TRUE)
  stopifnot(length(args) == 2L)
  check_aqs_policy(args[1], args[2])
}
