# All application and recovery paths use the same containment check.
project_path <- function(root, relative) {
  root <- normalizePath(root, winslash = '/', mustWork = TRUE)
  if (
    !is.character(relative) ||
      length(relative) != 1L ||
      is.na(relative) ||
      !nzchar(relative) ||
      grepl('(^[/\\\\]|:|[\r\n]|(^|[/\\\\])\\.\\.?([/\\\\]|$))', relative)
  ) {
    stop('Unsafe project path: ', relative, call. = FALSE)
  }
  path <- file.path(root, relative)
  ancestor <- path
  while (!identical(ancestor, root)) {
    if (isTRUE(fs::is_link(ancestor))) {
      stop('Symlink in project path: ', relative)
    }
    if (file.exists(ancestor)) {
      resolved <- normalizePath(ancestor, winslash = '/', mustWork = TRUE)
      if (!startsWith(paste0(resolved, '/'), paste0(root, '/'))) {
        stop('Path escapes project root: ', relative)
      }
    }
    ancestor <- dirname(ancestor)
  }
  path
}

file_text <- function(path) {
  paste(readLines(path, warn = FALSE, encoding = 'UTF-8'), collapse = '\n')
}
text_hash <- function(text) {
  digest::digest(
    enc2utf8(gsub('\r\n?', '\n', text)),
    algo = 'sha256',
    serialize = FALSE
  )
}
output_hash <- function(path) {
  if (file.exists(path)) text_hash(file_text(path)) else NULL
}
owned_output <- function(path, entry) {
  !is.null(entry) && identical(output_hash(path), entry$hash)
}

recovery_journals <- function(root) {
  directories <- list.files(
    root,
    '^\\.specmill-',
    all.files = TRUE,
    full.names = FALSE
  )
  directories[vapply(
    directories,
    function(x) file.exists(project_path(root, paste0(x, '/recovery.rds'))),
    logical(1)
  )]
}

# Recovery validates the entire journal before restoring the first destination.
#' @rdname apply_files
#' @name apply_files
#' @export
recover_client <- function(root, mode = c('plan', 'apply')) {
  mode <- match.arg(mode)
  root <- normalizePath(root, winslash = '/', mustWork = TRUE)
  journals <- recovery_journals(root)
  plans <- lapply(journals, function(journal) {
    records <- readRDS(project_path(root, paste0(journal, '/recovery.rds')))
    if (!is.list(records)) {
      stop('Invalid recovery journal: ', journal)
    }
    lapply(records, function(entry) {
      if (
        !is.list(entry) ||
          !is.logical(entry$existed) ||
          length(entry$existed) != 1L ||
          is.na(entry$existed)
      ) {
        stop('Invalid recovery record')
      }
      # Legacy journals used absolute paths. Accept only contained paths.
      relative <- function(path) {
        if (!is.character(path) || length(path) != 1L || is.na(path)) {
          stop('Invalid recovery path')
        }
        path <- gsub('\\\\', '/', path)
        if (startsWith(path, paste0(root, '/'))) {
          substring(path, nchar(root) + 2L)
        } else {
          path
        }
      }
      destination <- project_path(root, relative(entry$path))
      backup <- project_path(root, relative(entry$backup))
      if (!startsWith(backup, paste0(root, '/', journal, '/'))) {
        stop('Backup is outside its recovery journal')
      }
      if (
        entry$existed &&
          (!file.exists(backup) ||
            (!is.null(entry$hash) &&
              !identical(output_hash(backup), entry$hash)))
      ) {
        stop('Missing or changed recovery backup: ', backup)
      }
      list(path = destination, backup = backup, existed = entry$existed)
    })
  })
  if (mode == 'plan') {
    return(stats::setNames(plans, journals))
  }
  lock <- acquire_lock(root)
  if (is.null(lock)) {
    stop(
      'Project apply lock exists; inspect the interrupted process before recovery. ',
      'If no writer is running, clear_generation_lock() removes it; see the ',
      'Troubleshooting guide, "Interrupted apply and recovery".'
    )
  }
  on.exit(unlink(lock, recursive = TRUE), add = TRUE)
  for (i in seq_along(plans)) {
    for (entry in plans[[i]]) {
      if (entry$existed) {
        if (
          !file.copy(entry$backup, entry$path, overwrite = TRUE) ||
            !identical(output_hash(entry$backup), output_hash(entry$path))
        ) {
          stop('Recovery failed; journal retained')
        }
      } else if (file.exists(entry$path) && unlink(entry$path) != 0L) {
        stop('Recovery removal failed; journal retained')
      }
    }
    unlink(project_path(root, journals[[i]]), recursive = TRUE)
  }
  invisible(stats::setNames(plans, journals))
}

