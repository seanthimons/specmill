# Reviewed examples are the only evidence about business rules. A skip or a
# rejection does not exercise every other rule configured on that wrapper.
automatic_hook_gaps <- function(op, spec, plan) {
  direct <- spec$testing$hook_cases
  integrations <- Filter(
    function(x) {
      x$operation %in% c(op$name, paste(op$method, op$path))
    },
    spec$testing$hook_integrations
  )
  gaps <- list()
  rules <- c(
    plan$chains,
    list(
      normalize_inputs = plan$normalize,
      validate_inputs = plan$validate,
      result_formatter = plan$formatter,
      dispatcher = if (!plan$standard) plan$callback
    )
  )
  events <- unlist(lapply(integrations, '[[', 'sequence'), use.names = FALSE)
  stages <- unlist(lapply(plan$chains, unique), use.names = FALSE)
  ambiguous <- stages[duplicated(stages)]
  for (stage in names(rules)) {
    chain <- rules[[stage]]
    reviewed <- if (stage %in% names(plan$chains)) setdiff(events, ambiguous)
    for (case in direct) {
      if (!identical(case$stage, stage)) {
        next
      }
      if (!is.null(case$hook)) {
        reviewed <- c(reviewed, case$hook)
      } else if (identical(case$chain, op$name)) {
        n <- if (is.null(case$expect$error)) {
          length(chain)
        } else {
          match(case$expect$hook, chain, nomatch = 0L)[1L]
        }
        if (isTRUE(n > 0L)) reviewed <- c(reviewed, chain[seq_len(n)])
      }
    }
    for (rule in setdiff(chain, reviewed)) {
      remedy <- if (stage %in% names(plan$chains)) {
        paste('Add a hook_cases example for', rule, 'at', stage)
      } else {
        paste(
          'Review',
          rule,
          'with a hook_integrations example or fixed contract'
        )
      }
      gaps[[length(gaps) + 1L]] <- automatic_gap(
        remedy,
        'hooks',
        paste(stage, rule)
      )
    }
  }
  gaps
}

# Use a deliberately shuffled frame, including ties in the first key. The
# desired permutation is fixed independently of the wrapper's sort expression.
automatic_order_fixture <- function(order) {
  rows <- unlist(order$rows, use.names = FALSE)
  lead <- unlist(order$columns, use.names = FALSE)
  extra <- make.unique(c(rows, lead, 'other_b', 'other_a'))
  fields <- unique(c(lead, rows, utils::tail(extra, 2L)))
  table <- as.data.frame(
    setNames(
      lapply(seq_along(fields), function(i) {
        i * 10L + 1:3
      }),
      fields
    ),
    check.names = FALSE
  )
  index <- 1:3
  if (length(rows)) {
    table[[rows[1L]]] <- c(2L, 1L, 1L)
    index <- c(2L, 3L, 1L)
    if (length(rows) > 1L) {
      table[[rows[2L]]] <- c(1L, 2L, 1L)
      index <- c(3L, 2L, 1L)
    }
  }
  columns <- if (length(lead)) {
    c(lead, sort(setdiff(fields, lead), method = 'radix'))
  } else {
    fields
  }
  expected <- table[index, columns, drop = FALSE]
  rownames(expected) <- NULL
  list(reply = table[rev(fields)], expected = expected)
}

automatic_hook_executor <- function() {
  template <- system.file(
    'templates/hooks.R',
    package = 'specmill',
    mustWork = TRUE
  )
  tg_find_function_defs_in_file(template)$run_hook$expr
}

automatic_hooks <- function(op, spec, cases, definitions) {
  chains <- lapply(
    Filter(length, spec$hooks[[op$name]]),
    unlist,
    use.names = FALSE
  )
  if (
    !length(chains) &&
      !length(spec$normalize_inputs) &&
      !length(spec$validate_inputs) &&
      !length(spec$result_formatter) &&
      !length(spec$result_order)
  ) {
    return(cases)
  }
  callback <- if (length(chains)) spec$hook_callback %or% 'run_hook'
  standard <- FALSE
  if (identical(callback, 'run_hook')) {
    standard <- identical(
      definitions[[callback]]$expr,
      automatic_hook_executor()
    )
  }
  plan <- list(
    chains = chains,
    callback = callback,
    standard = standard,
    normalize = unlist(spec$normalize_inputs, use.names = FALSE),
    validate = spec$validate_inputs,
    formatter = spec$result_formatter
  )
  gaps <- automatic_hook_gaps(op, spec, plan)
  external <- setdiff(c(plan$normalize, callback), names(definitions))
  if (length(external)) {
    return(c(
      list(automatic_gap(paste(
        'Use a client-local function or reviewed contract for',
        paste(external, collapse = ', ')
      ))),
      gaps
    ))
  }
  combined <- identical(spec$post_response_scope, 'combined')
  stage <- function(name) {
    if (length(chains[[name]])) c(name, if (standard) chains[[name]])
  }
  per_request <- c(
    stage('pre_request'),
    spec$helper,
    if (!combined) stage('post_response')
  )
  checks <- list()
  for (i in seq_along(cases)) {
    item <- cases[[i]]
    if (is.null(item$data)) {
      next
    }
    cases[[i]]$data$hooks <- plan
    single <- item$layer == 'wrapper' && item$case == 'request'
    if (
      !single &&
        (!identical(item$run, 'sequence') ||
          !item$case %in% c('pages', 'over', 'pages per batch') ||
          !is.null(item$data$error))
    ) {
      next
    }
    data <- cases[[i]]$data
    data$wires <- data$request <- NULL
    data$ids <- data$ids %or% 1L
    # A single page returns directly from send(). In a batch the early
    # return belongs to the nested fetch(), so the batch still finalizes.
    finalize <- !length(op$paginate) ||
      length(op$iterate) ||
      isTRUE(data$inputs$all_pages)
    data$formatted <- finalize && length(plan$formatter) > 0L
    data$events <- unname(c(
      plan$normalize,
      plan$validate,
      rep(per_request, length(data$ids)),
      if (finalize) stage('post_combine'),
      if (finalize) plan$formatter,
      if (combined && finalize) stage('post_response')
    ))
    if (single && length(spec$result_order)) {
      data$order <- automatic_order_fixture(spec$result_order)
    }
    checks[[length(checks) + 1L]] <- automatic_case('hooks', item$case, data)
  }
  c(cases, checks, gaps)
}
