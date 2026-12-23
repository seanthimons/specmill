# Literal aliases and lowercase .r files can also mask an exported function.
check_sitrep_name <- function(root, package, operations, previous) {
  name <- paste0(package, '_sitrep')
  conflict <- function() {
    stop('Client sitrep name collision: ', name, '. Supply a distinct name.')
  }
  if (tolower(name) %in% tolower(operations)) {
    conflict()
  }
  path <- file.path(root, 'R', 'api_sitrep.R')
  for (file in tools::list_files_with_type(file.path(root, 'R'), 'code')) {
    if (
      identical(file, path) &&
        'specmill sitrep' %in% previous[['R/api_sitrep.R']]$operations
    ) {
      next
    }
    if (!any(grepl(name, readLines(file, warn = FALSE), fixed = TRUE))) {
      next
    }
    for (expr in parse(file, keep.source = FALSE)) {
      if (
        identical(definition_name(expr), name) ||
          (tg_call_name(expr) %in%
            c('assign', 'delayedAssign') &&
            length(expr) > 1L &&
            identical(expr[[2L]], name))
      ) {
        conflict()
      }
    }
  }
}

# Read only literal settings from a known helper, never execute client code.
sitrep_transport <- function(definition) {
  body <- definition$expr[[3L]]
  if (!is.call(body)) {
    return(NULL)
  }
  setting <- function(name) {
    matches <- Filter(
      function(expr) {
        is.call(expr) &&
          identical(expr[[1L]], as.name('<-')) &&
          identical(expr[[2L]], as.name(name))
      },
      as.list(body)
    )
    if (length(matches) == 1L) matches[[1L]][[3L]] else NA
  }
  prefix <- setting('option_prefix')
  variable <- tryCatch(prefix[[2L]][[4L]], error = function(e) NULL)
  if (
    !is.character(variable) ||
      !grepl('^[A-Za-z0-9_]+_DRY_RUN$', variable) ||
      !identical(
        prefix,
        substitute(
          base::tolower(base::sub('_DRY_RUN$', '', key)),
          list(key = variable)
        )
      )
  ) {
    return(NULL)
  }
  override <- setting('base_url_override')
  if (!is.null(override) && !valid_server_url(override)) {
    return(NULL)
  }
  list(dry_env = variable, override = override)
}

sitrep_service <- function(service, operations, definitions) {
  settings <- lapply(operations, function(op) {
    merge_settings(service$defaults, service$operations[[op$key]] %or% list())
  })
  helpers <- unique(vapply(
    settings,
    function(x) x$helper %or% service$helper,
    character(1)
  ))
  if (!length(helpers)) {
    helpers <- service$helper
  }
  transports <- unique(lapply(helpers, function(name) {
    sitrep_transport(definitions[[name]])
  }))
  result <- list(
    dry_env = NA_character_,
    source = 'unresolved',
    runtime = FALSE
  )
  if (length(transports) != 1L || is.null(transports[[1L]])) {
    return(result)
  }
  transport <- transports[[1L]]
  result$dry_env <- transport$dry_env
  if (any(vapply(settings, function(x) !is.null(x[['request']]), logical(1)))) {
    return(result)
  }
  result$runtime <- TRUE
  urls <- unique(lapply(operations, function(op) {
    if (is.null(op$server_resolver)) transport$override %or% op$server$url
  }))
  if (length(urls) == 1L && valid_server_url(urls[[1L]])) {
    result$source <- if (is.null(transport$override)) 'default' else 'override'
  }
  result
}

render_sitrep <- function(project, operations, definitions) {
  variables <- vapply(
    project$authentication,
    function(x) {
      if (is.character(x)) x else x$oauth$client_id
    },
    character(1)
  )
  variables <- c(
    variables,
    unlist(
      lapply(operations, function(op) {
        lapply(op$parameters, function(p) p$public_env)
      }),
      use.names = FALSE
    )
  )
  services <- lapply(
    project$services,
    function(service) {
      selected <- Filter(
        function(op) identical(op$service, service$id),
        operations
      )
      c(
        list(api = service$policy$api %or% project$package),
        sitrep_service(service, selected, definitions)
      )
    }
  )
  # Only reviewed identifiers can be shown, never free-form labels or URLs.
  if (any(!grepl('^[A-Za-z0-9_.-]+$', names(services)))) {
    stop(
      'sitrep requires simple service IDs using letters, digits, dot, dash or underscore'
    )
  }
  settings <- list(
    credentials = sort(unique(unname(variables)), method = 'radix'),
    services = services,
    probes = lapply(
      project$sitrep$probes,
      sitrep_probe_spec,
      project = project,
      operations = operations,
      definitions = definitions
    )
  )
  template <- file_text(system.file(
    'templates/sitrep.R',
    package = 'specmill',
    mustWork = TRUE
  ))
  if (length(settings$probes)) {
    probes <- file_text(system.file(
      'templates/sitrep-probes.R',
      package = 'specmill',
      mustWork = TRUE
    ))
    template <- sub('# APPROVED_PROBES', probes, template, fixed = TRUE)
  } else {
    template <- sub('  # APPROVED_PROBES\n', '', template, fixed = TRUE)
  }
  template <- gsub('CLIENT_PREFIX', project$package, template, fixed = TRUE)
  sub('SITREP_SETTINGS', r_literal(settings), template, fixed = TRUE)
}