# Takes the project lock and records its owner, or returns NULL when it is held.
acquire_lock <- function(root) {
  lock <- file.path(root, '.specmill-lock')
  if (!dir.create(lock, showWarnings = FALSE)) {
    return(NULL)
  }
  writeLines(
    c(as.character(Sys.getpid()), Sys.info()[['nodename']]),
    file.path(lock, 'owner')
  )
  lock
}

#' Clear a stale generation lock
#'
#' Removes the `.specmill-lock` directory an interrupted apply left behind. It
#' refuses unless the lock holds nothing but its owner record and the recorded
#' process is no longer running on this machine. A lock is never cleared
#' implicitly.
#'
#' @param root Explicit existing client root directory.
#' @return `TRUE` invisibly when a lock was removed, `FALSE` when none existed.
#' @details A lock written before owner records existed is empty and is
#'   removed after the same checks; confirm no writer is running first. A lock
#'   recorded on another machine is refused, because its process cannot be
#'   checked from here. Run [recover_client()] afterwards to restore any
#'   journal.
#' @seealso [Step-by-step guide](https://seanthimons.github.io/specmill/articles/troubleshooting.html).
#' @export
clear_generation_lock <- function(root) {
  root <- normalizePath(root, winslash = '/', mustWork = TRUE)
  lock <- file.path(root, '.specmill-lock')
  if (!dir.exists(lock)) {
    return(invisible(FALSE))
  }
  if (fs::is_link(lock)) {
    cli::cli_abort('The lock at {.path {lock}} is a link; inspect it by hand.')
  }
  extra <- setdiff(list.files(lock, all.files = TRUE, no.. = TRUE), 'owner')
  if (length(extra)) {
    cli::cli_abort(
      'The lock at {.path {lock}} holds unexpected files: {.file {extra}}.'
    )
  }
  record <- file.path(lock, 'owner')
  # ponytail: a lock with no owner record is cleared as a pre-owner-record
  # leftover; a writer between creating the lock and recording itself looks
  # the same for an instant. Add an age check if that ever bites.
  if (file.exists(record)) {
    owner <- readLines(record, warn = FALSE)
    pid <- suppressWarnings(as.integer(owner[1L]))
    if (length(owner) != 2L || is.na(pid)) {
      cli::cli_abort('The lock owner record at {.path {record}} is unreadable.')
    }
    if (!identical(owner[2L], Sys.info()[['nodename']])) {
      cli::cli_abort(
        'The lock was taken on {.val {owner[2L]}}; clear it from that machine.'
      )
    }
    # ponytail: a recycled process id reads as a live owner; the guide's manual
    # removal covers that case.
    alive <- if (.Platform$OS.type == 'windows') {
      any(grepl(
        paste0('\\b', pid, '\\b'),
        suppressWarnings(system2(
          'tasklist',
          c('/FI', shQuote(paste('PID eq', pid)), '/NH'),
          stdout = TRUE,
          stderr = FALSE
        ))
      ))
    } else {
      status <- system2('ps', c('-p', pid), stdout = FALSE, stderr = FALSE)
      # Only status 1 means no such process; anything else is a failed check.
      if (!status %in% 0:1) {
        cli::cli_abort(
          'Could not check whether process {pid} is running; inspect {.path {lock}} by hand.'
        )
      }
      status == 0L
    }
    if (alive) {
      cli::cli_abort('Process {pid} still holds the lock at {.path {lock}}.')
    }
  }
  unlink(lock, recursive = TRUE)
  invisible(TRUE)
}

