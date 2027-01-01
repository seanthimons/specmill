# Automatic tests are disposable checks of the public interface. Never add
# synthesized data to a reviewed contract or a recording.
automatic_gap <- function(reason, layer = 'wrapper', case = 'request') {
  list(layer = layer, case = case, reason = reason)
}

automatic_case <- function(layer, case, data) {
  list(layer = layer, case = case, data = data)
}

automatic_blocker <- function(op, spec) {
  if (!is.null(op$ir_operation)) {
    return('Use a reviewed test for this non-OpenAPI source')
  }
  if (identical(spec$implementation, 'existing')) {
    return('Retained implementation needs a reviewed contract')
  }
  if (!is.null(spec[['request']]) || length(spec$prepare)) {
    return('Custom request or preparation needs a reviewed contract')
  }
  if (
    length(spec$cache) ||
      isTRUE(spec$async) ||
      (!is.null(spec$route_guard) && !isFALSE(spec$route_guard))
  ) {
    return('Review custom caching, asynchronous execution or route guards')
  }
  NULL
}

# Resolve public examples before schema examples. Inputs bound to environment
# variables must not draw values from the developer's session.
automatic_inputs <- function(op, spec, mode = 'default') {
  public <- parameter_names(op$parameters)
  body <- if (!is.null(op$body)) body_argument_name(op)
  bound <- public[vapply(
    seq_along(public),
    function(i) {
      p <- op$parameters[[i]]
      !is.null(p$public_env) ||
        credential_example_name(c(p$name, public[i]), op)
    },
    logical(1)
  )]
  examples <- c(spec$docs$examples, list(list()))
  for (example in examples) {
    example <- testing_arguments(example, testing_kept_body(op))
    if (length(setdiff(names(example), c(public, body)))) {
      next
    }
    if (mode == 'minimal') {
      required <- public[vapply(
        op$parameters,
        function(p) isTRUE(p$public_required %or% p$required),
        logical(1)
      )]
      if (isTRUE(op$body_required)) {
        required <- c(required, body)
      }
      example <- example[intersect(names(example), required)]
    }
    for (name in bound) {
      example[[name]] <- 'offline-dummy'
    }
    values <- tryCatch(
      operation_fixture_inputs(
        op,
        mode = mode,
        public = example,
        public_required = TRUE
      ),
      error = identity
    )
    if (
      !inherits(values, 'error') &&
        any(vapply(values, credential_example_value, logical(1), op = op))
    ) {
      # Revalidate nested synthetic fields, including form and JSON bodies.
      values <- tryCatch(
        operation_fixture_inputs(
          op,
          mode = mode,
          public = lapply(values, automatic_mask_fields, op = op),
          public_required = TRUE
        ),
        error = identity
      )
    }
    if (!inherits(values, 'error')) {
      attr(values, 'input_sources') <- NULL
      attr(values, 'omitted_inputs') <- NULL
      return(values)
    }
  }
  stop(values)
}

# Derive wire names and locations directly from the selected declarations.
# Neither the rendered expression nor a captured request is an expectation.
automatic_request <- function(op, inputs) {
  expected <- list(
    method = op$method,
    path = op$path,
    path_params = list(),
    query = list(),
    body = NULL,
    headers = list(),
    cookies = list()
  )
  public <- parameter_names(op$parameters)
  locations <- c(
    path = 'path_params',
    query = 'query',
    header = 'headers',
    cookie = 'cookies'
  )
  for (i in seq_along(op$parameters)) {
    p <- op$parameters[[i]]
    if (!p$location %in% names(locations)) {
      next
    }
    value <- if (public[i] %in% names(inputs)) {
      inputs[[public[i]]]
    } else {
      parameter_default(p)
    }
    field <- locations[[p$location]]
    expected[[field]][p$name] <- list(value)
  }
  if (!is.null(op$body)) {
    arg <- body_argument_name(op)
    value <- inputs[[arg]]
    if (identical(op$text_encoding, 'lines') && !is.null(value)) {
      value <- paste(value, collapse = '\n')
    }
    if (
      arg %in%
        names(inputs) &&
        is.null(value) &&
        identical(op$body_media, 'application/json')
    ) {
      value <- jsonlite::unbox(NA)
    }
    expected['body'] <- list(value)
  }
  expected
}

