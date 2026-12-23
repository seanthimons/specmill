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

test_that('the default report is offline, scoped, and safe to share in every representation', {
  root <- withr::local_tempdir()
  sitrep_client(root)
  config <- file.path(root, 'specmill.yml')
  cat(
    'authentication: {key: SAMPLE_SITREP_KEY, other: SAMPLE_OTHER}\n',
    file = config,
    append = TRUE
  )
  sitrep_generate(root)
  runtime <- sitrep_runtime(root)
  expect_true(
    'export(Sample.Client_sitrep)' %in% readLines(file.path(root, 'NAMESPACE'))
  )
  expect_false('sitrep' %in% names(runtime))
  withr::local_envvar(c(
    SAMPLE_SITREP_KEY = 'private-sentinel',
    SAMPLE_OTHER = NA,
    SAMPLE_CLIENT_DRY_RUN = 'yes',
    UNRELATED_SENTINEL = 'private-sentinel'
  ))
  withr::local_options(list(
    sample_client.request = NULL,
    sample_client.dry_run = NULL,
    sample_client.run_verbose = TRUE
  ))
  withr::local_dir(withr::local_tempdir())
  before <- list.files(all.files = TRUE)
  lines <- capture.output(result <- withVisible(runtime$Sample.Client_sitrep()))
  report <- result$value
  expect_false(result$visible)
  expect_identical(list.files(all.files = TRUE), before)
  expect_identical(
    report$credentials,
    data.frame(
      variable = c('SAMPLE_OTHER', 'SAMPLE_SITREP_KEY'),
      set = c(FALSE, TRUE)
    )
  )
  expect_true(report$dry_run && report$verbose)
  expect_identical(report$checks$target, 'default')
  expect_identical(report$checks$id, 'service.Sample.Client')
  expect_identical(report$checks$outcome, 'skipped')
  expect_identical(report$checks$reason, 'No approved probe')
  expect_true(
    is.na(report$checks$http_status) && is.na(report$checks$elapsed_ms)
  )
  expect_false(any(grepl(
    'private|default.invalid|UNRELATED_SENTINEL',
    c(lines, deparse(report))
  )))
  options(
    sample_client.request = list(
      base_url = 'https://private-sentinel.invalid/api'
    )
  )
  runtime$Sample.Client_dry_run(FALSE)
  log <- file.path(getwd(), 'private-sentinel.log')
  lines <- capture.output(
    report <- runtime$Sample.Client_sitrep(online = TRUE, log_file = log)
  )
  expect_false(report$dry_run)
  expect_identical(report$checks$target, 'override')
  expect_identical(lines, readLines(log))
  expect_false(any(grepl('private-sentinel', c(lines, deparse(report)))))
  options(
    sample_client.request = list(
      base_url = 'https://user:private-sentinel@host/'
    )
  )
  capture.output(report <- runtime$Sample.Client_sitrep())
  expect_identical(report$checks$target, 'unresolved')
  expect_error(runtime$Sample.Client_sitrep(online = NA), 'TRUE or FALSE')
  expect_error(runtime$Sample.Client_sitrep(log_file = ''), 'nonempty path')
})

test_that('a sitrep is explicit for existing projects and never replaces a client function', {
  root <- withr::local_tempdir()
  sitrep_client(root, url = NULL)
  config <- file.path(root, 'specmill.yml')
  text <- readLines(config)
  writeLines(text[!grepl('^sitrep:', text)], config)
  existing <- file.path(root, 'R/diagnostics.R')
  writeLines('Sample.Client_sitrep <- function() "client owned"', existing)
  sitrep_generate(root)
  expect_false(file.exists(file.path(root, 'R/api_sitrep.R')))
  writeLines(text, config)
  expect_error(sitrep_generate(root), 'sitrep name collision')
  expect_identical(
    readLines(existing),
    'Sample.Client_sitrep <- function() "client owned"'
  )
  unlink(existing)
  alias <- file.path(root, 'R/zzz.r')
  writeLines('Sample.Client_sitrep <- identity', alias)
  expect_error(sitrep_generate(root, 'plan'), 'sitrep name collision')
  unlink(alias)
  sitrep_generate(root)
  sitrep_generate(root, 'check')
  capture.output(report <- sitrep_runtime(root)$Sample.Client_sitrep())
  expect_identical(report$checks$target, 'unresolved')
  service <- file.path(root, 'apis/default.yml')
  writeLines(
    sub(
      'GET /items: list_items',
      'GET /items: Sample.Client_sitrep',
      readLines(service),
      fixed = TRUE
    ),
    service
  )
  expect_error(sitrep_generate(root, 'plan'), 'sitrep name collision')
})

test_that('adoption reads the actual helper prefix and never assumes a custom target', {
  root <- withr::local_tempdir()
  sitrep_client(root)
  helper <- file.path(root, 'R/api_request.R')
  writeLines(
    gsub(
      'SAMPLE_CLIENT_DRY_RUN',
      'LEGACY_NATIVE_DRY_RUN',
      readLines(helper),
      fixed = TRUE
    ),
    helper
  )
  withr::local_options(list(
    legacy_native.request = list(base_url = 'https://example.invalid/v:0/path'),
    legacy_native.run_verbose = TRUE,
    legacy_native.dry_run = TRUE,
    sample_client.request = NULL,
    sample_client.run_verbose = FALSE,
    sample_client.dry_run = FALSE
  ))
  sitrep_generate(root)
  capture.output(report <- sitrep_runtime(root)$Sample.Client_sitrep())
  expect_true(report$dry_run && report$verbose)
  expect_identical(report$checks$target, 'override')
  writeLines('api_request <- function(...) NULL', helper)
  options(sample_client.request = list(base_url = 'https://example.invalid'))
  sitrep_generate(root)
  capture.output(report <- sitrep_runtime(root)$Sample.Client_sitrep())
  expect_identical(report$checks$target, 'unresolved')
  expect_true(is.na(report$dry_run))
})
