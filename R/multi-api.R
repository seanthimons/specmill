multi_api_proposal <- function(
  root,
  apis,
  package,
  naming,
  group_by,
  name_case = 'asis',
  reviewed_names = list(),
  companions = character(),
  naming_options = NULL
) {
  required <- c('schema', 'api', 'base_url', 'include')
  if (
    !all(required %in% names(apis)) ||
      !is.logical(apis$include) ||
      anyNA(apis$include)
  ) {
    stop('Supply a reviewed API catalogue')
  }
  apis <- apis[apis$include, , drop = FALSE]
  if (
    !nrow(apis) ||
      anyNA(apis$api) ||
      anyDuplicated(apis$api) ||
      !all(grepl('^[a-z][a-z0-9_]*$', apis$api))
  ) {
    stop('Included APIs require distinct valid names')
  }
  if (
    anyNA(apis$base_url) ||
      !all(grepl('^https?://[^/]+', apis$base_url)) ||
      any(grepl('[{}]', apis$base_url))
  ) {
    stop('Every included API requires an absolute base URL')
  }
  files <- list()
  helpers <- list()
  services <- character()
  authentication <- setNames(list(), character())
  operations <- probe_inputs <- list()
  default_automatic_tests <- FALSE
  diagnostics <- list()
  for (i in seq_len(nrow(apis))) {
    api <- apis$api[[i]]
    schema <- project_path(root, apis$schema[[i]])
    prefix <- paste0(api, ' ')
    reviewed_ids <- names(reviewed_names)
    if (is.null(reviewed_ids)) {
      reviewed_ids <- character()
    }
    api_reviewed <- reviewed_names[startsWith(reviewed_ids, prefix)]
    names(api_reviewed) <- substring(names(api_reviewed), nchar(prefix) + 1L)
    proposal <- configuration_proposal(
      schema,
      package,
      naming,
      group_by,
      name_case,
      api_reviewed,
      naming_options = naming_options,
      api = api
    )
    default_automatic_tests <- default_automatic_tests ||
      proposal$default_automatic_tests
    probe_inputs[[api]] <- proposal$probe_inputs[[1L]]
    probe_inputs[[api]]$override <- apis$base_url[[i]]
    # One lookup checks a format override and names the protocol companions.
    source_companions <- resolve_importer(
      schema,
      if ('format' %in% names(apis) && nzchar(apis$format[[i]])) {
        apis$format[[i]]
      }
    )$importer$companions
    project <- yaml::yaml.load(proposal$files[['specmill.yml']])
    local_auth <- project$authentication
    credentials <- if (length(local_auth)) {
      setNames(
        paste(api, names(local_auth), sep = '.'),
        names(local_auth)
      )
    } else {
      setNames(character(), character())
    }
    for (scheme in names(local_auth)) {
      authentication[[credentials[[scheme]]]] <- toupper(paste(
        configuration_words(package),
        api,
        configuration_words(scheme),
        sep = '_'
      ))
    }
    source_file <- grep(
      importer_artifact_pattern(),
      names(proposal$files),
      value = TRUE
    )
    schema_file <- paste0('schema/', api, '.', tools::file_ext(source_file))
    files[[schema_file]] <- proposal$files[[source_file]]
    helper <- paste0(api, '_request')
    scaffold <- request_helper_scaffold(
      helper,
      apis$base_url[[i]],
      apis$base_url[[i]],
      dry_run_env(package),
      union(companions, source_companions)
    )
    helpers[[paste0('R/', helper, '.R')]] <- scaffold$code
    helpers[[paste0(
      '.specmill/helpers/',
      helper,
      '.json'
    )]] <- scaffold$provenance
    api_groups <- list()
    for (file in grep('^apis/', names(proposal$files), value = TRUE)) {
      text <- proposal$files[[file]]
      # Reuse the commented single-schema scaffold, changing only identities.
      text <- gsub(source_file, schema_file, text, fixed = TRUE)
      config <- yaml::yaml.load(text, handlers = list(seq = function(x) x))
      id <- paste(api, config$id, sep = '_')
      text <- sub('(?m)^id: [^\n]+', paste0('id: ', id), text, perl = TRUE)
      for (key in names(config$names)) {
        old <- config$names[[key]]
        reviewed <- api_reviewed[[key]]
        # Path naming already builds the API head into the name (see
        # path_naming_head()), so it must not be prefixed a second time.
        new <- reviewed %or%
          if (identical(naming, 'path')) {
            old
          } else {
            configuration_case(paste(api, old, sep = '_'), name_case)
          }
        if (!identical(make.names(new), new) || new == '...') {
          stop('Invalid reviewed operation name: ', paste(api, key))
        }
        text <- sub(
          paste0('  ', key, ': ', old, '\n'),
          paste0('  ', key, ': ', new, '\n'),
          text,
          fixed = TRUE
        )
      }
      if (!is.null(config$defaults$file)) {
        text <- gsub(
          config$defaults$file,
          paste0('R/', id, '.R'),
          text,
          fixed = TRUE
        )
      }
      for (protocol in importer_protocol_companions(source_companions)) {
        text <- gsub(
          paste0('api_request_', protocol, '_'),
          paste0(helper, '_', protocol, '_'),
          text,
          fixed = TRUE
        )
      }
      group <- yaml::yaml.load(text, handlers = list(seq = function(x) x))
      group$id <- NULL
      group$schemas <- NULL
      api_groups[[id]] <- group
    }
    api_config <- list(
      api = api,
      schemas = list(
        files = list(schema_file),
        patterns = list(),
        exclude = list()
      ),
      selection = project$selection,
      helper = helper,
      authentication = as.list(credentials),
      defaults = setNames(list(), character()),
      groups = api_groups
    )
    destination <- paste0('apis/', api, '.yml')
    if ('format' %in% names(apis) && nzchar(apis$format[[i]])) {
      api_config$format <- apis$format[[i]]
    }
    files[[destination]] <- api_configuration_text(api_config)
    services <- c(services, destination)
    for (op in proposal$operations) {
      op$name <- api_reviewed[[op$key]] %or%
        if (identical(naming, 'path')) {
          op$name
        } else {
          configuration_case(paste(api, op$name, sep = '_'), name_case)
        }
      op$api <- api
      operations[[length(operations) + 1L]] <- op
    }
    for (diagnostic in Filter(
      function(x) x$code != 'name_collision',
      proposal$diagnostics
    )) {
      diagnostic$api <- api
      diagnostics[[length(diagnostics) + 1L]] <- diagnostic
    }
  }
  # Keep project-level comments and defaults from the standard scaffold.
  first_project <- proposal$files[['specmill.yml']]
  root_config <- yaml::yaml.load(
    first_project,
    handlers = list(seq = function(x) x)
  )
  root_config$services <- as.list(services)
  root_config$authentication <- authentication
  files[['specmill.yml']] <- paste(
    '# One API configuration file per schema; endpoint tag groups are nested inside.',
    '# Package-wide settings; API and group filters can only narrow selection.',
    '# Authentication keys are API-name.scheme-name; values are environment variable names.',
    '# Never put tokens here. Share an environment variable only when explicitly intended.',
    sub('\n$', '', yaml::as.yaml(root_config)),
    sep = '\n'
  )
  diagnostics <- c(
    diagnostics,
    configuration_name_diagnostics(operations, package)
  )
  list(
    files = files,
    default_automatic_tests = default_automatic_tests,
    helpers = helpers,
    probe_inputs = probe_inputs,
    operations = operations,
    diagnostics = diagnostics
  )
}

