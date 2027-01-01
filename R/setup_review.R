# Suggest the same snake-case names as an explicit path preview. Keep the
# public names unchanged until the author chooses how to resolve a collision.
setup_path_names <- function(operations) {
  options <- validate_naming_options('path', NULL)
  route <- vapply(operations, function(x) grepl('^[A-Z]+ /', x$key), logical(1))
  records <- lapply(operations[route], function(op) {
    op$method <- sub(' .*', '', op$key)
    op$path <- sub('^[^ ]+ ', '', op$key)
    op$raw <- path_operation_name(op$method, op$path, options, op$api)
    op
  })
  snake <- function(name) make.names(configuration_case(name, 'snake_case'))
  choices <- rep(NA_character_, length(operations))
  if (length(records)) {
    resolved <- resolve_path_name_collisions(records, options, snake)
    choices[route] <- vapply(
      resolved$records,
      function(x) snake(x$raw),
      character(1)
    )
  }
  choices
}

# New OpenAPI projects get an editable default. Previewing an existing project
# carries forward its setting, including the absence of an opt-in.
setup_review <- function(root, proposal, automatic_tests) {
  if (is.null(automatic_tests)) {
    if (file.exists(file.path(root, 'specmill.yml'))) {
      automatic_tests <- read_config_yaml(project_path(root, 'specmill.yml'))[[
        'automatic_tests'
      ]]
    } else if (
      proposal$default_automatic_tests &&
        !file.exists(file.path(root, 'DESCRIPTION'))
    ) {
      automatic_tests <- TRUE
    }
  }
  if (!is.null(automatic_tests)) {
    if (!isTRUE(automatic_tests) && !isFALSE(automatic_tests)) {
      stop('automatic_tests must be true or false')
    }
    proposal$files[['specmill.yml']] <- paste(
      proposal$files[['specmill.yml']],
      '# Generate offline testthat cases. Set false to opt out.',
      paste0('automatic_tests: ', if (automatic_tests) 'true' else 'false'),
      sep = '\n'
    )
  }
  proposal$automatic_tests <- isTRUE(automatic_tests)
  proposal$blockers <- Filter(
    function(d) {
      d$code %in% c('name_collision', 'group_collision', 'unsupported')
    },
    proposal$diagnostics
  )
  proposal$optional <- Filter(
    function(d) {
      !d$code %in% c('name_collision', 'group_collision', 'unsupported')
    },
    proposal$diagnostics
  )
  proposal$next_steps <- c(
    'Rscript dev/generate.R --plan',
    'Rscript dev/generate.R',
    'Rscript dev/generate.R --check',
    if (proposal$automatic_tests) {
      "testthat::test_local('.', filter = '^automatic-')"
    }
  )
  proposal
}

apply_initialization <- function(root, files, proposal) {
  # Request helpers are already formatted before their baselines are captured.
  scripts <- c('R/api_options.R', 'dev/init.R', 'dev/generate.R')
  files[scripts] <- format_output(root, files[scripts])
  result <- apply_files(root, files, mode = 'apply')
  attr(result, 'configuration') <- proposal
  if (interactive()) {
    cli::cli_alert_success(
      'Client created. Review the YAML in the client directory.'
    )
    cat(proposal$next_steps, sep = '\n')
  }
  result
}

print_automatic_cases <- function(cases) {
  if (!NROW(cases)) {
    return(invisible(NULL))
  }
  planned <- !is.na(cases$test) & is.na(cases$shared_with)
  cat('Automatic offline cases (', sum(planned), ')\n', sep = '')
  for (i in which(!is.na(cases$reason))) {
    cat(
      '  ',
      cases$policy_file[i],
      if (cases$layer[i] == 'hooks') {
        ' / testing.file / '
      } else if (is.na(cases$wrapper[i])) {
        ' / selection.include / '
      } else {
        ' / operations / '
      },
      cases$route[i],
      ' [',
      cases$layer[i],
      ' ',
      cases$case[i],
      '] ',
      cases$reason[i],
      '\n',
      sep = ''
    )
  }
  if (any(planned)) {
    cat(
      "After apply, run testthat::test_local('.', filter = '^automatic-') in the client.\n"
    )
  }
  invisible(NULL)
}

print_setup_review <- function(proposal) {
  if (length(proposal$blockers)) {
    cat('Resolve before generation\n')
    for (item in proposal$blockers) {
      if (item$code == 'name_collision') {
        cat(
          '  ',
          item$file,
          ' / ',
          item$field,
          ' / ',
          item$key,
          ' / choose a distinct public name',
          if (length(item$suggestion)) paste0(' such as ', item$suggestion),
          '\n',
          sep = ''
        )
      } else if (item$code == 'group_collision') {
        cat(
          '  apis/',
          item$api %or% item$key,
          '.yml / review tag groups or set group_by = "none".\n',
          sep = ''
        )
      } else {
        cat(
          '  ',
          if (length(item$file)) paste0(item$file, ' / selection.include / '),
          item$key,
          ' ',
          item$source_location,
          ' ',
          item$message,
          ' ',
          item$guidance,
          '\n',
          sep = ''
        )
      }
    }
  }
  if (length(proposal$optional)) {
    cat('Optional review\n')
    for (item in proposal$optional) {
      cat('  ', item$key, ' ', item$message, '\n', sep = '')
    }
  }
  if (proposal$automatic_tests) {
    cat('Offline testthat cases enabled in specmill.yml (automatic_tests).\n')
  }
}