#' Apply owned output and recover interrupted changes
#'
#' Plan or apply contained file changes with ownership checks, backups, an
#' exclusive lock, and recovery validation.
#'
#' @param root Explicit existing client root directory.
#' @param mode Check or plan without writes; apply validated output.
#' @param desired Named list of relative paths and generated text.
#' @param remove Relative paths to remove only if owned.
#' @param headers Reserved compatibility argument; headers alone never establish ownership.
#' @param owned Optional client ownership predicate for existing files.
#' @param validate Optional zero-argument input revalidation called after acquiring the apply lock and before any file changes.
#' @return apply_files() returns file/path/action records, including manifest changes. recover_client() returns journal-keyed restoration plans (invisibly for apply), with path, backup, and existed fields. Invalid recovery data or failed restoration raises an error and retains the journal.
#' @details Most callers should use generate_client() for reconciliation.
#'   apply_files() parses R output before mutation and checks manifest ownership;
#'   headers alone do not authorize replacement. A custom owned predicate is an
#'   advanced client trust boundary. Apply refuses conflicting protected writes.
#'   Recovery plan validates journals and returns restoration actions; recovery
#'   apply restores backups and removes completed journals. Clear a stale lock
#'   with [clear_generation_lock()]. Never delete journals to bypass recovery.
#'   There is no cross-file filesystem transaction.
#' @note Ownership is recorded in .specmill/manifest.json. Locks and transaction
#'   journals use the .specmill- prefix.
#' @seealso [Step-by-step guide](https://seanthimons.github.io/specmill/articles/troubleshooting.html).
#' @name apply_files
#' @export
apply_files <- function(
  root,
  desired,
  remove = character(),
  mode = c('check', 'plan', 'apply'),
  headers = '# Generated with specmill; do not edit by hand.',
  owned = NULL,
  validate = NULL
) {
  mode <- match.arg(mode)
  root <- normalizePath(root, winslash = '/', mustWork = TRUE)
  if (length(recovery_journals(root))) {
    stop(
      'Unresolved recovery journal; use recover_client(root) to review recovery'
    )
  }
  if (
    !is.list(desired) ||
      (length(desired) &&
        (is.null(names(desired)) || !all(nzchar(names(desired))))) ||
      !is.character(remove)
  ) {
    stop('Expected named output text and relative removal paths')
  }
  relatives <- c(names(desired), remove)
  paths <- vapply(
    relatives,
    function(path) project_path(root, path),
    character(1)
  )
  normalized <- tolower(as.character(fs::path_norm(paths)))
  if (anyDuplicated(normalized)) {
    collisions <- duplicated(normalized) |
      duplicated(normalized, fromLast = TRUE)
    stop(
      'Output paths collide (including case) or overlap removals: ',
      paste(relatives[collisions], collapse = ', ')
    )
  }
  manifest_path <- project_path(root, '.specmill/manifest.json')
  if (any(tolower(relatives) == '.specmill/manifest.json')) {
    stop('Manifest is reserved output')
  }
  manifest <- if (file.exists(manifest_path)) {
    jsonlite::read_json(manifest_path, simplifyVector = FALSE)
  } else {
    list(version = 1L, files = list())
  }
  if (!identical(as.integer(manifest$version), 1L) || !is.list(manifest$files)) {
    stop('Invalid ownership manifest')
  }
  before <- lapply(paths, output_hash)
  names(before) <- relatives
  manifest_before <- output_hash(manifest_path)
  for (name in names(desired)) {
    if (
      !is.character(desired[[name]]) ||
        length(desired[[name]]) != 1L ||
        is.na(desired[[name]])
    ) {
      stop('Output must be one text string: ', name)
    }
    desired[[name]] <- gsub('\r\n?', '\n', desired[[name]])
    if (grepl('\\.R$', name)) parse(text = desired[[name]])
  }
  adoptable <- logical(length(paths))
  entries <- lapply(seq_along(paths), function(i) {
    path <- paths[[i]]
    name <- relatives[[i]]
    exists <- file.exists(path)
    same <- i <= length(desired) &&
      exists &&
      identical(file_text(path), desired[[name]])
    previous <- manifest$files[[name]]
    verified <- !exists ||
      (!is.null(previous) && identical(before[[i]], previous$hash)) ||
      (is.null(previous) && !is.null(owned) && isTRUE(owned(path)))
    # A create-only scaffold participates in the same lock and rollback as
    # generated output but is never adopted into the ownership manifest.
    create_only <- name %in% attr(desired, 'create_only')
    if (create_only && (exists || !is.null(previous))) {
      stop('Client-owned scaffold conflicts with existing output: ', name)
    }
    # A badge protects client code, not output the manifest owns unchanged.
    owned_hash <- exists &&
      !is.null(previous) &&
      identical(before[[i]], previous$hash)
    protected <- exists &&
      !owned_hash &&
      grepl('\\.R$', name) &&
      has_protected_lifecycle(path)
    # Restored desired bytes can reconcile an existing owner's stale hash.
    adoptable[[i]] <<- !create_only &&
      (verified || (same && !is.null(previous))) &&
      !protected
    action <- if (same) {
      'unchanged'
    } else if (protected) {
      'retained'
    } else if (!verified) {
      if (i > length(desired)) 'retained' else 'protected'
    } else if (i > length(desired)) {
      if (exists) 'remove' else 'unchanged'
    } else {
      'write'
    }
    list(file = name, path = path, action = action)
  })
  for (entry in entries[adoptable]) {
    if (entry$file %in% remove) {
      manifest$files[[entry$file]] <- NULL
    } else if (entry$file %in% names(desired)) {
      manifest$files[[entry$file]] <- list(
        hash = text_hash(desired[[entry$file]]),
        operations = attr(desired, 'operations')[[entry$file]]
      )
      routes <- attr(desired, 'routes')
      routes <- routes[intersect(
        names(routes),
        attr(desired, 'operations')[[entry$file]]
      )]
      if (length(routes)) {
        manifest$files[[entry$file]]$routes <- routes
      }
      opaque_bodies <- attr(desired, 'opaque_bodies')
      opaque_bodies <- opaque_bodies[intersect(
        names(opaque_bodies),
        attr(desired, 'operations')[[entry$file]]
      )]
      if (length(opaque_bodies)) {
        manifest$files[[entry$file]]$opaque_bodies <- opaque_bodies
      }
      response_sources <- attr(desired, 'response_sources')
      response_sources <- response_sources[intersect(
        names(response_sources),
        attr(desired, 'operations')[[entry$file]]
      )]
      if (length(response_sources)) {
        manifest$files[[entry$file]]$response_sources <- lapply(
          response_sources,
          function(proof) {
            proof$selected <- as.character(fs::path_rel(proof$selected, root))
            proof$sources <- lapply(proof$sources, function(source) {
              source$source <- as.character(fs::path_rel(source$source, root))
              source
            })
            proof
          }
        )
      }
    }
  }
  manifest$files <- manifest$files[sort(
    as.character(names(manifest$files)),
    method = 'radix'
  )]
  # JSON arrays read back as lists; keep one canonical shape across scoped runs.
  manifest$files <- lapply(manifest$files, function(entry) {
    entry$operations <- unlist(entry$operations, use.names = FALSE)
    entry
  })
  manifest$toolkit_version <- as.character(utils::packageVersion('specmill'))
  if (!is.null(attr(desired, 'inputs'))) {
    manifest$inputs <- attr(desired, 'inputs')
  }
  if (!is.null(attr(desired, 'deferrals'))) {
    manifest$deferrals <- if (length(attr(desired, 'deferrals'))) {
      attr(desired, 'deferrals')
    }
  }
  rules <- attr(desired, 'parameter_rules', exact = TRUE)
  if (!is.null(rules)) {
    manifest$parameter_rules <- if (length(rules)) rules
  }
  bindings <- attr(desired, 'argument_bindings', exact = TRUE)
  if (!is.null(bindings)) {
    manifest$argument_bindings <- if (length(bindings)) bindings
  }
  defaults <- attr(desired, 'query_baselines', exact = TRUE)
  if (!is.null(defaults)) {
    manifest$query_baselines <- if (length(defaults)) defaults
  }
  if (!is.null(attr(desired, 'schema_inventory'))) {
    manifest$schema_inventory <- attr(desired, 'schema_inventory')
  }
  if (!is.null(attr(desired, 'importers'))) {
    manifest$importers <- attr(desired, 'importers')
  }
  if (!is.null(attr(desired, 'callbacks'))) {
    manifest$callbacks <- attr(desired, 'callbacks')
  }
  if (!is.null(attr(desired, 'formatter'))) {
    manifest$formatter <- attr(desired, 'formatter')
  }
  desired[['.specmill/manifest.json']] <- as.character(jsonlite::toJSON(
    manifest,
    auto_unbox = TRUE,
    # Reviewed parameter values must survive read-back without rounding.
    digits = I(17L),
    pretty = TRUE,
    null = 'null'
  ))
  manifest_changed <- (length(manifest$files) > 0L ||
    length(manifest$deferrals) > 0L ||
    !is.null(manifest_before)) &&
    !identical(manifest_before, text_hash(desired[['.specmill/manifest.json']]))
  if (manifest_changed) {
    entries <- c(
      entries,
      list(list(
        file = '.specmill/manifest.json',
        path = manifest_path,
        action = 'write'
      ))
    )
  }
  if (mode != 'apply') {
    return(entries)
  }
  protected <- Filter(function(e) e$action == 'protected', entries)
  if (length(protected)) {
    stop(
      'Protected output conflicts; no files applied: ',
      paste(vapply(protected, `[[`, character(1), 'file'), collapse = ', ')
    )
  }
  pending <- Filter(function(e) e$action %in% c('write', 'remove'), entries)
  if (!length(pending)) {
    return(entries)
  }
  # Commit the one client-owned scaffold last, outside the recovery journal.
  # Neither rollback nor crash recovery may delete an author's file.
  scaffold <- attr(desired, 'create_only', exact = TRUE)
  if (length(scaffold)) {
    if (length(scaffold) != 1L || !scaffold %in% names(desired)) {
      stop('Expected one client-owned scaffold')
    }
    pending <- Filter(function(entry) entry$file != scaffold, pending)
  }
  lock <- acquire_lock(root)
  if (is.null(lock)) {
    stop(
      'Another apply holds the project lock. If an earlier apply was interrupted ',
      'and no writer is running, clear_generation_lock() removes it; see the ',
      'Troubleshooting guide, "Interrupted apply and recovery".'
    )
  }
  on.exit(unlink(lock, recursive = TRUE), add = TRUE)
  if (!is.null(validate)) {
    validate()
  }
  if (
    !identical(
      before,
      stats::setNames(lapply(paths, output_hash), relatives)
    ) ||
      !identical(manifest_before, output_hash(manifest_path))
  ) {
    stop('Stale output plan; project changed during planning')
  }
  transaction <- tempfile('.specmill-', tmpdir = root)
  if (!dir.create(transaction)) {
    stop('Cannot stage output')
  }
  backup <- list()
  complete <- FALSE
  on.exit(
    {
      if (!complete && length(backup)) {
        restored <- vapply(
          backup,
          function(entry) {
            if (entry$existed) {
              file.copy(entry$backup, entry$path, overwrite = TRUE) &&
                identical(output_hash(entry$path), entry$hash)
            } else {
              !file.exists(entry$path) || unlink(entry$path) == 0L
            }
          },
          logical(1)
        )
        if (!all(restored)) {
          warning('Rollback failed; recovery journal retained')
        }
      }
      if (complete) unlink(transaction, recursive = TRUE)
    },
    add = TRUE
  )
  for (i in seq_along(pending)) {
    entry <- pending[[i]]
    copy <- file.path(transaction, paste0(i, '.backup'))
    existed <- file.exists(entry$path)
    if (existed && !file.copy(entry$path, copy)) {
      stop('Cannot back up output')
    }
    backup[[i]] <- list(
      path = entry$path,
      existed = existed,
      backup = copy,
      hash = output_hash(entry$path)
    )
    if (entry$action == 'write') {
      writeLines(
        enc2utf8(desired[[entry$file]]),
        file.path(transaction, paste0(i, '.new')),
        useBytes = TRUE
      )
    }
  }
  saveRDS(backup, file.path(transaction, 'recovery.rds'))
  for (i in seq_along(pending)) {
    entry <- pending[[i]]
    # Revalidate containment immediately before touching each destination.
    project_path(root, entry$file)
    if (entry$action == 'remove') {
      if (unlink(entry$path) != 0L) stop('Cannot remove output')
    } else {
      dir.create(dirname(entry$path), recursive = TRUE, showWarnings = FALSE)
      if (
        !file.copy(
          file.path(transaction, paste0(i, '.new')),
          entry$path,
          overwrite = TRUE
        ) ||
          !identical(output_hash(entry$path), text_hash(desired[[entry$file]]))
      ) {
        stop('Cannot verify applied output')
      }
    }
  }
  if (length(scaffold)) {
    staged <- file.path(transaction, 'client.new')
    writeLines(enc2utf8(desired[[scaffold]]), staged, useBytes = TRUE)
    destination <- project_path(root, scaffold)
    dir.create(dirname(destination), recursive = TRUE, showWarnings = FALSE)
    # A hard link publishes the verified bytes without a check-then-copy race.
    if (
      !identical(output_hash(staged), text_hash(desired[[scaffold]])) ||
        file.exists(destination) ||
        !suppressWarnings(file.link(staged, destination))
    ) {
      stop('Cannot create client-owned scaffold without replacement: ', scaffold)
    }
  }
  complete <- TRUE
  entries
}
