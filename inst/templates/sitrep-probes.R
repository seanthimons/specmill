# No helper, auth, hooks, cache, retry or response decoder participates.
  quiet <- function(expr) {
    base::tryCatch(base::suppressMessages(base::suppressWarnings({
      utils::capture.output(value <- expr)
      value
    })), error = function(e) NULL)
  }
  resolve <- function(target) {
    state <- sessions[[target$service]]
    if (state$invalid) base::return(NULL)
    url <- state$url
    source <- 'override'
    if (base::is.null(url) && !base::is.null(target$resolver)) {
      spec <- target$resolver
      resolver <- base::get0(spec$name, envir = namespace, mode = 'function', inherits = FALSE)
      url <- quiet(resolver(spec$key, target$server))
      if (!valid_url(url)) base::return(NULL)
      if (!base::is.null(spec$relative) && base::nzchar(spec$relative)) {
        url <- base::paste0(base::sub('^(https?://[^/]+).*$', '\\1', url), spec$relative)
      }
    }
    if (base::is.null(url)) url <- target$override
    if (base::is.null(url)) {
      if (!base::is.null(target$server$diagnostic)) base::return(NULL)
      url <- target$server$url
      source <- 'default'
    }
    if (!valid_url(url)) base::return(NULL)
    host <- base::tolower(base::sub('[.]$', '', curl::curl_parse_url(url)$host))
    local_only <- base::grepl('(^|[.])localhost$|[.]local$|^(0|127)[.]|^169[.]254[.]', host) ||
      base::grepl('^\\[(::1?\\]|::ffff:(0|127|169[.]254)[.]|fe[89ab][0-9a-f]:)', host)
    base::list(url = url, source = source, local_only = local_only)
  }
  # Results contain only a status and duration. Drop incoming body chunks.
  fetch <- function(jobs) {
    pool <- curl::new_pool(total_con = 4L, host_con = 4L, multiplex = FALSE)
    results <- base::vector('list', base::length(jobs))
    launch <- function(i) {
      job <- jobs[[i]]
      start <- base::proc.time()[['elapsed']]
      finish <- function(status = NA_integer_, timeout = FALSE) {
        elapsed <- base::round(1000 * (base::proc.time()[['elapsed']] - start))
        results[[i]] <<- base::list(status = base::as.integer(status),
                                  elapsed = elapsed, timeout = timeout)
        base::invisible(NULL)
      }
      base::tryCatch({
        handle <- curl::new_handle(url = job$url, customrequest = job$method,
          nobody = job$method == 'HEAD', followlocation = FALSE, maxredirs = 0L,
          netrc = 0L, httpauth = 0L, proxy = '', fresh_connect = TRUE, forbid_reuse = TRUE,
          timeout_ms = 5000L, connecttimeout_ms = 5000L)
        curl::multi_add(handle, pool = pool, data = function(...) NULL,
          done = function(response) finish(response$status_code),
          fail = function(msg) finish(timeout = base::grepl('timed out|timeout', msg, ignore.case = TRUE)))
        handle
      }, error = function(e) finish())
    }
    # Isolated pools cannot dispatch other pending requests in this session.
    handles <- base::lapply(base::seq_along(jobs), launch)
    quiet(curl::multi_run(timeout = 5.25, pool = pool))
    for (i in base::seq_along(handles)) {
      if (base::is.null(results[[i]])) {
        quiet(curl::multi_cancel(handles[[i]]))
        results[[i]] <- base::list(status = NA_integer_, elapsed = 5000, timeout = TRUE)
      }
    }
    results
  }
  classify <- function(result, method, purpose) {
    code <- result$status
    if (base::is.na(code)) {
      if (result$timeout) base::c('timeout', 'Five-second probe timeout')
      else base::c('transport_error', 'No HTTP response')
    } else if (code >= 200L && code < 300L) {
      if (purpose == 'health') base::c('healthy', 'Approved health route succeeded')
      else base::c('reachable', 'Reachability only, health unknown')
    } else if (code == 401L) base::c('authentication_required', 'Authentication required')
    else if (code == 403L) base::c('access_denied', 'Access denied')
    else if (code == 405L && method == 'HEAD') base::c('head_unsupported', 'HEAD not supported')
    else if (code == 429L) base::c('throttled', 'Rate limit reached')
    else if (code >= 500L) base::c('server_error', 'Server error')
    else if (code >= 300L && code < 400L) base::c('redirect', 'Redirect not followed')
    else base::c('http_error', 'Unexpected HTTP response')
  }
  jobs <- base::list()
  rows <- base::list()
  covered <- base::character()
  for (id in base::names(settings$probes)) {
    probe <- settings$probes[[id]]
    ids <- probe$services
    covered <- base::union(covered, ids)
    selected <- checks[base::match(ids, checks$service), , drop = FALSE]
    row <- base::data.frame(
      id = base::paste0('probe.', id), api = probe$api,
      service = if (base::length(ids)) base::paste(ids, collapse = ',') else probe$api,
      component = id, method = probe$method, purpose = probe$purpose,
      target = 'unresolved', dry_run = common(selected$dry_run),
      verbose = common(selected$verbose), outcome = 'skipped',
      reason = 'Unresolved target', http_status = NA_integer_, elapsed_ms = NA_real_
    )
    sources <- base::unique(selected$target)
    if (base::length(sources) == 1L) row$target <- sources
    if (!base::is.null(probe$blocked)) {
      row$reason <- probe$blocked
    } else if (!online) {
      row$reason <- 'Offline'
    } else if (base::any(selected$dry_run %in% TRUE)) {
      row$reason <- 'Dry run'
    } else if (!base::anyNA(selected$dry_run)) {
      resolved <- base::lapply(probe$targets, function(target) quiet(resolve(target)))
      if (!base::any(base::vapply(resolved, base::is.null, base::logical(1)))) {
        urls <- base::unique(base::vapply(resolved, `[[`, '', 'url'))
        sources <- base::unique(base::vapply(resolved, `[[`, '', 'source'))
        if (base::length(urls) != 1L) {
          row$reason <- 'Ambiguous targets'
          row$target <- 'unresolved'
        } else if (resolved[[1L]]$local_only) {
          row$reason <- 'Local-only target'
          row$target <- 'unresolved'
        } else {
          row$target <- if (base::length(sources) == 1L) sources else 'override'
          url <- urls[[1L]]
          if (!base::is.null(probe$path)) url <- base::paste0(base::sub('/+$', '', url), probe$path)
          key <- base::paste(probe$method, url)
          jobs[[key]] <- base::list(url = url, method = probe$method, ids = base::c(jobs[[key]]$ids, id))
        }
      } else row$target <- 'unresolved'
    }
    rows[[id]] <- row
  }
  if (base::length(jobs)) {
    indices <- base::seq_along(jobs)
    for (batch in base::split(indices, base::ceiling(indices / 4))) {
      results <- fetch(jobs[batch])
      for (i in base::seq_along(batch)) {
        for (id in jobs[[batch[[i]]]]$ids) {
          row <- rows[[id]]
          result <- results[[i]]
          status <- classify(result, row$method, row$purpose)
          row$outcome <- status[[1L]]
          row$reason <- status[[2L]]
          row$http_status <- result$status
          row$elapsed_ms <- result$elapsed
          rows[[id]] <- row
        }
      }
    }
  }
  checks <- base::rbind(checks[!checks$service %in% covered, , drop = FALSE],
                        base::do.call(base::rbind, base::unname(rows)))
  base::rownames(checks) <- NULL
