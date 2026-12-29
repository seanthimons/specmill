config_fields <- function(x, allowed, label) {
  if (
    !is.list(x) ||
      inherits(x, 'specmill_sequence') ||
      (length(x) && (is.null(names(x)) || !all(nzchar(names(x)))))
  ) {
    stop(label, ' must be a map')
  }
  unknown <- setdiff(names(x), allowed)
  if (length(unknown)) {
    stop(label, ': unknown field ', paste(unknown, collapse = ', '))
  }
  invisible(x)
}

config_string <- function(x, label) {
  if (!is.character(x) || length(x) != 1L || is.na(x) || !nzchar(x)) {
    stop(label, ' must be a nonempty string')
  }
  x
}

config_sequence <- function(x, label) {
  if (!inherits(x, 'specmill_sequence')) {
    stop(label, ' must be a sequence')
  }
  vapply(x, config_string, character(1), label = label)
}

# Path exclusions may be method-qualified: 'POST ^/api/thing/?$'.
exclusion_parts <- function(entry) {
  m <- stringr::str_match(
    entry,
    '^(GET|POST|PUT|PATCH|DELETE|HEAD|OPTIONS|TRACE)\\s+(.+)$'
  )
  if (is.na(m[1L])) {
    list(method = NA_character_, pattern = entry)
  } else {
    list(method = m[2L], pattern = m[3L])
  }
}

exclusion_matches <- function(entry, path, method) {
  parts <- exclusion_parts(entry)
  (is.na(parts$method) || identical(parts$method, method)) &&
    stringr::str_detect(path, parts$pattern)
}

config_regexes <- function(x, label, qualified = FALSE) {
  patterns <- config_sequence(x, label)
  for (pattern in patterns) {
    check <- if (qualified) exclusion_parts(pattern)$pattern else pattern
    tryCatch(stringr::str_detect('', check), error = function(e) {
      stop(label, ': invalid regex ', pattern)
    })
  }
  patterns
}

read_config_yaml <- function(path) {
  # The parser handles aliases and duplicate keys; warnings are errors so an
  # executable/unknown tag cannot be silently converted to an ordinary string.
  withCallingHandlers(
    yaml::yaml.load_file(
      path,
      eval.expr = FALSE,
      merge.precedence = 'override',
      handlers = list(
        expr = function(...) stop('Executable YAML tags are forbidden'),
        seq = function(x) structure(x, class = 'specmill_sequence')
      )
    ),
    warning = function(w) stop(conditionMessage(w), call. = FALSE)
  )
}

config_data <- function(x) if (is.list(x)) lapply(x, config_data) else x

# Fixed contracts are keyed by wrapper name (RDS, legacy) or by `METHOD /path`,
# which survives renaming the wrapper (#207). A key naming both is ambiguous.
fixed_contract <- function(service, operation) {
  by_name <- service$contracts[[operation$name]]
  by_route <- service$contracts[[operation$key]]
  if (!is.null(by_name) && !is.null(by_route)) {
    stop(
      'Duplicate fixed contract for ',
      operation$key,
      ' and ',
      operation$name
    )
  }
  by_name %or% by_route
}

