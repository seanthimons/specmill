# Client code returns descriptors, never text to print or log.
local_checks <- function() {
  result <- function(
    id,
    outcome,
    reason,
    kind = NA_character_,
    size = NA_real_,
    path = NA_character_
  ) {
    base::data.frame(
      id = base::paste0('local.', id),
      kind = kind,
      outcome = outcome,
      reason = reason,
      size_bytes = size,
      path = path
    )
  }
  failed <- base::new.env(parent = base::emptyenv())
  factory <- base::get0(
    '.sitrep_checks',
    envir = namespace,
    mode = 'function',
    inherits = FALSE
  )
  registry <- quiet(factory(), failed)
  if (base::identical(registry, failed)) {
    base::return(result(
      '#registry',
      'error',
      'Local check registration failed'
    ))
  }
  if (!base::is.list(registry) || base::is.object(registry)) {
    base::return(result(
      '#registry',
      'invalid',
      'Expected a named list of local checks'
    ))
  }
  if (!base::length(registry)) {
    base::return(result('', '', '')[0L, ])
  }
  ids <- base::names(registry)
  duplicate <- base::duplicated(ids) | base::duplicated(ids, fromLast = TRUE)
  file_result <- function(id, path) {
    if (
      base::is.null(path) ||
        (base::is.character(path) &&
          base::length(path) == 1L &&
          (base::is.na(path) || !base::nzchar(path)))
    ) {
      base::return(result(id, 'unset', 'Database path is unset', 'file'))
    }
    # Do not echo URIs, connection strings or network paths even with show_paths.
    if (
      !base::is.character(path) ||
        base::length(path) != 1L ||
        base::grepl(
          '^[/\\\\]{2}|[:?#=;|[:cntrl:]]',
          base::sub('^[A-Za-z]:[/\\\\]', '', path)
        )
    ) {
      base::return(result(id, 'invalid', 'Expected a local file path'))
    }
    path <- base::path.expand(path[[1L]])
    shown <- if (show_paths) path else NA_character_
    if (!base::file.exists(path)) {
      base::return(result(
        id,
        'missing',
        'File does not exist',
        'file',
        path = shown
      ))
    }
    info <- base::file.info(path, extra_cols = FALSE)
    if (!base::isFALSE(info$isdir)) {
      base::return(result(
        id,
        'unreadable',
        'Expected a regular file',
        'file',
        path = shown
      ))
    }
    if (base::file.access(path, 4L) != 0L) {
      base::return(result(
        id,
        'unreadable',
        'File is not readable',
        'file',
        info$size,
        shown
      ))
    }
    result(id, 'readable', 'File is readable', 'file', info$size, shown)
  }
  inspect <- function(i) {
    id <- ids[[i]]
    index <- base::paste0('#', i)
    if (
      base::is.null(id) ||
        base::is.na(id) ||
        !base::grepl('^[A-Za-z][A-Za-z0-9_.-]*$', id)
    ) {
      base::return(result(
        index,
        'invalid',
        'Expected a simple local check name'
      ))
    }
    if (duplicate[[i]]) {
      base::return(result(index, 'invalid', 'Duplicate local check name'))
    }
    if (base::grepl('^(service|probe|local)[.]', id) || id %in% checks$id) {
      base::return(result(index, 'invalid', 'Reserved check name'))
    }
    check <- registry[[i]]
    if (!base::is.function(check) || base::length(base::formals(check))) {
      base::return(result(
        id,
        'invalid',
        'Expected a function without arguments'
      ))
    }
    value <- quiet(check(), failed)
    if (base::identical(value, failed)) {
      base::return(result(id, 'error', 'Local check failed'))
    }
    invalid <- result(id, 'invalid', 'Expected one file, env or flag result')
    if (
      !base::is.list(value) ||
        base::is.object(value) ||
        base::length(value) != 1L
    ) {
      base::return(invalid)
    }
    kind <- base::names(value)
    input <- value[[1L]]
    if (base::is.object(input)) {
      base::return(invalid)
    }
    if (base::identical(kind, 'file')) {
      base::return(file_result(id, input))
    }
    if (
      base::identical(kind, 'env') &&
        base::is.character(input) &&
        base::length(input) == 1L &&
        !base::is.na(input) &&
        base::grepl('^[A-Za-z_][A-Za-z0-9_]*$', input)
    ) {
      set <- base::nzchar(base::Sys.getenv(input[[1L]]))
      base::return(result(
        id,
        if (set) 'set' else 'unset',
        'Presence only',
        'env'
      ))
    }
    if (base::identical(kind, 'flag') && flag(input)) {
      base::return(result(
        id,
        if (input) 'pass' else 'fail',
        'Local condition',
        'flag'
      ))
    }
    invalid
  }
  rows <- base::lapply(base::seq_along(registry), function(i) {
    quiet(
      inspect(i),
      result(base::paste0('#', i), 'error', 'Local check failed')
    )
  })
  base::do.call(base::rbind, rows)
}
local <- local_checks()
