# Install a generated client with its runtime dependencies in isolation.
standalone_library <- function(root) {
  library <- tempfile('standalone-client-library-')
  dir.create(library)
  install_log <- tempfile('client-install-')
  status <- system2(
    file.path(
      R.home('bin'),
      if (.Platform$OS.type == 'windows') 'R.exe' else 'R'
    ),
    c('CMD', 'INSTALL', paste0('--library=', shQuote(library)), shQuote(root)),
    stdout = install_log,
    stderr = install_log
  )
  if (status != 0L) {
    stop(paste(readLines(install_log), collapse = '\n'))
  }
  libraries <- .libPaths()[!file.exists(file.path(.libPaths(), 'specmill'))]
  runtime_packages <- c('httr2', 'jsonlite', 'curl')
  stopifnot(all(
    runtime_packages %in%
      trimws(sub(
        ' *\\(.*',
        '',
        strsplit(
          read.dcf(file.path(root, 'DESCRIPTION'))[1L, 'Imports'],
          ',',
          fixed = TRUE
        )[[1L]]
      ))
  ))
  dependencies <- unique(c(
    runtime_packages,
    unlist(tools::package_dependencies(
      runtime_packages,
      utils::installed.packages(),
      which = c('Depends', 'Imports', 'LinkingTo'),
      recursive = TRUE
    ))
  ))
  for (package in setdiff(dependencies, 'R')) {
    source <- find.package(package)
    if (!dirname(source) %in% libraries) {
      stopifnot(file.copy(source, library, recursive = TRUE))
    }
  }
  c(library, libraries)
}