read_service_operations <- function(service) {
  parsed <- read_operations(
    service$files,
    service[['policy']] %or% list(),
    service[['format']]
  )
  mapped <- character()
  retained <- character()
  known <- vapply(
    c(parsed$operations, parsed$unsupported_operations),
    `[[`,
    character(1),
    'id'
  )
  for (record in parsed$inventory) {
    if (record$status != 'unsupported' || record$id %in% known) {
      next
    }
    settings <- merge_settings(
      service$defaults %or% list(),
      service$operations[[record$key]] %or% list()
    )
    if (!identical(settings$implementation, 'existing')) {
      next
    }
    name <- service[['policy']]$names[[record$key]]
    if (is.null(name)) {
      stop(
        'Retained unsupported operation requires an explicit name: ',
        record$id
      )
    }
    operation <- c(
      record,
      list(
        name = name,
        parameters = list(),
        body = NULL,
        body_required = FALSE,
        summary = name
      )
    )
    configure_operation(operation, service)
    parsed$operations[[name]] <- operation
    retained <- c(retained, record$id)
  }
  for (operation in parsed$unsupported_operations) {
    settings <- merge_settings(
      service$defaults %or% list(),
      service$operations[[operation$key]] %or% list()
    )
    if (!all(c('inputs', 'request') %in% names(settings))) {
      next
    }
    # Complete mappings own the public facade and helper serialization. Schema
    # limitations remain in the inventory; malformed metadata never reaches here.
    configure_operation(operation, service)
    request <- settings[['request']]$arguments
    if (!length(request)) {
      stop('Explicit mapping requires helper arguments: ', operation$id)
    }
    parsed$operations[[operation$name]] <- operation
    if (identical(settings$implementation, 'existing')) {
      retained <- c(retained, operation$id)
    } else {
      mapped <- c(mapped, operation$id)
    }
  }
  parsed$mapping_diagnostics <- Filter(
    function(x) x$id %in% mapped,
    parsed$diagnostics
  )
  parsed$diagnostics <- Filter(
    function(x) !x$id %in% c(mapped, retained),
    parsed$diagnostics
  )
  parsed$retained_diagnostics <- Filter(
    function(x) x$id %in% retained,
    parsed$inventory
  )
  parsed$inventory <- lapply(parsed$inventory, function(x) {
    if (x$id %in% mapped) {
      x$status <- 'client-mapped'
    }
    if (x$id %in% retained) {
      x$status <- 'retained-unsupported'
    }
    x
  })
  parsed
}

