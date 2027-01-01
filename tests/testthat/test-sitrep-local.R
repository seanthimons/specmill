test_that('author checks are scaffolded once outside generated ownership', {
  root <- withr::local_tempdir()
  sitrep_client(root)
  local <- file.path(root, 'R/sitrep_checks.R')
  writes <- function(plan) {
    vapply(
      Filter(function(x) x$action == 'write', plan$files),
      `[[`,
      character(1),
      'file'
    )
  }
  expect_true('R/sitrep_checks.R' %in% writes(sitrep_generate(root, 'plan')))
  expect_false(file.exists(local))
  sitrep_generate(root)
  expect_true(file.exists(local))
  manifest <- jsonlite::read_json(file.path(root, '.specmill/manifest.json'))
  expect_false('R/sitrep_checks.R' %in% names(manifest$files))
  runtime <- sitrep_runtime(root)
  expect_identical(runtime$.sitrep_checks(), list())
  capture.output({
    report <- runtime$Sample.Client_sitrep()
  })
  expect_equal(nrow(report$local_checks), 0L)
  expect_false(any(grepl(
    'sitrep_checks',
    readLines(file.path(root, 'NAMESPACE'))
  )))
  author <- c(
    '# client code',
    '.sitrep_checks <- function() list(mine = function() list(flag = TRUE))'
  )
  writeLines(author, local)
  expect_false('R/sitrep_checks.R' %in% writes(sitrep_generate(root)))
  sitrep_generate(root, 'check')
  specmill::configure_lifecycle(root, 'apply')
  specmill::apply_files(
    root,
    list('R/client_lifecycle.R' = '# older template'),
    mode = 'apply'
  )
  specmill::configure_lifecycle(root, 'apply')
  cat(
    '# Client transport edit\n',
    file = file.path(root, 'R/api_request.R'),
    append = TRUE
  )
  specmill::generate_client(
    root,
    config = 'specmill.yml',
    mode = 'apply',
    validation = FALSE,
    artifacts = 'documentation'
  )
  sitrep_generate(root)
  sitrep_generate(root, 'check')
  expect_identical(readLines(local), author)
  capture.output({
    report <- sitrep_runtime(root)$Sample.Client_sitrep()
  })
  expect_identical(report$local_checks$id, 'local.mine')
  expect_identical(report$local_checks$outcome, 'pass')
  suppressMessages(specmill::generate_client(
    root,
    config = 'specmill.yml',
    mode = 'apply',
    prune = 'all',
    confirm = TRUE
  ))
  expect_identical(readLines(local), author)
})

test_that('existing files and unrelated private definitions block generation before writes', {
  root <- withr::local_tempdir()
  sitrep_client(root)
  for (file in c('sitrep_checks.R', 'SITREP_CHECKS.r', 'unrelated.R')) {
    path <- file.path(root, 'R', file)
    writeLines(
      if (file == 'unrelated.R') {
        '.sitrep_checks <- function() list()'
      } else {
        'mine <- TRUE'
      },
      path
    )
    before <- parameter_hashes(root)
    expect_error(sitrep_generate(root), 'sitrep_checks', fixed = TRUE)
    expect_identical(parameter_hashes(root), before)
    unlink(path)
  }
  file <- file.path(root, 'R/sitrep_checks.R')
  writeLines('.sitrep_checks <- function(argument) argument', file)
  expect_error(sitrep_generate(root, 'plan'), 'sitrep_checks', fixed = TRUE)
  expect_identical(
    readLines(file),
    '.sitrep_checks <- function(argument) argument'
  )
})

