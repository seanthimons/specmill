# The collision-tolerant parse in configuration_proposal() already supplies
# the wire records. Use the same service IDs that the YAML scaffold assigns.
configuration_probe_inputs <- function(records, parsed, package, api) {
  operations <- setNames(
    parsed$operations,
    vapply(parsed$operations, `[[`, character(1), 'key')
  )
  groups <- vapply(records, `[[`, character(1), 'group')
  if (length(unique(groups)) == 1L && groups[[1L]] == 'default') {
    groups[] <- package
  }
  if (!is.null(api)) {
    groups <- paste(api, groups, sep = '_')
  }
  result <- lapply(seq_along(records), function(i) {
    record <- records[[i]]
    op <- operations[[record$key]]
    if (is.null(op)) {
      op <- list(
        key = record$key,
        method = record$method,
        path = record$path,
        operationId = record$raw,
        probe_problem = 'Unsupported operation, safety unknown'
      )
    }
    op$service <- groups[[i]]
    op
  })
  list(list(
    api = api %or% package,
    groups = unique(groups),
    operations = result
  ))
}

# Carry forward prior decisions. A new rule needs the exact approval value from
# the current preview. IDs survive edits and are not consent by themselves.
approve_probe_choices <- function(previous, choices, approve_probes) {
  if (
    !is.character(approve_probes) ||
      anyNA(approve_probes) ||
      anyDuplicated(approve_probes) ||
      !all(approve_probes %in% choices$approval)
  ) {
    stop(
      'approve_probes requires distinct eligible approval values from the current preview'
    )
  }
  for (i in which(choices$approval %in% approve_probes)) {
    row <- choices[i, ]
    id <- row$id
    probe <- previous[[id]]
    if (is.null(probe)) {
      probe <- list(api = row$api)
      if (is.na(row$operation)) {
        probe$base_url <- TRUE
      } else {
        probe$service <- row$service
        probe$operation <- row$operation
        probe$kind <- if (row$purpose == 'health') 'health' else 'reachability'
      }
    } else if (row$status == 'suggested') {
      stop('Choose a different name for the existing sitrep probe: ', id)
    }
    probe$review <- row$approval
    previous[[id]] <- probe
  }
  previous
}

# On a repeated preview, apply the reviewed service settings to the incoming
# wire record. Do not execute callbacks or trust an unrecognized helper.
review_probe_operation <- function(op, services) {
  service <- services[[op$service]]
  if (!is.null(op$probe_problem)) {
    return(op)
  }
  reason <- operation_selection_reason(
    op$key,
    op$path,
    op$method,
    service$policy
  )
  if (length(reason)) {
    op$probe_problem <- 'Excluded by current selection'
    return(op)
  }
  op$id <- paste(service$id, op$key)
  tryCatch(configure_operation(op, service)$operation, error = function(e) {
    op$probe_problem <- 'Unresolved operation settings'
    op
  })
}

configure_probe_review <- function(
  proposal,
  package,
  root,
  base_url,
  approve_probes
) {
  file <- file.path(root, 'specmill.yml')
  existing <- file.exists(file)
  previous <- if (existing) {
    read_config_yaml(project_path(root, 'specmill.yml'))$sitrep
  }
  if (!is.null(previous)) {
    validate_sitrep(previous)
  }
  services <- transports <- operations <- list()
  for (input in proposal$probe_inputs) {
    for (group in input$groups) {
      services[[group]] <- list(
        id = group,
        helper = input$api,
        policy = list(api = input$api)
      )
    }
    transports[[input$api]] <- list(override = base_url %or% input$override)
    operations <- c(operations, input$operations)
  }
  if (existing) {
    current <- tryCatch(
      load_project(root, absent_overrides = 'warn'),
      error = function(e) NULL
    )
    for (group in names(services)) {
      service <- current$services[[group]]
      if (
        !is.null(service) &&
          identical(
            service$policy$api %or% package,
            services[[group]]$policy$api
          )
      ) {
        services[[group]] <- service
      } else {
        services[[group]]$prepare <- TRUE
      }
    }
    operations <- lapply(
      operations,
      review_probe_operation,
      services = services
    )
    if (file.exists(file.path(root, 'DESCRIPTION'))) {
      transports <- sitrep_transports(
        list(services = services),
        operations,
        client_definitions(root)
      )
    } else {
      # configure_client() can have written YAML without any helpers yet.
      for (id in names(services)) {
        api <- services[[id]]$policy$api %or% package
        services[[id]]$helper <- api
      }
    }
  }
  project <- list(package = package, services = services, sitrep = previous)
  choices <- probe_candidates(project, operations, transports)
  probes <- approve_probe_choices(previous$probes, choices, approve_probes)
  if (length(probes)) {
    policy <- list(probes = probes)
    validate_sitrep(policy)
    lines <- strsplit(proposal$files[['specmill.yml']], '\n', fixed = TRUE)[[
      1L
    ]]
    lines[lines == 'sitrep: {}'] <- sub(
      '\n$',
      '',
      yaml::as.yaml(list(sitrep = policy))
    )
    proposal$files[['specmill.yml']] <- paste(lines, collapse = '\n')
    choices$status[choices$approval %in% approve_probes] <- 'approved'
  }
  proposal$probe_candidates <- choices
  proposal$probe_inputs <- NULL
  proposal
}