#' Load and validate a YAML project
#'
#' Resolve local schemas and service policies from an explicit client root without generating output.
#'
#' @param root Explicit existing client root directory.
#' @param config Project YAML path relative to root. Defaults to specmill.yml.
#' @param callbacks Explicit environment containing named development callbacks.
#' @param absent_overrides `"error"` (default) or `"warn"`; see \code{\link{generate_client}}.
#' @return A list containing named services, input file paths, normalized root, package name, and optional formatter policy. Each service contains resolved schema files and validated generation policy.
#' @details Paths inside project and service YAML resolve against root. Services require unique IDs, local schema selectors, and a client helper name. Unknown fields, invalid types, unsafe paths, executable YAML tags, unresolved callbacks, and invalid selectors fail. callback_files are fingerprinted inputs, not sourced scripts.
#' @section Shared parameter policy:
#'   A project can name a reviewed YAML catalogue with `parameters_file`.
#'   Its path is relative to `root` and is tracked among the generation inputs.
#'   See [share parameter descriptions](https://seanthimons.github.io/specmill/articles/maintenance.html#share-parameter-descriptions).
#' @seealso [Step-by-step guide](https://seanthimons.github.io/specmill/articles/configuration.html).
#' @export
load_project <- function(
  root,
  config = 'specmill.yml',
  callbacks = new.env(parent = emptyenv()),
  absent_overrides = c('error', 'warn')
) {
  absent_overrides <- match.arg(absent_overrides)
  root <- normalizePath(root, winslash = '/', mustWork = TRUE)
  if (!is.environment(callbacks)) {
    stop('callbacks must be an explicit environment')
  }
  project_file <- project_path(root, config_string(config, 'config'))
  project <- read_config_yaml(project_file)
  config_fields(
    project,
    c(
      'config_version',
      'automatic_tests',
      'services',
      'package',
      'formatter',
      'callback_files',
      'parameters_file',
      'sitrep',
      'authentication',
      'selection',
      'helper',
      'documentation',
      'defaults',
      'validation'
    ),
    'project'
  )
  if (
    'automatic_tests' %in%
      names(project) &&
      !isTRUE(project$automatic_tests) &&
      !isFALSE(project$automatic_tests)
  ) {
    stop('project automatic_tests must be true or false')
  }
  project_selection <- project$selection %or% list()
  config_fields(project_selection, c('methods', 'exclude'), 'project selection')
  project_methods <- if ('methods' %in% names(project_selection)) {
    config_sequence(project_selection$methods, 'project methods')
  } else {
    c('GET', 'POST', 'PUT', 'PATCH', 'DELETE', 'HEAD', 'OPTIONS', 'TRACE')
  }
  if (
    !all(
      project_methods %in%
        c('GET', 'POST', 'PUT', 'PATCH', 'DELETE', 'HEAD', 'OPTIONS', 'TRACE')
    )
  ) {
    stop('Invalid project HTTP method')
  }
  project_exclude <- if ('exclude' %in% names(project_selection)) {
    config_regexes(
      project_selection$exclude,
      'project path exclusions',
      qualified = TRUE
    )
  } else {
    character()
  }
  project_defaults <- project$defaults %or% list()
  validate_settings(project_defaults, 'project defaults', callbacks)
  if (any(c('name', 'file') %in% names(project_defaults))) {
    stop('Set name and file in service configuration, not project defaults')
  }
  if (!is.null(project$helper)) {
    config_string(project$helper, 'project helper')
  }
  if (
    !is.null(project$documentation) &&
      (!is.logical(project$documentation) ||
        length(project$documentation) != 1L ||
        is.na(project$documentation))
  ) {
    stop('project documentation must be true or false')
  }
  if (!is.null(project$authentication)) {
    config_fields(
      project$authentication,
      names(project$authentication),
      'authentication'
    )
    for (credential in names(project$authentication)) {
      envvar <- project$authentication[[credential]]
      if (is.list(envvar)) {
        validate_oauth_credential(envvar, credential)
        next
      }
      config_string(envvar, 'credential environment variable')
      if (!grepl('^[A-Za-z_][A-Za-z0-9_]*$', envvar)) {
        stop('Invalid credential environment variable')
      }
    }
  }
  if (!is.null(project$formatter)) {
    config_fields(project$formatter, c('name', 'version'), 'formatter')
    if (!identical(project$formatter$name, 'air')) {
      stop('Supported formatter is air')
    }
    config_string(project$formatter$version, 'formatter version')
  }
  if (!identical(project$config_version, 1L)) {
    stop('Unsupported config_version; expected 1')
  }
  service_files <- config_sequence(project$services, 'services')
  if (!length(service_files) || anyDuplicated(service_files)) {
    stop('services must contain distinct service files')
  }
  package <- project$package
  if (is.null(package) && file.exists(file.path(root, 'DESCRIPTION'))) {
    package <- unname(read.dcf(file.path(root, 'DESCRIPTION'))[1L, 'Package'])
  }
  if (!is.null(package)) {
    config_string(package, 'package')
  }
  if (!is.null(project$sitrep)) {
    validate_sitrep(project$sitrep)
    if (is.null(package) || !grepl('^[A-Za-z][A-Za-z0-9.]*$', package) ||
        endsWith(package, '.')) {
      stop('sitrep requires a valid package name')
    }
    description <- file.path(root, 'DESCRIPTION')
    if (file.exists(description) &&
        !identical(package, unname(read.dcf(description)[1L, 'Package']))) {
      stop('sitrep package name conflicts with DESCRIPTION')
    }
  }
  inputs <- c(project_file)
  parameter_rules <- list()
  if ('parameters_file' %in% names(project)) {
    parameter_rules <- read_parameter_rules(root, project$parameters_file)
    inputs <- c(inputs, project_path(root, project$parameters_file))
  }
  if (!is.null(project$callback_files)) {
    callback_files <- config_sequence(project$callback_files, 'callback_files')
    inputs <- c(
      inputs,
      vapply(
        callback_files,
        function(path) project_path(root, path),
        character(1)
      )
    )
    if (!all(file.exists(inputs))) stop('Missing callback input file')
  }
  entries <- do.call(
    c,
    lapply(service_files, function(file) {
      path <- project_path(root, file)
      inputs <<- c(inputs, path)
      expand_api_configuration(read_config_yaml(path), file, callbacks)
    })
  )
  api_files <- unique(vapply(
    Filter(function(x) !is.null(x$api), entries),
    function(x) paste(x$api, x$file),
    character(1)
  ))
  api_names <- sub(' .*', '', api_files)
  if (anyDuplicated(api_names)) {
    stop('Duplicate API name')
  }
  services <- lapply(entries, function(entry) {
    file <- entry$file
    service <- entry$service
    config_fields(
      service,
      c(
        'id',
        'authentication',
        'schemas',
        'format',
        'selection',
        'helper',
        'names',
        'hooks',
        'hook_callback',
        'policy_version',
        'contracts',
        'contracts_file',
        'response_fixture',
        'prepare',
        'documentation',
        'defaults',
        'operations',
        'hook_config',
        'deferral',
        'testing'
      ),
      file
    )
    id <- config_string(service$id, paste(file, 'id'))
    if (!is.null(service$authentication)) {
      config_fields(
        service$authentication,
        names(service$authentication),
        'service authentication'
      )
      for (credential in service$authentication) {
        config_string(credential, 'credential reference')
        if (!credential %in% names(project$authentication)) {
          stop('Unknown project credential: ', credential)
        }
      }
    }
    config_fields(
      service$schemas,
      c('files', 'patterns', 'exclude', 'origin'),
      paste(id, 'schemas')
    )
    # Reviewed download origin: resolves relative schema servers only.
    origin <- service$schemas$origin
    if (!is.null(origin) && !valid_server_url(origin)) {
      stop(
        id,
        ': schemas origin must be an absolute HTTP(S) URL without ',
        'credentials, query, or fragment'
      )
    }
    schema_files <- character()
    if ('files' %in% names(service$schemas)) {
      literal <- config_sequence(service$schemas$files, 'schema files')
      schema_files <- vapply(
        literal,
        function(x) project_path(root, x),
        character(1)
      )
      if (!all(file.exists(schema_files))) stop(id, ': missing schema file')
    }
    if ('patterns' %in% names(service$schemas)) {
      patterns <- config_sequence(service$schemas$patterns, 'schema patterns')
      for (pattern in patterns) {
        matches <- Sys.glob(project_path(root, pattern))
        if (!length(matches)) {
          stop(id, ': schema pattern matched nothing: ', pattern)
        }
        relative <- substring(gsub('\\\\', '/', matches), nchar(root) + 2L)
        schema_files <- c(
          schema_files,
          vapply(relative, function(x) project_path(root, x), character(1))
        )
      }
    }
    if ('exclude' %in% names(service$schemas)) {
      excluded <- config_regexes(service$schemas$exclude, 'schema exclusions')
      for (pattern in excluded) {
        schema_files <- schema_files[
          !stringr::str_detect(basename(schema_files), pattern)
        ]
      }
    }
    schema_files <- sort(unique(schema_files), method = 'radix')
    if (!length(schema_files)) {
      stop(id, ': no schemas selected')
    }
    format <- service[['format']]
    if (!is.null(format)) {
      config_string(format, paste(id, 'format'))
    }
    reference_inputs <- unlist(
      lapply(schema_files, function(path) {
        selected <- resolve_importer(path, format)
        selected$importer$references(path)
      }),
      use.names = FALSE
    )
    inputs <<- c(inputs, schema_files, reference_inputs)
    selection <- service$selection %or% list()
    config_fields(
      selection,
      c('methods', 'exclude', 'include', 'unclaimed'),
      paste(id, 'selection')
    )
    include <- if ('include' %in% names(selection)) {
      config_sequence(selection$include, 'operation allowlist')
    } else {
      NULL
    }
    unclaimed <- isTRUE(selection$unclaimed)
    if ('unclaimed' %in% names(selection)) {
      if (
        !is.logical(selection$unclaimed) ||
          length(selection$unclaimed) != 1L ||
          is.na(selection$unclaimed)
      ) {
        stop(id, ': selection.unclaimed must be true or false')
      }
      if (unclaimed && !is.null(include)) {
        stop(id, ': selection.unclaimed cannot be combined with include')
      }
    }
    methods <- if ('methods' %in% names(selection)) {
      config_sequence(selection$methods, 'methods')
    } else {
      c('GET', 'POST', 'PUT', 'PATCH', 'DELETE', 'HEAD', 'OPTIONS', 'TRACE')
    }
    if (
      !all(
        methods %in%
          c('GET', 'POST', 'PUT', 'PATCH', 'DELETE', 'HEAD', 'OPTIONS', 'TRACE')
      )
    ) {
      stop(id, ': invalid HTTP method')
    }
    exclude <- if ('exclude' %in% names(selection)) {
      config_regexes(selection$exclude, 'path exclusions', qualified = TRUE)
    } else {
      character()
    }
    helper <- config_string(
      service$helper %or% project$helper,
      paste(id, 'helper')
    )
    if (!identical(make.names(helper), helper)) {
      stop(id, ': helper must be an R function name')
    }
    names <- service$names %or% list()
    defaults <- merge_settings(project_defaults, service$defaults %or% list())
    overrides <- service$operations %or% list()
    validate_settings(defaults, paste(id, 'defaults'), callbacks)
    if (!is.null(defaults$request$pagination)) {
      stop(id, ': request.pagination belongs under operations, not defaults')
    }
    for (field in intersect(
      c(
        'exclude_parameters',
        'routes',
        'body',
        'security_correction',
        'body_media_correction',
        'preserve_visibility',
        'async',
        'private_params',
        'post_result_null',
        'cache',
        'pre_params',
        'post_params',
        'post_response_scope',
        'post_params_source',
        'result_formatter',
        'result_order',
        'response_correction',
        'duplicate_response',
        'request_body_correction',
        'opaque_body',
        'fields',
        'query_document',
        'path_parameters_correction',
        'normalize_inputs',
        'validate_inputs',
        'defer_inputs'
      ),
      names(defaults)
    )) {
      stop(id, ': ', field, ' belongs under operations, not defaults')
    }
    if (!is.null(defaults$batch$input)) {
      stop(id, ': batch.input belongs under operations, not defaults')
    }
    if (!is.null(defaults$batch$metadata)) {
      stop(id, ': batch.metadata belongs under operations, not defaults')
    }
    if ('warning' %in% names(defaults$batch)) {
      stop(id, ': batch.warning belongs under operations, not defaults')
    }
    if ('fallback_warning' %in% names(defaults$batch)) {
      stop(
        id,
        ': batch.fallback_warning belongs under operations, not defaults'
      )
    }
    if ('metadata' %in% names(defaults$pagination)) {
      stop(id, ': pagination.metadata belongs under operations, not defaults')
    }
    config_fields(overrides, names(overrides), 'operations')
    for (key in names(overrides)) {
      validate_settings(overrides[[key]], key, callbacks)
      if (!is.null(overrides[[key]]$name)) {
        if (
          !is.null(names[[key]]) &&
            !identical(names[[key]], overrides[[key]]$name)
        ) {
          stop('Conflicting name overrides for ', key)
        }
        names[[key]] <- overrides[[key]]$name
      }
    }
    config_fields(names, names(names), paste(id, 'names'))
    for (name in names) {
      if (!identical(make.names(config_string(name, 'wrapper name')), name)) {
        stop('Invalid wrapper name')
      }
    }
    hook_callback <- service$hook_callback %or% 'run_hook'
    config_string(hook_callback, 'hook_callback')
    if (!identical(make.names(hook_callback), hook_callback)) {
      stop('Invalid hook callback name')
    }
    hooks <- service$hooks %or% list()
    if ('hook_config' %in% names(service)) {
      if ('hooks' %in% names(service)) {
        stop('Use hooks or hook_config, not both')
      }
      hook_file <- project_path(
        root,
        config_string(service$hook_config, 'hook_config')
      )
      declarations <- read_config_yaml(hook_file)
      inputs <<- c(inputs, hook_file)
      hooks <- lapply(declarations, function(x) {
        x[intersect(
          names(x),
          c('pre_request', 'post_response', 'post_combine')
        )]
      })
      hooks <- Filter(function(x) length(x) > 0L, hooks)
    }
    config_fields(hooks, names(hooks), 'hooks')
    for (hook in hooks) {
      config_fields(
        hook,
        c('pre_request', 'post_response', 'post_combine'),
        'hook stages'
      )
      for (chain in hook) {
        config_sequence(chain, 'hook chain')
      }
    }
    prepare <- NULL
    if (
      'documentation' %in%
        names(service) &&
        (!is.logical(service$documentation) ||
          length(service$documentation) != 1L ||
          is.na(service$documentation))
    ) {
      stop('documentation must be true or false')
    }
    if ('prepare' %in% names(service)) {
      name <- config_string(service$prepare, 'prepare callback')
      if (
        !exists(name, envir = callbacks, mode = 'function', inherits = FALSE)
      ) {
        stop('Unresolved callback: ', name)
      }
      prepare <- get(name, envir = callbacks, inherits = FALSE)
    }
    deferral_codes <- character()
    if ('deferral' %in% names(service)) {
      config_fields(service$deferral, 'automatic', paste(id, 'deferral'))
      deferral_codes <- config_sequence(
        service$deferral$automatic,
        'automatic deferral codes'
      )
      if (
        !length(deferral_codes) ||
          !all(grepl('^[a-z][a-z0-9_]*$', deferral_codes)) ||
          'unclassified_error' %in% deferral_codes
      ) {
        stop(id, ': automatic deferral needs specific diagnostic codes')
      }
    }
    if (
      is.list(service$testing) &&
        !is.null(service$contracts_file) &&
        identical(service$testing$file, service$contracts_file)
    ) {
      stop(id, ': testing file must differ from contracts_file')
    }
    testing <- if (!is.null(service$testing)) {
      read_testing_policy(root, service$testing, id)
    }
    if (!is.null(testing$file)) {
      inputs <<- c(inputs, project_path(root, testing$file))
    }
    contracts <- config_data(service[['contracts']]) %or% list()
    config_fields(contracts, names(contracts), 'contracts')
    if (!is.null(service$contracts_file)) {
      relative <- config_string(service$contracts_file, 'contracts_file')
      fixture_path <- project_path(root, relative)
      if (!grepl('^tests/testthat/.+\\.(rds|ya?ml|json)$', relative)) {
        stop(
          'contracts_file must be an RDS, YAML or JSON fixture inside tests/testthat/'
        )
      }
      fixed <- if (grepl('\\.rds$', relative)) {
        readRDS(fixture_path)
      } else {
        # JSON is a YAML subset, so one reader serves both text formats.
        yaml::yaml.load_file(
          fixture_path,
          eval.expr = FALSE,
          handlers = list(expr = function(...) {
            stop('Executable YAML tags are forbidden')
          })
        )
      }
      config_fields(fixed, names(fixed), 'fixed contracts')
      if (length(intersect(names(fixed), names(contracts)))) {
        stop('Duplicate fixed contract')
      }
      for (name in names(fixed)) {
        validate_fixed_contract(fixed[[name]])
      }
      contracts <- c(contracts, fixed)
      inputs <<- c(inputs, fixture_path)
    }
    list(
      id = id,
      policy_file = file,
      parameter_rules = parameter_rules_for_service(
        parameter_rules,
        entry$api %or% package %or% 'default',
        id
      ),
      setting_sources = parameter_setting_sources(
        config,
        project_defaults,
        entry
      ),
      authentication = service$authentication,
      files = schema_files,
      format = format,
      helper = helper,
      hooks = hooks,
      hook_config = service$hook_config,
      hook_callback = hook_callback,
      policy = list(
        service = id,
        origin = origin,
        methods = intersect(
          intersect(project_methods, entry$methods %or% project_methods),
          methods
        ),
        exclude = union(union(project_exclude, entry$exclude), exclude),
        project_methods = project_methods,
        project_exclude = project_exclude,
        api = entry$api,
        api_methods = entry$methods,
        api_exclude = entry$exclude,
        include = include,
        unclaimed = unclaimed,
        names = names,
        override_keys = names(overrides),
        absent_override_mode = absent_overrides,
        body_media = defaults[['body_media']],
        text_encoding = defaults$text_encoding,
        text_encoding_overrides = lapply(overrides, function(x) {
          x$text_encoding
        }),
        body_media_overrides = lapply(overrides, function(x) x[['body_media']]),
        body_media_corrections = lapply(overrides, function(x) {
          x$body_media_correction
        }),
        duplicate_response_overrides = lapply(overrides, function(x) {
          x$duplicate_response
        }),
        response_corrections = lapply(overrides, function(x) {
          x$response_correction
        }),
        opaque_bodies = lapply(overrides, function(x) x$opaque_body),
        graphql_path = defaults$graphql_path,
        graphql_fields = lapply(overrides, function(x) x[['fields']]),
        graphql_documents = lapply(overrides, function(x) x$query_document),
        request_body_corrections = lapply(overrides, function(x) {
          x$request_body_correction
        }),
        path_parameters_corrections = lapply(overrides, function(x) {
          x$path_parameters_correction
        }),
        query_array_style = defaults$query_array_style,
        query_array_style_overrides = lapply(
          overrides,
          function(x) x$query_array_style
        ),
        exclude_parameters_overrides = Filter(
          length,
          lapply(overrides, function(x) x$exclude_parameters)
        )
      ),
      policy_version = service$policy_version %or% '1',
      deferral_codes = deferral_codes,
      package = package,
      prepare = prepare,
      callbacks = callbacks,
      documentation = service$documentation %or% project$documentation,
      defaults = defaults,
      operations = overrides,
      contracts = contracts,
      contracts_file = service$contracts_file,
      response_fixture = config_data(service$response_fixture),
      testing = testing
    )
  })
  ids <- vapply(services, `[[`, character(1), 'id')
  if (anyDuplicated(ids)) {
    stop('Duplicate service ID')
  }
  testing_files <- unlist(lapply(services, function(x) x$testing$file))
  if (anyDuplicated(testing_files)) {
    stop('Services must not share a testing file')
  }
  # An include-free `unclaimed` service skips operations that another service
  # on the same server selects through include or operations.
  servers <- if (
    any(vapply(services, function(x) isTRUE(x$policy$unclaimed), logical(1)))
  ) {
    lapply(services, function(x) {
      urls <- unique(unlist(
        lapply(x$files, importer_servers),
        use.names = FALSE
      ))
      origin_servers(urls, x$policy$origin)
    })
  }
  for (i in seq_along(services)) {
    if (!isTRUE(services[[i]]$policy$unclaimed)) {
      next
    }
    claims <- character()
    for (j in setdiff(seq_along(services), i)) {
      other <- services[[j]]
      if (!length(intersect(servers[[i]], servers[[j]]))) {
        next
      }
      keys <- union(other$policy$include, names(other$operations))
      keys <- setdiff(keys, names(claims))
      claims[keys] <- other$id
    }
    services[[i]]$policy$claimed <- claims
  }
  for (i in seq_along(services)) {
    service <- services[[i]]
    hook_route <- function(settings) {
      arguments <- settings[['request']]$arguments
      any(vapply(
        arguments[intersect(names(arguments), c('endpoint', 'method'))],
        function(binding) {
          identical(unlist(binding$from, use.names = FALSE)[1L], 'hook_state')
        },
        logical(1)
      ))
    }
    settings <- lapply(service$operations, function(x) {
      merge_settings(service$defaults, x)
    })
    declared <- Filter(function(x) length(x[['routes']]), settings)
    if (
      !length(declared) &&
        !any(vapply(
          c(list(service$defaults), settings),
          hook_route,
          logical(1)
        ))
    ) {
      next
    }
    parsed <- read_operations(
      service$files,
      service[['policy']],
      service[['format']]
    )
    for (operation in Filter(
      function(x) x$status != 'excluded',
      parsed$inventory
    )) {
      effective <- settings[[operation$key]] %or% service$defaults
      if (hook_route(effective) && !length(effective[['routes']])) {
        warning(
          operation$id,
          ': hook-bound endpoint or method has no declared routes',
          call. = FALSE
        )
      }
    }
    # Resolve only reviewed route targets; selection need not generate their wrappers.
    for (key in names(declared)) {
      keyed <- Filter(function(x) x$key == key, parsed$inventory)
      if (!length(keyed)) {
        # read_operations() already warned about the absent operation.
        if (identical(absent_overrides, 'warn')) {
          next
        }
        stop(
          service$id,
          ': routes require a known operation: ',
          key
        )
      }
      read_route <- function(file, route_key) {
        policy <- service[['policy']]
        policy$include <- route_key
        policy$claimed <- NULL
        policy$methods <- strsplit(route_key, ' ', fixed = TRUE)[[1L]][1L]
        policy[['exclude']] <- character()
        policy$names <- list()
        policy$override_keys <- character()
        for (field in c(
          'body_media_overrides',
          'body_media_corrections',
          'response_corrections',
          'request_body_corrections',
          'opaque_bodies',
          'graphql_fields',
          'graphql_documents',
          'path_parameters_corrections',
          'text_encoding_overrides',
          'query_array_style_overrides',
          'exclude_parameters_overrides'
        )) {
          policy[[field]] <- policy[[field]][intersect(
            names(policy[[field]]),
            route_key
          )]
        }
        target <- tryCatch(
          read_operations(file, policy, service[['format']]),
          error = function(e) {
            stop(
              service$id,
              ': unknown or unparseable route: ',
              basename(file),
              ' ',
              route_key,
              '; ',
              conditionMessage(e),
              call. = FALSE
            )
          }
        )
        records <- c(target$operations, target$unsupported_operations)
        if (length(records) != 1L) {
          stop(
            service$id,
            ': unknown or unparseable route: ',
            basename(file),
            ' ',
            route_key
          )
        }
        record <- records[[1L]]
        target_settings <- merge_settings(
          service$defaults,
          service$operations[[route_key]] %or% list()
        )
        list(
          source = substring(record$source, nchar(root) + 2L),
          source_hash = record$source_hash,
          key = record$key,
          helper = target_settings$helper %or% service$helper,
          server = record$server,
          server_resolver = if (!is.null(target_settings$server)) {
            list(
              name = target_settings$server$resolver,
              key = target_settings$server$key %or% service$id,
              relative = record$server_relative
            )
          },
          body_media = if (is.null(record$body)) NULL else record$body_media,
          text_encoding = record$text_encoding
        )
      }
      routes <- list(read_route(keyed[[1L]]$source, key))
      references <- config_sequence(
        declared[[key]][['routes']],
        paste(key, 'routes')
      )
      for (reference in references) {
        schema <- sub(
          ' (GET|POST|PUT|PATCH|DELETE|HEAD|OPTIONS|TRACE) /.*$',
          '',
          reference
        )
        route_key <- substring(reference, nchar(schema) + 2L)
        files <- if (grepl('[/\\\\]', schema)) {
          intersect(service$files, project_path(root, schema))
        } else {
          service$files[basename(service$files) == schema]
        }
        if (length(files) != 1L) {
          stop(
            service$id,
            ': route schema must identify one loaded service file: ',
            schema
          )
        }
        route <- read_route(files[[1L]], route_key)
        for (field in c('helper', 'server', 'body_media', 'text_encoding')) {
          actual <- route[[field]]
          expected <- routes[[1L]][[field]]
          if (field == 'server' && !is.null(route$server_resolver)) {
            actual <- list(
              resolver = route$server_resolver,
              url = route$server$url
            )
            expected <- list(
              resolver = routes[[1L]]$server_resolver,
              url = routes[[1L]]$server$url
            )
          }
          if (
            (field == 'server' &&
              is.null(route$server_resolver) &&
              is.null(route$server$url)) ||
              !identical(actual, expected)
          ) {
            stop(
              service$id,
              ': route ',
              reference,
              ' disagrees with ',
              key,
              ' ',
              field
            )
          }
        }
        routes[[length(routes) + 1L]] <- route
      }
      services[[i]][['policy']][['routes_overrides']][[key]] <- routes
    }
  }
  list(
    services = stats::setNames(services, ids),
    inputs = unique(inputs),
    parameter_rules = parameter_rules,
    root = root,
    package = package,
    formatter = project$formatter,
    automatic_tests = isTRUE(project$automatic_tests),
    authentication = project$authentication,
    sitrep = project$sitrep,
    validation = schema_validation_policy(project$validation %or% TRUE)
  )
}

