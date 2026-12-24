probe_version_route <- function(path) {
  any(grepl('/versions?(/|$)', path, ignore.case = TRUE))
}

# Work from the same operation records as generation. A phrase in documentation
# is evidence to review, never authority to make a request.
probe_evidence <- function(op) {
  segments <- strsplit(tolower(op$path %or% ''), '/', fixed = TRUE)[[1L]]
  words <- configuration_words(op$operationId %or% '')
  text <- tolower(paste(
    op$declared_summary %or% '',
    op$description %or% ''
  ))
  if (probe_version_route(op$path)) {
    return(list(
      rank = 3L,
      kind = 'reachability',
      reason = 'Version route, no health assertion'
    ))
  }
  if (
    any(grepl(
      '^(health|ready|readiness|live|liveness)(z|[-_]?check)?$',
      segments
    ))
  ) {
    return(list(
      rank = 1L,
      kind = 'health',
      reason = 'Explicit health, readiness or liveness path'
    ))
  }
  # Availability of a product, data extract or historical report is
  # unrelated to whether the service itself answers.
  if (
    any(segments %in% c('download', 'downloads', 'reports')) ||
      any(grepl('(^|_)(download|reports?|historical)($|_)', words)) ||
      any(grepl('\\b(downloads?|historical|reports?)\\b', text))
  ) {
    return(NULL)
  }
  if (
    any(
      segments %in% c('ping', 'serviceavailable', 'isavailable', 'availability')
    ) ||
      any(grepl(
        '(^|_)(ping|is_available|(service|api|server|system)_(available|availability))($|_)|^(check_)?availability$',
        words
      ))
  ) {
    return(list(
      rank = 2L,
      kind = 'health',
      reason = 'Ping or availability in the route or operation ID'
    ))
  }
  if (
    any(grepl(
      '\\bping\\b|\\b(api|service|server|system) (availability|is (up|available|working))\\b|\\bavailability of (the )?(api|service|server)\\b',
      text
    ))
  ) {
    return(list(
      rank = 2L,
      kind = 'health',
      reason = 'Ping or availability in the summary or description'
    ))
  }
  NULL
}

# Only a statically resolved, unique service can be elected in setup. Explicit
# manual policy can also use a client resolver at runtime, never in a preview.
probe_review <- function(probe, selected, targets, id) {
  urls <- unique(vapply(
    targets,
    function(target) {
      if (!is.null(target$resolver)) {
        return(NA_character_)
      }
      url <- target$override %or% target$server$url
      if (valid_server_url(url)) url else NA_character_
    },
    character(1),
    USE.NAMES = FALSE
  ))
  if (length(urls) != 1L || anyNA(urls)) {
    return(list(exclusion = 'Unresolved or ambiguous service target'))
  }
  if (sitrep_local_target(urls)) {
    return(list(exclusion = 'Local-only target'))
  }
  base <- isTRUE(probe$base_url)
  target <- if (base) {
    urls
  } else {
    paste0(sub('/+$', '', urls), selected[[1L]]$path)
  }
  # Bound to the reviewed target and operation, independent of the schema's
  # filename, wrapper spelling, credentials, unrelated routes and source order.
  contract <- if (!base) {
    unique(lapply(selected, function(op) {
      list(
        id = op$operationId,
        security = op$security,
        evidence = probe_evidence(op),
        summary = op$declared_summary,
        description = op$description,
        parameters = lapply(op$parameters, function(p) {
          list(
            name = p$name,
            location = p$location,
            required = p$required,
            type = p$schema$type,
            format = p$schema$format,
            items = p$schema$items$type
          )
        })
      )
    }))
  }
  list(
    target = target,
    approval = schema_identity(list(
      id = id,
      api = probe$api,
      service = probe$service,
      operation = probe$operation,
      base = base,
      kind = probe$kind %or% if (base) 'reachability' else 'health',
      target = target,
      contract = contract
    ))
  )
}

probe_choice_id <- function(probe) {
  if (isTRUE(probe$base_url)) {
    return(paste0(probe$api, '_base'))
  }
  key <- schema_identity(list(probe$service, probe$operation))
  paste(probe$api, probe$kind, substr(key, 1L, 10L), sep = '_')
}

# Each record retains the selected tag group. The base URL choice is separate
# and belongs to the API once, even when several groups use that server.
probe_candidates <- function(project, operations, transports) {
  previous <- project$sitrep$probes
  pending <- names(previous)
  rows <- list()
  add <- function(probe, evidence, id = NULL, problem = NULL) {
    base <- isTRUE(probe$base_url)
    new <- is.null(id)
    if (new) {
      id <- probe_choice_id(probe)
    }
    selected <- if (base) {
      Filter(function(op) is.null(op$probe_problem), operations)
    } else {
      operations
    }
    entry <- sitrep_probe_spec(
      probe,
      project,
      selected,
      transports,
      id,
      review = TRUE
    )
    exclusion <- problem %or% entry$blocked %or% entry$review$exclusion
    approval <- if (is.null(exclusion)) entry$review$approval
    status <- if (new) {
      'suggested'
    } else if (!length(entry$services)) {
      'removed'
    } else if (!is.null(problem) || !is.null(entry$blocked)) {
      'changed'
    } else if (is.null(probe$review)) {
      'manual'
    } else if (!identical(probe$review, approval)) {
      'changed'
    } else {
      'approved'
    }
    rows[[length(rows) + 1L]] <<- data.frame(
      id = id,
      api = probe$api,
      service = probe$service %or%
        paste(sort(entry$services, method = 'radix'), collapse = ','),
      method = if (base) 'HEAD' else sub(' .*', '', probe$operation),
      operation = probe$operation %or% NA_character_,
      target = entry$review$target %or%
        if (base) 'base URL' else sub('^[^ ]+ ', '', probe$operation),
      purpose = entry$purpose,
      rank = evidence$rank,
      reason = evidence$reason,
      exclusion = exclusion %or% NA_character_,
      status = status,
      approval = approval %or% NA_character_
    )
  }
  consider <- function(probe, evidence, problem = NULL) {
    matched <- Filter(
      function(id) {
        old <- previous[[id]]
        identical(probe$api, old$api) &&
          identical(probe$operation, old$operation) &&
          (is.null(old$service) || identical(probe$service, old$service))
      },
      pending
    )
    if (!length(matched)) {
      return(add(probe, evidence, problem = problem))
    }
    for (id in matched) {
      add(previous[[id]], evidence, id, problem)
    }
    pending <<- setdiff(pending, matched)
  }
  services <- vapply(
    project$services,
    function(x) x$policy$api %or% project$package,
    character(1)
  )
  for (op in operations) {
    why <- probe_evidence(op)
    if (is.null(why)) {
      next
    }
    consider(
      list(
        api = services[[op$service]],
        service = op$service,
        operation = op$key,
        kind = why$kind
      ),
      why,
      op$probe_problem
    )
  }
  for (api in unique(services)) {
    consider(
      list(api = api, base_url = TRUE),
      list(rank = 4L, reason = 'Separate unauthenticated HEAD of the base URL')
    )
  }
  for (id in pending) {
    add(
      previous[[id]],
      list(rank = 5L, reason = 'Previously approved probe'),
      id
    )
  }
  result <- do.call(rbind, rows)
  if (!length(rows)) {
    return(data.frame())
  }
  result <- result[
    order(
      result$rank,
      result$api,
      result$service,
      result$operation,
      result$id,
      method = 'radix'
    ),
    ,
    drop = FALSE
  ]
  rownames(result) <- NULL
  result
}
