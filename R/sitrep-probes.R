# Active, author-reviewed policy. The absence of a map never grants consent.
validate_sitrep <- function(sitrep) {
  config_fields(sitrep, 'probes', 'sitrep')
  probes <- sitrep[['probes']]
  if (!'probes' %in% names(sitrep)) {
    return(invisible(sitrep))
  }
  config_fields(probes, names(probes), 'sitrep.probes')
  identifier <- function(value, label) {
    if (!grepl('^[a-zA-Z0-9_.-]+$', config_string(value, label))) {
      stop(label, ' must be a simple identifier')
    }
  }
  for (id in names(probes)) {
    identifier(id, 'sitrep probe name')
    probe <- probes[[id]]
    where <- paste0('sitrep.probes.', id)
    config_fields(
      probe,
      c('api', 'service', 'operation', 'base_url', 'kind', 'review'),
      where
    )
    identifier(probe$api, paste0(where, '.api'))
    if (
      'review' %in%
        names(probe) &&
        !grepl(
          '^[0-9a-f]{64}$',
          config_string(probe$review, paste0(where, '.review'))
        )
    ) {
      stop(where, ' requires a review value from the probe preview')
    }
    if ('service' %in% names(probe)) {
      identifier(probe$service, paste0(where, '.service'))
    }
    if (sum(c('operation', 'base_url') %in% names(probe)) != 1L) {
      stop(where, ' must approve one operation or base_url: true')
    }
    if ('operation' %in% names(probe)) {
      operation <- config_string(probe$operation, paste0(where, '.operation'))
      if (!sitrep_route(operation)) {
        stop(where, ' requires GET or HEAD and a literal path without inputs')
      }
    } else if (!isTRUE(probe$base_url)) {
      stop(where, ' base_url must be true for the unauthenticated HEAD')
    }
    if ('kind' %in% names(probe)) {
      kind <- config_string(probe$kind, paste0(where, '.kind'))
      if (
        !kind %in% c('health', 'reachability') ||
          (isTRUE(probe$base_url) && kind != 'reachability')
      ) {
        stop(
          where,
          ' kind must be health or reachability. Base URL HEAD is reachability only'
        )
      }
    }
  }
  invisible(sitrep)
}

sitrep_route <- function(key) {
  grepl('^(GET|HEAD) /[A-Za-z0-9._~:/-]*$', key) &&
    !grepl('//|/[.]{1,2}(/|$)', key)
}

# Work only from selected, configured operation records. No wrapper or example
# is invoked. A route that lost its safety properties remains visible as skipped.
sitrep_route_problem <- function(op, policy = list()) {
  if (!sitrep_route(paste(op$method, op$path))) {
    return('Not a literal GET or HEAD route')
  }
  if (!is.null(op$body) || isTRUE(op$body_omitted)) {
    return('Request body declared')
  }
  if (isTRUE(op$uncertain_inputs)) {
    return('Unresolved input requirements')
  }
  # [] and an empty object inside the list are public. An empty map in
  # place of the list, a null entry or a nested array is not that signal.
  security <- op$security
  if (
    !is.null(security) &&
      (!is.list(security) ||
        !is.null(names(security)) ||
        !all(vapply(
          security,
          function(x) {
            is.list(x) && !is.null(names(x))
          },
          logical(1)
        )))
  ) {
    return('Unrecognized security requirements')
  }
  if (length(op$security) && all(lengths(op$security) > 0L)) {
    return('Authentication required')
  }
  if (
    any(vapply(policy$parameters, function(p) isTRUE(p$exclude), logical(1)))
  ) {
    return('Excluded input requires review')
  }
  if (
    any(vapply(
      c(op$parameters, op$excluded_inputs),
      function(p) {
        isTRUE(p$required) ||
          isTRUE(p$public_required) ||
          !is.null(p$public_env)
      },
      logical(1)
    ))
  ) {
    return('Required input or environment binding')
  }
  NULL
}

sitrep_probe_spec <- function(
  probe,
  project,
  operations,
  transports,
  id,
  review = FALSE
) {
  base <- isTRUE(probe$base_url)
  scope <- Filter(
    function(service) {
      identical(service$policy$api %or% project$package, probe$api) &&
        (is.null(probe$service) || identical(probe$service, service$id))
    },
    project$services
  )
  selected <- Filter(
    function(op) {
      op$service %in%
        names(scope) &&
        (base || identical(op$key, probe$operation))
    },
    operations
  )
  ids <- unique(vapply(
    selected,
    `[[`,
    character(1),
    'service',
    USE.NAMES = FALSE
  ))
  entry <- list(
    api = probe$api,
    services = ids,
    method = if (base) {
      'HEAD'
    } else if (length(selected)) {
      selected[[1L]]$method
    } else {
      'unresolved'
    },
    path = if (!base && length(selected)) selected[[1L]]$path,
    purpose = if (
      base ||
        identical(probe$kind, 'reachability') ||
        probe_version_route(probe$operation)
    ) {
      'reachability only'
    } else {
      'health'
    }
  )
  if (!length(selected)) {
    entry$blocked <- 'Approved target no longer selected'
    return(entry)
  }
  targets <- list()
  for (op in selected) {
    service <- scope[[op$service]]
    policy <- merge_settings(
      service$defaults,
      service$operations[[op$key]] %or% list()
    )
    transport <- transports[[policy$helper %or% service$helper]]
    if (
      !base &&
        (!identical(op$method, entry$method) ||
          !identical(op$path, entry$path))
    ) {
      entry$blocked <- 'Ambiguous operation bindings'
      return(entry)
    }
    reason <- if (
      !is.null(service$prepare) ||
        !is.null(policy[['request']]) ||
        identical(policy$implementation, 'existing') ||
        is.null(transport)
    ) {
      'Unresolved client transport'
    } else if (!base) {
      sitrep_route_problem(op, policy)
    }
    if (!is.null(reason)) {
      entry$blocked <- reason
      return(entry)
    }
    targets[[length(targets) + 1L]] <- list(
      service = service$id,
      server = op$server,
      resolver = op$server_resolver,
      override = transport$override
    )
  }
  entry$targets <- unique(targets)
  if (review || !is.null(probe$review)) {
    current <- probe_review(probe, selected, entry$targets, id)
    if (review) {
      entry$review <- current
    } else if (!identical(probe$review, current$approval)) {
      entry$blocked <- 'Approved probe changed. Review again'
    }
  }
  entry
}