# Resolve rooted relative server URLs against a reviewed origin, matching
# effective_server(), so services compare the hosts they actually call.
origin_servers <- function(urls, origin) {
  if (is.null(origin) || !requireNamespace('httr2', quietly = TRUE)) {
    return(urls)
  }
  vapply(
    urls,
    function(url) {
      if (!startsWith(url, '/')) {
        return(url)
      }
      resolved <- httr2::url_build(httr2::url_parse(url, base_url = origin))
      sub('(?<=.)/+$', '', resolved, perl = TRUE)
    },
    character(1),
    USE.NAMES = FALSE
  )
}

# A reviewed OAuth credential: environment-variable and function names only,
# never a client secret or token value.
validate_oauth_credential <- function(credential, label) {
  config_fields(credential, 'oauth', paste(label, 'authentication'))
  oauth <- credential$oauth
  config_fields(
    oauth,
    c('client_id', 'redirect_uri', 'scopes', 'discovery'),
    paste(label, 'oauth')
  )
  client_id <- config_string(oauth$client_id, paste(label, 'oauth client_id'))
  if (!grepl('^[A-Za-z_][A-Za-z0-9_]*$', client_id)) {
    stop(label, ': oauth client_id must name an environment variable')
  }
  if (!is.null(oauth$redirect_uri)) {
    redirect <- config_string(oauth$redirect_uri, paste(label, 'redirect_uri'))
    loopback <- '^http://(localhost|127[.]0[.]0[.]1|\\[::1\\]):[0-9]+(/[^?#]*)?$'
    if (!grepl(loopback, redirect)) {
      stop(
        label,
        ': oauth redirect_uri must be a loopback http URL with a port'
      )
    }
  }
  if (!is.null(oauth$scopes)) {
    for (scope in config_sequence(oauth$scopes, paste(label, 'oauth scopes'))) {
      config_string(scope, paste(label, 'oauth scope'))
    }
  }
  if (!is.null(oauth$discovery)) {
    discovery <- config_string(oauth$discovery, paste(label, 'oauth discovery'))
    if (!identical(make.names(discovery), discovery)) {
      stop(label, ': oauth discovery must be an R function name')
    }
  }
  invisible(credential)
}
