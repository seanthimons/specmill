automatic_mask_fields <- function(value, op) {
  if (!is.list(value)) {
    return(value)
  }
  for (i in seq_along(value)) {
    value[i] <- list(
      if (credential_example_name(names(value)[i], op)) {
        'offline-dummy'
      } else {
        automatic_mask_fields(value[[i]], op)
      }
    )
  }
  value
}

# Always check the wiring of the public export. Share only the more expensive
# fault sequences, and only across identical effective policies and helpers.
automatic_policies <- function(op, cases) {
  if (!length(cases) || is.null(cases[[1L]]$data)) {
    return(cases)
  }
  data <- cases[[1L]]$data
  if (!identical(cases[[1L]]$layer, 'wrapper')) {
    return(cases)
  }
  controls <- op$request_controls
  cases[[1L]]$data$controls <- controls
  if (!is.null(op$response_cache)) {
    cases[[1L]]$data$cached <- list(
      operation = op$id,
      settings = op$response_cache
    )
  }
  base <- automatic_http(op, data)
  if (!is.null(base$reason)) {
    return(cases)
  }
  # Compare the declaration independently of the observed Authorization
  # header. Public operations must also stay public.
  cases[[1L]]$data$check_auth <- TRUE
  if (!is.null(op$auth)) {
    cases[[1L]]$data$auth <- lapply(op$auth, function(requirement) {
      lapply(requirement, function(scheme) {
        scheme$flow <- NULL
        scheme
      })
    })
  }
  add <- function(layer, id, policy, value = base$data, ...) {
    item <- automatic_case(layer, id, c(value, list(task = id, ...)))
    item$run <- 'policy'
    item$share <- digest::digest(
      list(data$helper, layer, id, policy),
      algo = 'xxhash64'
    )
    cases[[length(cases) + 1L]] <<- item
  }
  if (length(op$auth) && all(lengths(op$auth) > 0L)) {
    add('authentication', 'missing', op$auth)
    for (index in seq_along(op$auth)[-1L]) {
      alternative <- automatic_http(op, data, index)$data
      add('authentication', paste('alternative', index), op$auth, alternative)
    }
  }
  retries <- controls$max_retries %or% 0L
  writes <- isTRUE(controls$retry_writes)
  enabled <- retries > 0L &&
    (op$method %in% c('GET', 'HEAD', 'OPTIONS', 'PUT', 'DELETE') || writes)
  retry <- list(op$method, retries, writes, op$iterate$on_error)
  policy <- op$iterate$on_error
  base$data$drop <- identical(
    if (is.list(policy)) policy$single else policy,
    'drop'
  )
  if (retries > 3L) {
    base$data$retry_override <- 3L
  }
  if (!enabled) {
    add('retry', 'single attempt', retry)
  } else {
    attempts <- as.integer(min(3, retries) + 1L)
    add('retry', 'recover', retry, attempts = attempts)
    add('retry', 'exhausted', retry, attempts = attempts)
  }
  if (is.null(op$response_cache)) {
    return(cases)
  }
  other <- Find(
    function(x) {
      x$layer == 'wrapper' &&
        startsWith(x$case, 'vary ') &&
        !is.null(x$data) &&
        !identical(x$data$request, data$request)
    },
    cases
  )
  changed <- if (!is.null(other)) automatic_http(op, other$data)$data
  if (is.null(changed)) {
    cases[[length(cases) + 1L]] <- automatic_gap(
      'Supply a distinct valid input to check the cache key',
      'cache',
      'changed input'
    )
  }
  add(
    'cache',
    'reuse',
    list(op$response_cache, is.null(changed), op$auth, op$method),
    changed = changed
  )
  cases
}
