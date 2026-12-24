sitrep_checks_file <- 'R/sitrep_checks.R'

# Literal aliases and lowercase .r files can also mask an exported function.
check_sitrep_name <- function(root, package, operations, previous) {
  name <- paste0(package, '_sitrep')
  conflict <- function() {
    stop('Client sitrep name collision: ', name, '. Supply a distinct name.')
  }
  if (tolower(name) %in% tolower(operations)) {
    conflict()
  }
  extension <- project_path(root, sitrep_checks_file)
  private <- '.sitrep_checks'
  reject <- function() {
    stop(
      'Reserve R/sitrep_checks.R for one private .sitrep_checks <- function() definition'
    )
  }
  if (
    private %in%
      tolower(operations) ||
      tolower(sitrep_checks_file) %in% tolower(names(previous))
  ) {
    reject()
  }
  found <- FALSE
  path <- file.path(root, 'R', 'api_sitrep.R')
  for (file in tools::list_files_with_type(file.path(root, 'R'), 'code')) {
    if (
      identical(tolower(file), tolower(extension)) &&
        !identical(file, extension)
    ) {
      reject()
    }
    if (
      identical(file, path) &&
        'specmill sitrep' %in% previous[['R/api_sitrep.R']]$operations
    ) {
      next
    }
    text <- readLines(file, warn = FALSE)
    if (
      !any(grepl(name, text, fixed = TRUE) | grepl(private, text, fixed = TRUE))
    ) {
      next
    }
    for (expr in parse(file, keep.source = FALSE)) {
      binding <- definition_name(expr)
      if (
        tg_call_name(expr) %in%
          c('assign', 'delayedAssign', '<-', '=', '<<-') &&
          length(expr) > 1L &&
          is.character(expr[[2L]])
      ) {
        binding <- expr[[2L]]
      }
      if (identical(binding, name)) {
        conflict()
      }
      if (identical(binding, private)) {
        if (
          found ||
            !identical(file, extension) ||
            !identical(definition_name(expr), private) ||
            !identical(tg_call_name(expr[[3L]]), 'function') ||
            length(expr[[3L]][[2L]])
        ) {
          reject()
        }
        found <- TRUE
      }
    }
  }
  if (file.exists(extension) && !found) {
    reject()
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

# A client may have edited the transport after initialization. Compare the
# function itself, ignoring formatting, without sourcing client code. Companion
# functions live outside the transport and need not match.
sitrep_verified_transport <- function(definition) {
  transport <- sitrep_transport(definition)
  if (is.null(transport)) {
    return(NULL)
  }
  server <- definition$expr[[2L]]$server
  if (!is.call(server) || !'url' %in% names(server)) {
    return(NULL)
  }
  url <- server[['url']]
  if (!is.null(url) && !is.character(url)) {
    return(NULL)
  }
  expected <- request_helper_substitute(
    request_helper_template(),
    list(
      helper = definition$function_name,
      base_url = url,
      base_url_override = transport$override,
      dry_run = transport$dry_env
    )
  )
  expr <- parse(text = expected, keep.source = FALSE)[[1L]][[3L]]
  if (identical(expr, definition$expr)) transport
}

# curl normalizes abbreviated IPv4 and expanded IPv6. An IPv4-mapped
# address can still have either dotted or hexadecimal spelling.
sitrep_local_target <- function(url) {
  host <- base::tolower(base::sub('[.]$', '', curl::curl_parse_url(url)$host))
  base::grepl('(^|[.])localhost$|[.]local$|^(0|127)[.]|^169[.]254[.]', host) ||
    base::grepl('^\\[(::1?\\]|fe[89ab][0-9a-f]:)', host) ||
    base::grepl(
      '^\\[::(ffff:)?((0|127|169[.]254)[.]|([0-9a-f]{1,2}|7f[0-9a-f]{2}|a9fe):|[0-9a-f]{1,4}\\])',
      host
    )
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
    result$local_only <- sitrep_local_target(urls[[1L]])
    result$source <- if (is.null(transport$override)) 'default' else 'override'
  }
  result
}

sitrep_transports <- function(project, operations, definitions) {
  helpers <- unique(vapply(
    operations,
    function(op) {
      service <- project$services[[op$service]]
      service$operations[[op$key]]$helper %or%
        service$defaults$helper %or%
        service$helper
    },
    character(1)
  ))
  lapply(definitions[helpers], sitrep_verified_transport)
}

render_sitrep <- function(
  project,
  operations,
  definitions,
  transports = sitrep_transports(project, operations, definitions)
) {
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
    probes = Map(
      function(probe, id) {
        sitrep_probe_spec(probe, project, operations, transports, id)
      },
      project$sitrep$probes,
      names(project$sitrep$probes)
    )
  )
  template <- file_text(system.file(
    'templates/sitrep.R',
    package = 'specmill',
    mustWork = TRUE
  ))
  template <- sub(
    'LOCAL_TARGET',
    paste(deparse(sitrep_local_target), collapse = '\n  '),
    template,
    fixed = TRUE
  )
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
  local <- file_text(system.file(
    'templates/sitrep-local.R',
    package = 'specmill',
    mustWork = TRUE
  ))
  template <- sub('# LOCAL_CHECKS', local, template, fixed = TRUE)
  template <- gsub('CLIENT_PREFIX', project$package, template, fixed = TRUE)
  trim_line_ends(sub(
    'SITREP_SETTINGS',
    r_literal(settings),
    template,
    fixed = TRUE
  ))
}
