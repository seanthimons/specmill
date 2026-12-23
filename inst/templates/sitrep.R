#' Report local client configuration and service checks
#'
#' Print a point-in-time situation report. Credential presence does not
#' establish validity. This function never logs in or refreshes tokens.
#' @param online Allow approved network checks. Defaults to FALSE. Dry-run
#'   mode always disables network checks.
#' @param log_file Optional explicit path to write the same report. By
#'   default no file is created.
#' @return Invisibly, a list with timestamp, package and session information,
#'   credential presence and a checks data frame. Target sources are
#'   default, override or unresolved. URLs and credential values are omitted.
#' @examples
#' CLIENT_PREFIX_sitrep(online = FALSE)
#' @export
CLIENT_PREFIX_sitrep <- function(online = FALSE, log_file = NULL) {
  settings <- SITREP_SETTINGS
  package <- 'CLIENT_PREFIX'
  flag <- function(x) base::is.logical(x) && base::length(x) == 1L && !base::is.na(x)
  if (!flag(online)) base::stop('online must be TRUE or FALSE', call. = FALSE)
  if (!base::is.null(log_file) && !(base::is.character(log_file) &&
      base::length(log_file) == 1L && !base::is.na(log_file) && base::nzchar(log_file))) {
    base::stop('log_file must be one nonempty path', call. = FALSE)
  }
  session <- function(service) {
    key <- service$dry_env
    if (base::is.na(key)) {
      return(base::list(dry = NA, verbose = NA, target = 'unresolved'))
    }
    prefix <- base::tolower(base::sub('_DRY_RUN$', '', key))
    option <- function(name, default) base::getOption(base::paste0(prefix, '.', name), default)
    dry <- option('dry_run', base::tolower(base::Sys.getenv(key)) %in% base::c('true', '1', 'yes'))
    verbose <- option('run_verbose', FALSE)
    if (!flag(dry) || !flag(verbose)) {
      base::stop('dry_run and run_verbose options must be TRUE or FALSE', call. = FALSE)
    }
    controls <- option('request', base::list())
    target <- service$source
    if (!base::is.list(controls) || base::anyDuplicated(base::names(controls))) {
      target <- 'unresolved'
    } else if (service$runtime && !base::is.null(controls[['base_url']])) {
      url <- controls[['base_url']]
      valid <- base::is.character(url) && base::length(url) == 1L && !base::is.na(url) &&
        base::grepl('^https?://([A-Za-z0-9.-]+|\\[[0-9A-Fa-f:]+\\])(:[0-9]+)?(/[^?#]*)?$', url) &&
        !base::grepl('[[:space:]{}\\\\]', url) && !base::grepl('%(?![0-9A-Fa-f]{2})', url, perl = TRUE)
      if (valid) valid <- !base::is.null(base::tryCatch(curl::curl_parse_url(url), error = function(e) NULL)) &&
        !base::grepl(':0$', base::sub('^https?://([^/]+).*$', '\\1', url))
      target <- if (valid) 'override' else 'unresolved'
    }
    base::list(dry = base::isTRUE(dry), verbose = base::isTRUE(verbose), target = target)
  }
  sessions <- base::lapply(settings$services, session)
  field <- function(name, type) base::vapply(sessions, `[[`, type, name, USE.NAMES = FALSE)
  common <- function(values) if (base::length(base::unique(values)) == 1L) values[[1L]] else NA
  credentials <- base::data.frame(
    variable = settings$credentials,
    set = base::vapply(settings$credentials, function(key) base::nzchar(base::Sys.getenv(key)),
                       base::logical(1), USE.NAMES = FALSE)
  )
  checks <- base::data.frame(
    id = base::paste0('service.', base::names(sessions)),
    service = base::names(sessions), target = field('target', ''),
    dry_run = field('dry', FALSE), verbose = field('verbose', FALSE),
    outcome = 'skipped', reason = 'No approved probe',
    http_status = NA_integer_, elapsed_ms = NA_real_
  )
  namespace <- base::parent.env(base::environment())
  version <- if (base::isNamespace(namespace)) {
    base::unname(base::getNamespaceVersion(namespace))
  } else 'development'
  report <- base::list(
    timestamp = base::format(base::Sys.time(), '%Y-%m-%dT%H:%M:%SZ', tz = 'UTC'),
    package = package, version = version, r_version = base::R.version.string,
    platform = base::R.version$platform, dry_run = common(checks$dry_run),
    verbose = common(checks$verbose), credentials = credentials, checks = checks
  )
  lines <- base::c(
    base::paste(package, 'situation report', report$timestamp),
    base::paste('Version', version, '|', report$r_version, '|', report$platform),
    base::paste('Dry run', report$dry_run, '| Verbose', report$verbose),
    'Credentials (presence only, validity unknown)',
    if (base::nrow(credentials)) {
      base::paste(' ', credentials$variable, base::ifelse(credentials$set, 'set', 'unset'))
    } else '  None configured',
    'Service checks',
    base::paste(' ', checks$id, checks$target, checks$outcome, '-', checks$reason,
      if (base::is.na(report$dry_run) || base::is.na(report$verbose)) {
        base::paste('| Dry run', checks$dry_run, '| Verbose', checks$verbose)
      } else '')
  )
  base::writeLines(lines)
  if (!base::is.null(log_file)) {
    base::tryCatch(base::suppressWarnings(base::writeLines(lines, log_file)),
      error = function(e) base::stop('Cannot write situation report', call. = FALSE))
  }
  base::invisible(report)
}
