# Consult names and bindings only. Never read the environment or evaluate a
# callback to discover whether an argument could supply credentials.
credential_example_name <- function(name, op) {
  if (!length(name)) {
    return(FALSE)
  }
  key <- configuration_words(name)
  sensitive <- paste0(
    '(^|_)(api_?key|token|password|passwd|secret|authorization|',
    'credentials?|bearer|private_key|session_id)(_|$)'
  )
  if (any(key %in% c('key', 'auth', 'x_auth') | grepl(sensitive, key))) {
    return(TRUE)
  }
  any(vapply(
    op$security_schemes,
    function(scheme) {
      is.list(scheme) &&
        !is.null(scheme$name) &&
        tolower(scheme$name) %in% tolower(name)
    },
    logical(1)
  ))
}

credential_example_value <- function(value, op) {
  is.list(value) &&
    (credential_example_name(names(value), op) ||
      any(vapply(value, credential_example_value, logical(1), op = op)))
}

# Follow every known destination when checking credentials, including the
# arguments filled from schema evidence. A single direct binding also tells
# us which original schema to check.
example_binding <- function(configured, p, public) {
  op <- configured$operation
  mapping <- list()
  if (!is.null(public) && !is.null(configured$spec[['request']])) {
    op$parameters <- op$schema_parameters %or% op$parameters
    op$body <- op$schema_body %or% op$body
    mapping <- parameter_mapping(op, configured$spec, p, public, 'mapped')
  }
  paths <- unlist(
    strsplit(mapping$bindings %or% character(), '.', fixed = TRUE),
    use.names = FALSE
  )
  list(
    binding = mapping$raw %or% p,
    credential = !is.null(p$public_env) ||
      credential_example_name(c(paths, mapping$raw$name, p$name, public), op)
  )
}

example_target <- function(target, configured) {
  op <- configured$operation
  p <- if (is.na(target$index)) {
    target$parameter
  } else {
    op$parameters[[target$index]]
  }
  target <- c(target, example_binding(configured, p, target$argument))
  target$credential <- target$credential ||
    any(vapply(
      target$rules,
      function(rule) {
        credential_example_name(rule$names, op) ||
          credential_example_value(rule$fields$example, op)
      },
      logical(1)
    ))
  if (target$credential) {
    target$unavailable <- 'Credential inputs cannot supply examples'
    for (id in names(target$rules)) {
      target$rules[[id]]$fields$example <- NULL
    }
  } else if (identical(configured$spec$implementation, 'existing')) {
    target$unavailable <- 'Retained implementation needs individual review'
  }
  target
}

# Only use declared example evidence to fill other required formals. A default
# or an enum member has a different purpose. External references stay offline.
inline_parameter_example <- function(p, op) {
  schema <- p$validation_schema %or% p$schema
  row <- list(
    location = p$location,
    required = TRUE,
    parameter_example = p$example,
    parameter_examples = p$parameter_examples,
    schema_example = schema[intersect('example', names(schema))],
    schema_examples = schema[['examples']]
  )
  evidence <- parameter_example_evidence(row, p, p, op, NULL)
  if (!length(evidence)) {
    return(list(problem = 'missing'))
  }
  preferred <- Filter(function(x) x$source != 'schema_example', evidence)
  if (length(preferred)) {
    evidence <- preferred
  }
  if (length(evidence) > 1L) {
    return(list(problem = 'ambiguous'))
  }
  candidate <- evidence[[1L]]
  if (identical(candidate$problem, 'external')) {
    candidate$problem <- 'missing'
  }
  list(
    value = candidate$value,
    source = candidate$evidence_source,
    problem = candidate$problem,
    reason = candidate$reason
  )
}

example_placeholder <- function(value) {
  if (is.list(value)) {
    return(any(vapply(value, example_placeholder, logical(1))))
  }
  is.character(value) &&
    any(
      tolower(trimws(value)) %in%
        c('string', 'todo', 'tbd', '...', 'placeholder')
    )
}

example_value_problem <- function(value, p, raw, op, encode) {
  if (is.null(value)) {
    return(list(problem = 'missing'))
  }
  if (credential_example_value(value, op)) {
    return(list(problem = 'credential'))
  }
  if (example_placeholder(value)) {
    return(list(problem = 'placeholder'))
  }
  problem <- parameter_candidate_problem(value, p, raw, op, encode)
  if (!is.null(problem)) {
    return(list(problem = 'invalid', reason = problem))
  }
  NULL
}

example_input <- function(op, p, name, choice, target, encode) {
  if (is.null(choice)) {
    if (target$credential) {
      return(list(problem = 'credential'))
    }
    choice <- inline_parameter_example(p, op)
  } else if (
    !is.null(choice$value) &&
      (is.list(choice$value) != identical(p$schema$type, 'array') ||
        !is.null(names(choice$value)))
  ) {
    return(list(
      problem = 'invalid',
      reason = 'Expected a matching scalar or sequence'
    ))
  }
  if (!is.null(choice$problem)) {
    return(choice)
  }
  value <- choice$value
  if (p$location != 'body') {
    value <- testing_vectors(value)
  }
  issue <- example_value_problem(value, p, target$binding %or% p, op, encode)
  issue %or%
    list(value = value, source = choice$source, original = choice$value)
}