test_that('installed local database and environment checks resolve on each call without leaking data', {
  root <- withr::local_tempdir()
  sitrep_client(root)
  sitrep_generate(root)
  author <- c(
    'database_path <- function() getOption("local.database")',
    '.sitrep_checks <- function() list(',
    '  database = function() list(file = database_path()),',
    '  extra = function() list(env = "EXTRA_CREDENTIAL")',
    ')'
  )
  writeLines(author, file.path(root, 'R/sitrep_checks.R'))
  sitrep_generate(root)
  sitrep_generate(root, 'check')
  result <- callr::r(
    function() {
      stopifnot(!requireNamespace('specmill', quietly = TRUE))
      library(Sample.Client)
      stopifnot(!'.sitrep_checks' %in% getNamespaceExports('Sample.Client'))
      Sys.unsetenv('EXTRA_CREDENTIAL')
      options(local.database = NULL)
      capture.output({
        unset <- Sample.Client_sitrep()
      })
      path <- file.path(tempdir(), 'private-sentinel.sqlite')
      options(local.database = path)
      capture.output({
        missing <- Sample.Client_sitrep()
      })
      Sys.setenv(EXTRA_CREDENTIAL = 'secret-sentinel')
      writeBin(as.raw(1:12), path)
      log <- tempfile()
      lines <- capture.output({
        present <- Sample.Client_sitrep(log_file = log)
      })
      stopifnot(identical(lines, readLines(log)))
      visible <- capture.output({
        local <- Sample.Client_sitrep(show_paths = TRUE)
      })
      if (.Platform$OS.type == 'unix') {
        Sys.chmod(path, mode = '0000')
        if (file.access(path, 4L) != 0L) {
          capture.output({
            unreadable <- Sample.Client_sitrep()
          })
          stopifnot(
            identical(unreadable$local_checks$outcome, c('unreadable', 'set')),
            identical(unreadable$local_checks$size_bytes[[1L]], 12)
          )
        }
        Sys.chmod(path, mode = '0600')
      }
      options(local.database = tempdir())
      capture.output({
        directory <- Sample.Client_sitrep()
      })
      list(
        unset = unset,
        missing = missing,
        present = present,
        lines = lines,
        visible = visible,
        path = path,
        local = local,
        directory = directory
      )
    },
    libpath = standalone_library(root)
  )
  expect_identical(result$unset$local_checks$outcome, c('unset', 'unset'))
  expect_identical(result$missing$local_checks$outcome, c('missing', 'unset'))
  expect_identical(result$present$local_checks$outcome, c('readable', 'set'))
  expect_identical(result$present$local_checks$size_bytes, c(12, NA_real_))
  expect_identical(
    result$directory$local_checks$outcome,
    c('unreadable', 'set')
  )
  expect_false(any(grepl(
    'private-sentinel|secret-sentinel',
    c(
      result$lines,
      deparse(result$unset),
      deparse(result$missing),
      deparse(result$present)
    )
  )))
  expect_true(any(grepl('12 bytes', result$lines, fixed = TRUE)))
  expect_true(any(grepl(result$path, result$visible, fixed = TRUE)))
  expect_identical(
    result$local$local_checks$path,
    c(result$path, NA_character_)
  )
  expect_false(any(grepl(
    'secret-sentinel',
    c(result$visible, deparse(result$local))
  )))
})

test_that('invalid and failing local checks cannot replace service results or leak conditions', {
  root <- withr::local_tempdir()
  sitrep_client(root)
  sitrep_generate(root)
  runtime <- sitrep_runtime(root)
  runtime$.sitrep_checks <- function() {
    cat('secret-sentinel')
    # jarl-ignore duplicated_arguments: Both duplicate author checks must be rejected.
    list(
      broken = function() {
        cat('secret-sentinel')
        message('secret-sentinel')
        warning('secret-sentinel')
        stop('secret-sentinel')
      },
      bad = function() list(message = 'secret-sentinel'),
      service.Sample.Client = function() stop('should not run'),
      duplicate = function() stop('should not run'),
      duplicate = function() stop('should not run'),
      non_function = 'secret-sentinel',
      wrong = function() list(env = c('A', 'secret-sentinel')),
      url = function() {
        list(file = 'https://user:secret-sentinel@example.invalid/')
      },
      later = function() list(flag = FALSE)
    )
  }
  log <- withr::local_tempfile()
  lines <- capture.output({
    report <- runtime$Sample.Client_sitrep(log_file = log)
  })
  expect_identical(report$checks$id, 'service.Sample.Client')
  expect_identical(lines, readLines(log))
  expect_false(any(grepl('secret-sentinel', c(lines, deparse(report)))))
  local <- report$local_checks
  expect_identical(local$outcome, c('error', rep('invalid', 7L), 'fail'))
  expect_false(anyDuplicated(local$id) > 0L)
  expect_match(local$reason[[1L]], 'failed')
  expect_match(local$reason[[2L]], 'result')
  expect_match(local$reason[[3L]], 'Reserved')
  expect_true(all(grepl('Duplicate', local$reason[4:5])))
  expect_identical(tail(local$id, 1), 'local.later')
  expect_error(runtime$Sample.Client_sitrep(show_paths = NA), 'show_paths')
  expect_error(
    runtime$Sample.Client_sitrep(log_file = log, show_paths = TRUE),
    'log_file'
  )
  expect_identical(readLines(log), lines)
  runtime$.sitrep_checks <- function() stop('secret-sentinel')
  lines <- capture.output({
    report <- runtime$Sample.Client_sitrep()
  })
  expect_identical(report$local_checks$outcome, 'error')
  expect_false(any(grepl('secret-sentinel', c(lines, deparse(report)))))
})

