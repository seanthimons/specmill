# Read the literal the client helper actually uses, without running client code.
# A custom or dynamic transport has no known offline target.
sitrep_helper_override <- function(definition) {
  assignments <- Filter(
    function(expr) {
      is.call(expr) &&
        identical(expr[[1L]], as.name('<-')) &&
        identical(expr[[2L]], as.name('base_url_override'))
    },
    as.list(definition$expr[[3L]])
  )
  if (length(assignments) != 1L) {
    return(NA_character_)
  }
  value <- assignments[[1L]][[3L]]
  if (is.null(value) || (is.character(value) && valid_server_url(value))) {
    return(value)
  }
  NA_character_
}

sitrep_target_source <- function(service, operations, definitions) {
  targets <- lapply(operations, function(op) {
    settings <- merge_settings(
      service$defaults,
      service$operations[[op$key]] %or% list()
    )
    if (!is.null(settings[['request']]) || !is.null(op$server_resolver)) {
      return(NULL)
    }
    helper <- settings$helper %or% service$helper
    override <- sitrep_helper_override(definitions[[helper]])
    if (!is.null(override) && is.na(override)) {
      return(NULL)
    }
    url <- override %or% op$server$url
    if (is.null(url) || !valid_server_url(url)) {
      return(NULL)
    }
    list(url = url, source = if (is.null(override)) 'default' else 'override')
  })
  targets <- unique(unname(targets))
  if (length(targets) == 1L && !is.null(targets[[1L]])) {
    targets[[1L]]$source
  } else {
    'unresolved'
  }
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
  services <- vapply(
    project$services,
    function(service) {
      selected <- Filter(
        function(op) identical(op$service, service$id),
        operations
      )
      sitrep_target_source(service, selected, definitions)
    },
    character(1)
  )
  # Only reviewed identifiers can be shown, never free-form labels or URLs.
  if (any(!grepl('^[A-Za-z0-9_.-]+$', names(services)))) {
    stop(
      'sitrep requires simple service IDs using letters, digits, dot, dash or underscore'
    )
  }
  settings <- list(
    dry_env = dry_run_env(project$package),
    credentials = sort(unique(unname(variables)), method = 'radix'),
    services = services
  )
  template <- file_text(system.file(
    'templates/sitrep.R',
    package = 'specmill',
    mustWork = TRUE
  ))
  template <- gsub('CLIENT_PREFIX', project$package, template, fixed = TRUE)
  sub('SITREP_SETTINGS', r_literal(settings), template, fixed = TRUE)
}