automatic_operation <- function(op, spec, definitions) {
  gap <- automatic_blocker(op, spec)
  if (!is.null(gap)) {
    return(list(wrapper = op$name, cases = list(automatic_gap(gap))))
  }
  inputs <- tryCatch(automatic_inputs(op, spec), error = identity)
  minimal <- tryCatch(
    automatic_inputs(op, spec, mode = 'minimal'),
    error = identity
  )
  gaps <- list()
  if (inherits(inputs, 'error')) {
    reason <- paste('Supply a valid docs example:', conditionMessage(inputs))
    if (inherits(minimal, 'error')) {
      return(list(wrapper = op$name, cases = list(automatic_gap(reason))))
    }
    gaps <- list(automatic_gap(reason, case = 'populated'))
    inputs <- minimal
  }
  if (inherits(minimal, 'error')) {
    gaps <- list(automatic_gap(conditionMessage(minimal), case = 'minimal'))
    minimal <- NULL
  }
  # A client can give its transport a separate option prefix. Read the same
  # literal as the helper without evaluating any client code.
  transport <- sitrep_transport(definitions[[spec$helper]])
  dry_run <- transport$dry_env %or% dry_run_env(spec$package)
  data <- list(
    package = spec$package,
    wrapper = op$name,
    helper = spec$helper,
    inputs = inputs,
    request = automatic_request(op, inputs),
    prefix = tolower(sub('_DRY_RUN$', '', dry_run))
  )
  if (length(op$iterate) || length(op$paginate) || length(op$batch)) {
    cases <- tryCatch(automatic_sequences(op, data), error = function(e) {
      list(automatic_gap(
        conditionMessage(e),
        if (length(op$paginate)) 'pagination' else 'batch'
      ))
    })
  } else {
    cases <- c(
      list(
        automatic_case('wrapper', 'request', data),
        automatic_http(op, data)
      ),
      automatic_variants(op, data, minimal)
    )
  }
  cases <- automatic_policies(op, c(cases, gaps))
  list(
    wrapper = op$name,
    helper = spec$helper,
    cases = automatic_hooks(op, spec, cases, definitions)
  )
}

automatic_helper_file <- 'tests/testthat/helper-specmill-automatic.R'