# Resolve an entire call before setting docs.examples. A partial call must
# never become a usable scenario index or a broken example in the help.
parameter_example_call <- function(configured, choices, targets) {
  op <- configured$operation
  encode <- if (is.null(configured$spec[['request']])) parameter_encoder()
  params <- op$parameters
  public <- parameter_names(params)
  if (!is.null(op$body)) {
    params <- c(params, list(parameter_body(op)))
    public <- c(public, body_argument_name(op))
  }
  inputs <- sources <- problems <- inline <- list()
  for (i in seq_along(params)) {
    p <- params[[i]]
    key <- paste(p$location, p$name)
    name <- public[[i]]
    required <- isTRUE(p$public_required %or% p$required)
    if (is.null(choices[[key]]) && !required) {
      next
    }
    selected <- example_input(
      op,
      p,
      name,
      choices[[key]],
      targets[[key]] %or% example_binding(configured, p, name),
      encode
    )
    if (!is.null(selected$problem)) {
      reason <- paste(selected$problem, 'example for', name)
      if (!is.null(selected$reason)) {
        reason <- paste(reason, selected$reason, sep = ': ')
      }
      problems[[key]] <- list(problem = selected$problem, reason = reason)
    } else {
      inputs[name] <- list(selected$value)
      sources[[key]] <- selected$source
      if (is.null(choices[[key]])) {
        inline[[key]] <- list(
          argument = name,
          value = selected$original,
          source = selected$source
        )
      }
    }
  }
  list(inputs = inputs, sources = sources, problems = problems, inline = inline)
}

# Preserve the reviewed calls as a unit. Even appending an argument can
# change a scenario that names an example by its index.
select_parameter_examples <- function(configured, targets, service) {
  op <- configured$operation
  choices <- list()
  if ('examples' %in% names(configured$spec$docs)) {
    reason <- if (length(configured$spec$docs$examples)) {
      'Preserved docs.examples'
    } else {
      'Explicit docs.examples opt-out'
    }
    source <- parameter_origin(service, op$key, c('docs', 'examples'))
    for (key in names(targets)) {
      targets[[key]]$unavailable <- reason
      choices[[key]] <- list(source = source)
    }
    return(list(targets = targets, choices = choices))
  }
  for (target in targets) {
    if (is.null(target$unavailable) && length(target$eligible)) {
      choices[[target$key]] <- parameter_rule_choice(
        target$eligible,
        'example',
        paste(op$id, target$key),
        NULL
      )
    }
  }
  call <- if (length(choices)) {
    parameter_example_call(configured, choices, targets)
  } else {
    # A scenario can already refer to this call when a refresh changes the
    # only matching input's type. Keep the prior test and explain the gap.
    problems <- list()
    for (target in targets) {
      if (is.null(target$unavailable) && length(target$problems)) {
        problems[[target$key]] <- list(
          reason = paste(
            'Incompatible example for',
            target$argument,
            target$problems[[1L]]
          )
        )
      }
    }
    list(problems = problems)
  }
  list(targets = targets, choices = choices, call = call)
}

apply_parameter_examples <- function(configured, targets, service) {
  targets <- lapply(targets, example_target, configured = configured)
  selection <- select_parameter_examples(configured, targets, service)
  call <- selection$call
  choices <- selection$choices
  if (length(call$problems)) {
    reason <- paste(
      vapply(call$problems, `[[`, character(1), 'reason'),
      collapse = '; '
    )
    configured$spec$shared_example_problem <- reason
    for (key in names(choices)) {
      issue <- call$problems[[key]] %or%
        list(problem = 'incomplete', reason = reason)
      configured$example_problems[[key]] <- c(
        issue,
        list(
          source = 'reviewed',
          evidence_source = choices[[key]]$source,
          value = choices[[key]]$value
        )
      )
      choices[[key]]$value <- NULL
      choices[[key]]$problem <- issue$problem
      choices[[key]]$reason <- issue$reason
    }
  } else if (length(call$inputs)) {
    configured$spec$docs$examples <- list(call$inputs)
    for (key in names(call$sources)) {
      configured$parameter_sources[[key]]$example <- call$sources[[key]]
    }
  }
  records <- lapply(selection$targets, function(target) {
    parameter_rule_records(configured$operation, target, choices[[target$key]])
  })
  records <- do.call(c, unname(records))
  # Remember any extra schema inputs just once, for deferred inspection.
  if (!length(call$problems) && length(call$inline)) {
    first <- match('inherited', vapply(records, `[[`, character(1), 'status'))
    records[[first]]$inline_examples <- call$inline
  }
  configured$parameter_rules <- c(configured$parameter_rules, records)
  configured
}