test_that('late file creation does not overwrite or remove author code on rollback or recovery', {
  # The caller and apply_files() can spell the same root differently on Windows.
  root <- file.path(withr::local_tempdir(), '.')
  dir.create(file.path(root, 'R'))
  scaffold <- 'R/sitrep_checks.R'
  path <- file.path(root, scaffold)
  author <- '# Added during apply'
  desired <- list(
    'R/generated.R' = 'x <- TRUE',
    'R/sitrep_checks.R' = 'mine <- FALSE'
  )
  attr(desired, 'create_only') <- scaffold
  context <- new.env(parent = asNamespace('specmill'))
  resolve <- getFromNamespace('project_path', 'specmill')
  journals <- getFromNamespace('recovery_journals', 'specmill')
  created <- FALSE
  context$project_path <- function(root, relative) {
    destination <- resolve(root, relative)
    if (identical(relative, scaffold) && length(journals(root))) {
      writeLines(author, destination)
      created <<- TRUE
    }
    destination
  }
  apply <- specmill::apply_files
  environment(apply) <- context
  expect_error(
    apply(root, desired, mode = 'apply'),
    'sitrep_checks',
    fixed = TRUE
  )
  expect_true(created)
  expect_identical(readLines(path), author)
  expect_false(file.exists(file.path(root, 'R/generated.R')))
  specmill::recover_client(root, 'apply')
  expect_identical(readLines(path), author)
})

test_that('named empty paths, database URIs and standard error are handled privately', {
  root <- withr::local_tempdir()
  sitrep_client(root)
  sitrep_generate(root)
  runtime <- sitrep_runtime(root)
  runtime$.sitrep_checks <- function() {
    list(
      named_empty = function() list(file = c(db = '')),
      named_missing = function() list(file = c(db = NA_character_)),
      uri = function() list(file = 'file:/tmp/db?key=private-sentinel'),
      dsn = function() list(file = 'DSN=client;PWD=private-sentinel'),
      caught = function() {
        cat('private-sentinel', file = stderr())
        try(stop('private-sentinel'))
        list(flag = TRUE)
      }
    )
  }
  messages <- capture.output(
    {
      lines <- capture.output({
        report <- runtime$Sample.Client_sitrep(show_paths = TRUE)
      })
      cat('restored', file = stderr())
    },
    type = 'message'
  )
  expect_identical(messages, 'restored')
  expect_false(any(grepl('private-sentinel', c(lines, deparse(report)))))
  expect_identical(
    report$local_checks$outcome,
    c('unset', 'unset', 'invalid', 'invalid', 'pass')
  )
  expect_true(all(is.na(report$local_checks$path)))
  conflict <- file.path(root, 'R/zz-extra.R')
  writeLines('".sitrep_checks" <- function() list()', conflict)
  expect_error(sitrep_generate(root), 'sitrep_checks', fixed = TRUE)
  expect_identical(readLines(conflict), '".sitrep_checks" <- function() list()')
})