automatic_outputs <- function(
  root,
  inventory,
  operations,
  package,
  previous,
  definitions
) {
  files <- list()
  rows <- list()
  sources <- list()
  helpers <- unique(unlist(
    lapply(operations, '[[', 'helper'),
    use.names = FALSE
  ))
  provenance <- inspect_request_helpers(root, helpers, definitions)
  decoded <- runners <- character()
  shared <- list()
  # Clear sibling credentials too. An accidental auth requirement on a public
  # route must never pick up a developer's session.
  credential_vars <- unique(unlist(
    lapply(operations, function(x) {
      unlist(lapply(x$cases, function(item) names(item$data$env)))
    }),
    use.names = FALSE
  ))
  for (record in inventory) {
    if (record$status == 'excluded') {
      next
    }
    op <- operations[[record$id]]
    cases <- op$cases
    if (!length(cases)) {
      cases <- list(automatic_gap(paste(
        record$status,
        record$reason,
        record$guidance
      )))
    }
    if (!is.null(op$helper)) {
      helper <- provenance[[op$helper]]
      # A reviewed template upgrade differs from the creation baseline.
      # Run HTTP cases only for a known baseline or its exact replacement.
      stock <- identical(helper$baseline, 'known') &&
        (!helper$customized ||
          identical(helper$comparison$local, helper$comparison$proposed))
      for (i in seq_along(cases)) {
        case <- cases[[i]]
        if (case$layer %in% c('wrapper', 'hooks') || !is.null(case$reason)) {
          next
        }
        if (!stock) {
          cases[[i]] <- automatic_gap(
            'Check the custom transport against a reviewed fixture',
            case$layer,
            case$case
          )
          next
        }
        if (!is.null(case$run)) {
          next
        }
        cases[[i]]$data$status <- 200L
        if (!op$helper %in% decoded) {
          decoded <- c(decoded, op$helper)
          for (variant in c('empty', 'error')) {
            case$data$status <- if (variant == 'empty') 204L else 404L
            cases[[length(cases) + 1L]] <- automatic_case(
              'http',
              variant,
              case$data
            )
          }
        }
      }
    }
    for (case in cases) {
      test <- file <- shared_with <- NA_character_
      owner <- if (!is.null(case$share)) shared[[case$share]]
      if (!is.null(owner)) {
        test <- owner$test
        file <- owner$file
        shared_with <- owner$wrapper
      } else if (is.null(case$reason)) {
        runner <- case$run %or% case$layer
        runners <- union(runners, runner)
        file <- portable_output_path(
          root,
          paste0('tests/testthat/test-automatic-', record$service, '.R')
        )
        test <- paste(
          'automatic',
          record$service,
          op$wrapper,
          case$layer,
          case$case
        )
        if (!is.null(case$share)) {
          shared[[case$share]] <- list(
            file = file,
            test = test,
            wrapper = paste(record$service, op$wrapper)
          )
        }
        if (runner != 'wrapper' && length(credential_vars)) {
          unset <- setdiff(credential_vars, names(case$data$env))
          case$data$env <- c(
            case$data$env,
            setNames(rep(NA_character_, length(unset)), unset)
          )
        }
        sources[[file]] <- c(
          sources[[file]],
          paste0(
            'testthat::test_that(',
            r_literal(test),
            ', {\n',
            '  .specmill_',
            runner,
            '(',
            r_literal(case$data),
            ')\n})'
          )
        )
      }
      rows[[length(rows) + 1L]] <- data.frame(
        service = record$service,
        route = record$key,
        wrapper = op$wrapper %or% NA_character_,
        layer = case$layer,
        case = case$case,
        file = file,
        test = test,
        shared_with = shared_with,
        reason = case$reason %or% NA_character_,
        stringsAsFactors = FALSE
      )
    }
  }
  if (length(sources)) {
    network <- any(runners %in% c('http', 'sequence', 'policy'))
    replay_check_dependencies(
      root,
      c(
        'testthat',
        'withr',
        if (network) c('callr', 'httpuv', 'httr2', 'jsonlite')
      )
    )
    header <- paste(
      '# Generated with specmill; do not edit by hand.',
      '# Automatic offline cases.',
      sep = '\n'
    )
    for (file in names(sources)) {
      files[[file]] <- paste(c(header, sources[[file]]), collapse = '\n\n')
    }
    templates <- c(
      'automatic.R',
      if ('hooks' %in% runners) 'automatic-hooks.R',
      if (network) 'automatic-http.R',
      if ('sequence' %in% runners) 'automatic-sequence.R',
      if ('policy' %in% runners) 'automatic-policy.R'
    )
    files[[automatic_helper_file]] <- paste(
      vapply(
        templates,
        function(file) {
          file_text(system.file(
            'templates',
            file,
            package = 'specmill',
            mustWork = TRUE
          ))
        },
        character(1)
      ),
      collapse = '\n\n'
    )
    if (network) {
      # Recording belongs to the package even when a helper has its own prefix.
      files[[automatic_helper_file]] <- sub(
        'REPLAY_RECORD_ENV',
        r_literal(replay_record_env(package)),
        files[[automatic_helper_file]],
        fixed = TRUE
      )
    }
    if ('hooks' %in% runners) {
      source <- tg_deparse_expr(automatic_hook_executor()[[3L]])
      files[[automatic_helper_file]] <- paste0(
        files[[automatic_helper_file]],
        '\n\n.specmill_dispatcher_body <- ',
        r_literal(source)
      )
    }
    runner <- project_path(root, replay_runner_file)
    if (
      !file.exists(runner) ||
        owned_output(runner, previous[[replay_runner_file]])
    ) {
      files[[replay_runner_file]] <- replay_runner_text(package)
    }
  }
  list(files = files, report = do.call(rbind, rows))
}