initialize_apis <- function(
  root,
  apis,
  package,
  title,
  author,
  license,
  naming,
  group_by,
  name_case,
  companions = character(),
  naming_options = NULL,
  approve_probes = character(),
  automatic_tests = NULL
) {
  if (file.exists(file.path(root, 'DESCRIPTION'))) {
    stop('Multi-API initialization requires a new package directory')
  }
  proposal <- multi_api_proposal(
    root,
    apis,
    package,
    naming,
    group_by,
    name_case,
    companions = companions,
    naming_options = naming_options
  )
  proposal <- configure_probe_review(
    proposal,
    package,
    root,
    NULL,
    approve_probes
  )
  proposal <- setup_review(root, proposal, automatic_tests)
  first <- apis[apis$include, , drop = FALSE][1L, ]
  stage <- tempfile('multi-api-initialization-')
  on.exit(unlink(stage, recursive = TRUE), add = TRUE)
  initialize_client(
    stage,
    project_path(root, first$schema),
    package,
    title,
    author,
    license,
    first$base_url,
    naming,
    group_by,
    name_case,
    companions,
    automatic_tests = FALSE
  )
  metadata <- c(
    'DESCRIPTION',
    'NAMESPACE',
    'LICENSE',
    '.Rbuildignore',
    'R/api_options.R'
  )
  metadata <- metadata[file.exists(file.path(stage, metadata))]
  files <- c(
    proposal$files,
    proposal$helpers,
    setNames(lapply(file.path(stage, metadata), file_text), metadata)
  )
  script_apis <- apis[apis$include, , drop = FALSE]
  script_apis$schema <- vapply(
    script_apis$api,
    function(api) {
      grep(paste0('^schema/', api, '[.]'), names(proposal$files), value = TRUE)
    },
    character(1)
  )
  files <- c(
    files,
    initialization_scripts(
      script_apis,
      list(
        package = package,
        title = title,
        author = author,
        license = license,
        naming = naming,
        group_by = group_by,
        name_case = name_case,
        companions = companions,
        naming_options = naming_options,
        approve_probes = approve_probes,
        automatic_tests = if (proposal$default_automatic_tests) {
          proposal$automatic_tests
        } else {
          automatic_tests
        }
      )
    )
  )
  files[['.Rbuildignore']] <- paste(
    files[['.Rbuildignore']],
    '^specmill-apis\\.yml$',
    '^build\\.R$',
    '^.*\\.(json|ya?ml)$',
    sep = '\n'
  )
  conflicts <- names(files)[file.exists(file.path(root, names(files)))]
  if (length(conflicts)) {
    stop(
      'Initialization conflicts with existing files: ',
      paste(conflicts, collapse = ', ')
    )
  }
  result <- apply_files(root, files, mode = 'apply')
  setup_result(result, proposal)
}
