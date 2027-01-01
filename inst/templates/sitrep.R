#' Report local client configuration and service checks
#'
#' Print a point-in-time situation report. Credential presence does not
#' establish validity. This function never logs in or refreshes tokens.
#' @param online Allow approved network checks. Defaults to FALSE. Dry-run
#'   mode always disables network checks. Approved checks use no credentials,
#'   request body, retry or redirect. A base URL HEAD tests reachability only.
#' @param log_file Optional explicit path to write the same report. By
#'   default no file is created.
#' @param show_paths Include file paths for local inspection only. Defaults to
#'   FALSE. Cannot be combined with log_file.
#' @return Invisibly, a list with timestamp, package and session information,
#'   credential presence and a checks data frame. Target sources are
#'   default, override or unresolved. URLs and credential values are omitted.
#'   A probe row identifies the API, service, component, method and purpose,
#'   with outcome, reason, HTTP status and elapsed milliseconds. Missing
#'   status means no HTTP response was recorded. The local_checks data frame
#'   contains client-defined offline checks, including file size in bytes
#'   when available. Presence and file access do not establish validity.
#' @details Probes run in batches of at most four with a five-second timeout
#'   each. A successful health route is a point-in-time observation. A
#'   reachability check cannot establish application health. Clients without
#'   an approved probe report a skipped check.
#' @examples
#' CLIENT_PREFIX_sitrep(online = FALSE)
#' @export
CLIENT_PREFIX_sitrep <- function(
  online = FALSE,
  log_file = NULL,
  show_paths = FALSE
) {
  settings <- SITREP_SETTINGS
  package <- 'CLIENT_PREFIX'
  flag <- function(x) {
    base::is.logical(x) && base::length(x) == 1L && !base::is.na(x)
  }
  if (!flag(online)) {
    base::stop('online must be TRUE or FALSE', call. = FALSE)
  }
  if (
    !base::is.null(log_file) &&
      !(base::is.character(log_file) &&
        base::length(log_file) == 1L &&
        !base::is.na(log_file) &&
        base::nzchar(log_file))
  ) {
    base::stop('log_file must be one nonempty path', call. = FALSE)
  }
  if (!flag(show_paths)) {
    base::stop('show_paths must be TRUE or FALSE', call. = FALSE)
  }
  if (show_paths && !base::is.null(log_file)) {
    base::stop(
      'show_paths is for local inspection only. Omit log_file.',
      call. = FALSE
    )
  }
  namespace <- base::parent.env(base::environment())
  quiet <- function(expr, fallback = NULL) {
    # R's message sink is not a stack. Explicitly restore the caller's sink,
    # including when a callback prints a caught error directly to stderr().
    previous <- base::getConnection(base::sink.number('message'))
    output <- base::textConnection(NULL, 'w', local = TRUE)
    base::on.exit({
      base::sink(previous, type = 'message')
      base::close(output)
    })
    base::sink(output, type = 'message')
    base::tryCatch(
      base::suppressMessages(base::suppressWarnings({
        utils::capture.output({
          value <- expr
        })
        value
      })),
      error = function(e) fallback
    )
  }
  valid_url <- function(url) {
    valid <- base::is.character(url) &&
      base::length(url) == 1L &&
      !base::is.na(url) &&
      base::grepl(
        '^https?://([A-Za-z0-9.-]+|\\[[0-9A-Fa-f:]+\\])(:[0-9]+)?(/[^?#]*)?$',
        url
      ) &&
      !base::grepl('[[:space:]{}\\\\]', url) &&
      !base::grepl('%(?![0-9A-Fa-f]{2})', url, perl = TRUE)
    if (valid) {
      valid <- !base::is.null(base::tryCatch(
        curl::curl_parse_url(url),
        error = function(e) NULL
      )) &&
        !base::grepl(':0$', base::sub('^https?://([^/]+).*$', '\\1', url))
    }
    valid
  }
  local_target <- LOCAL_TARGET
  session <- function(service) {
    key <- service$dry_env
    if (base::is.na(key)) {
      base::return(base::list(
        dry = NA,
        verbose = NA,
        target = 'unresolved',
        invalid = TRUE
      ))
    }
    prefix <- base::tolower(base::sub('_DRY_RUN$', '', key))
    option <- function(name, default) {
      base::getOption(base::paste0(prefix, '.', name), default)
    }
    dry <- option(
      'dry_run',
      base::tolower(base::Sys.getenv(key)) %in% base::c('true', '1', 'yes')
    )
    verbose <- option('run_verbose', FALSE)
    if (!flag(dry) || !flag(verbose)) {
      base::stop(
        'dry_run and run_verbose options must be TRUE or FALSE',
        call. = FALSE
      )
    }
    controls <- option('request', base::list())
    target <- service$source
    local_only <- base::isTRUE(service$local_only)
    allowed <- base::c(
      'base_url',
      'timeout',
      'max_retries',
      'retry_writes',
      'retry_policy',
      'preserve_errors',
      'throttle',
      'error_hint',
      'async'
    )
    invalid <- !base::is.list(controls) ||
      (base::length(controls) &&
        (base::is.null(base::names(controls)) ||
          base::anyNA(base::names(controls)) ||
          base::anyDuplicated(base::names(controls)) ||
          base::length(base::setdiff(base::names(controls), allowed))))
    url <- if (!invalid) controls[['base_url']]
    if (!base::is.null(url) && !valid_url(url)) {
      invalid <- TRUE
    }
    if (invalid) {
      target <- 'unresolved'
    } else if (service$runtime && !base::is.null(url)) {
      target <- 'override'
      local_only <- local_target(url)
    }
    base::list(
      dry = base::isTRUE(dry),
      verbose = base::isTRUE(verbose),
      target = target,
      url = url,
      invalid = invalid,
      local_only = local_only
    )
  }
  sessions <- base::lapply(settings$services, session)
  field <- function(name, type) {
    base::vapply(sessions, `[[`, type, name, USE.NAMES = FALSE)
  }
  common <- function(values) {
    if (base::length(base::unique(values)) == 1L) values[[1L]] else NA
  }
  credentials <- base::data.frame(
    variable = settings$credentials,
    set = base::vapply(
      settings$credentials,
      function(key) base::nzchar(base::Sys.getenv(key)),
      base::logical(1),
      USE.NAMES = FALSE
    )
  )
  checks <- base::data.frame(
    id = base::paste0('service.', base::names(sessions)),
    api = base::vapply(settings$services, `[[`, '', 'api', USE.NAMES = FALSE),
    service = base::names(sessions),
    component = NA_character_,
    method = NA_character_,
    purpose = NA_character_,
    target = field('target', ''),
    dry_run = field('dry', FALSE),
    verbose = field('verbose', FALSE),
    outcome = 'skipped',
    reason = 'No approved probe',
    http_status = NA_integer_,
    elapsed_ms = NA_real_
  )
  # APPROVED_PROBES
  # LOCAL_CHECKS
  version <- if (base::isNamespace(namespace)) {
    base::unname(base::getNamespaceVersion(namespace))
  } else {
    'development'
  }
  report <- base::list(
    timestamp = base::format(
      base::Sys.time(),
      '%Y-%m-%dT%H:%M:%SZ',
      tz = 'UTC'
    ),
    package = package,
    version = version,
    r_version = base::R.version.string,
    platform = base::R.version$platform,
    dry_run = common(field('dry', FALSE)),
    verbose = common(field('verbose', FALSE)),
    credentials = credentials,
    checks = checks,
    local_checks = local
  )
  lines <- base::c(
    base::paste(package, 'situation report', report$timestamp),
    base::paste(
      'Version',
      version,
      '|',
      report$r_version,
      '|',
      report$platform
    ),
    base::paste('Dry run', report$dry_run, '| Verbose', report$verbose),
    'Credentials (presence only, validity unknown)',
    if (base::nrow(credentials)) {
      base::paste(
        ' ',
        credentials$variable,
        base::ifelse(credentials$set, 'set', 'unset')
      )
    } else {
      '  None configured'
    },
    'Service checks',
    base::vapply(
      base::seq_len(base::nrow(checks)),
      function(i) {
        row <- checks[i, ]
        parts <- base::c(
          row$id,
          if (!base::is.na(row$component)) {
            group <- if (row$api == row$service) {
              row$api
            } else {
              base::paste0(row$api, ' [', row$service, ']')
            }
            base::c(group, base::paste(row$method, row$purpose))
          },
          row$target,
          base::paste(row$outcome, '-', row$reason),
          if (!base::is.na(row$http_status)) {
            base::paste('HTTP', row$http_status)
          },
          if (!base::is.na(row$elapsed_ms)) base::paste(row$elapsed_ms, 'ms'),
          if (base::is.na(report$dry_run) || base::is.na(report$verbose)) {
            base::paste('Dry run', row$dry_run, '| Verbose', row$verbose)
          }
        )
        base::paste0('  ', base::paste(parts, collapse = ' | '))
      },
      base::character(1)
    ),
    if (base::nrow(local)) {
      base::c(
        'Local checks',
        base::vapply(
          base::seq_len(base::nrow(local)),
          function(i) {
            row <- local[i, ]
            parts <- base::c(
              row$id,
              base::paste(row$outcome, '-', row$reason),
              if (!base::is.na(row$size_bytes)) {
                base::paste(base::sprintf('%.0f', row$size_bytes), 'bytes')
              },
              if (!base::is.na(row$path)) row$path
            )
            base::paste0('  ', base::paste(parts, collapse = ' | '))
          },
          base::character(1)
        )
      )
    }
  )
  base::writeLines(lines)
  if (!base::is.null(log_file)) {
    base::tryCatch(
      base::suppressWarnings(base::writeLines(lines, log_file)),
      error = function(e) {
        base::stop('Cannot write situation report', call. = FALSE)
      }
    )
  }
  base::invisible(report)
}
