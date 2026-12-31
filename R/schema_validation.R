schema_validation_state <- new.env(parent = emptyenv())

schema_validation_operations <- function(document) {
  operations <- list()
  methods <- c(
    'get',
    'post',
    'put',
    'patch',
    'delete',
    'head',
    'options',
    'trace'
  )
  for (path in names(document$paths)) {
    for (method in intersect(names(document$paths[[path]]), methods)) {
      operations[[length(operations) + 1L]] <- list(
        key = paste(toupper(method), path),
        method = toupper(method),
        path = path,
        source_location = schema_location(
          schema_location('#/paths', path),
          method
        )
      )
    }
    for (extra in openapi_extra_operations(
      document$paths[[path]],
      path,
      document$openapi
    )) {
      operations[[length(operations) + 1L]] <- c(
        extra[c('key', 'method')],
        list(path = path),
        extra['source_location']
      )
    }
  }
  operations
}

# Internal reference targets each operation reaches, following $ref chains.
schema_validation_references <- function(document, operations) {
  direct <- new.env(parent = emptyenv())
  refs <- function(node) {
    if (!is.list(node)) {
      return(character())
    }
    ref <- node[['$ref']]
    own <- if (is.character(ref) && length(ref) == 1L && startsWith(ref, '#')) {
      ref
    }
    unique(c(own, unlist(lapply(node, refs), use.names = FALSE)))
  }
  lapply(operations, function(operation) {
    item <- document$paths[[operation$path]]
    queue <- refs(list(
      json_pointer(document, operation$source_location),
      item$parameters
    ))
    seen <- character()
    while (length(queue)) {
      ref <- queue[[1L]]
      queue <- queue[-1L]
      if (ref %in% seen) {
        next
      }
      seen <- c(seen, ref)
      if (is.null(direct[[ref]])) {
        direct[[ref]] <- refs(schema_reference_pointer(document, ref, ref))
      }
      queue <- c(queue, setdiff(direct[[ref]], seen))
    }
    sub('^#', '', utils::URLdecode(seen))
  })
}

schema_validation_findings <- function(errors, operations, document) {
  findings <- list()
  references <- NULL
  for (error in errors) {
    pointer <- error$pointer
    level <- error$level %or% 'error'
    parts <- strsplit(sub('^/', '', pointer), '/', fixed = TRUE)[[1L]]
    parts <- gsub(
      '~0',
      '~',
      gsub('~1', '/', parts, fixed = TRUE),
      fixed = TRUE
    )
    # Warnings block nothing, so they belong to no operation.
    blocking <- level == 'error'
    keys <- character()
    if (blocking && length(parts) >= 2L && identical(parts[[1L]], 'paths')) {
      matched <- Filter(
        function(op) identical(op$path, parts[[2L]]),
        operations
      )
      if (length(parts) >= 3L) {
        # An operation owns the errors at or below its own location.
        by_method <- Filter(
          function(op) {
            startsWith(
              paste0('#', pointer, '/'),
              paste0(op$source_location, '/')
            )
          },
          matched
        )
        if (length(by_method)) matched <- by_method
      }
      keys <- vapply(matched, `[[`, character(1), 'key')
    } else if (blocking && nzchar(pointer)) {
      # Shared definitions block the operations that reference them, directly
      # or through other definitions. Unreferenced and root errors block the
      # document.
      references <- references %or%
        schema_validation_references(document, operations)
      used <- vapply(
        references,
        function(targets) {
          any(pointer == targets | startsWith(pointer, paste0(targets, '/')))
        },
        logical(1)
      )
      keys <- vapply(operations[used], `[[`, character(1), 'key')
    }
    findings[[length(findings) + 1L]] <- list(
      level = level,
      message = paste0('#', pointer, ' ', error$message),
      source_location = paste0('#', pointer),
      scope = if (length(keys)) 'operation' else 'document',
      keys = as.list(keys)
    )
  }
  findings
}

schema_validator <- function() {
  if (!is.null(schema_validation_state$v8)) {
    return(schema_validation_state$v8)
  }
  read <- function(name) {
    paste(
      readLines(
        system.file('validation', name, package = 'specmill', mustWork = TRUE),
        encoding = 'UTF-8',
        warn = FALSE
      ),
      collapse = '\n'
    )
  }
  # The bundled ajv mis-resolves the dynamic dialect binding of OAS 3.1 and 3.2
  # and rejects valid Schema Objects, so bind the default dialect statically.
  bound <- function(name, dialect) {
    gsub(
      '"$dynamicRef": "#meta"',
      paste0('"$ref": "', dialect, '"'),
      read(name),
      fixed = TRUE
    )
  }
  oas31 <- bound(
    'openapi-3.1.json',
    'https://spec.openapis.org/oas/3.1/dialect/base'
  )
  oas32 <- bound(
    'openapi-3.2.json',
    'https://spec.openapis.org/oas/3.2/dialect/2026-02-26'
  )
  v8 <- V8::v8()
  # ponytail: reuses the ajv build shipped with jsonvalidate; vendor ajv if
  # jsonvalidate stops shipping AjvSchema2020/AjvSchema4/addFormats.
  v8$source(system.file('bundle.js', package = 'jsonvalidate', mustWork = TRUE))
  v8$assign('swagger20', V8::JS(read('swagger-2.0.json')))
  v8$assign('oas30', V8::JS(read('openapi-3.0.json')))
  v8$assign('oas31', V8::JS(oas31))
  v8$assign('dialect31', V8::JS(read('openapi-3.1-dialect.json')))
  v8$assign('meta31', V8::JS(read('openapi-3.1-meta.json')))
  v8$assign('oas32', V8::JS(oas32))
  v8$assign('dialect32', V8::JS(read('openapi-3.2-dialect.json')))
  v8$assign('meta32', V8::JS(read('openapi-3.2-meta.json')))
  v8$source(system.file(
    'validation',
    'validate.js',
    package = 'specmill',
    mustWork = TRUE
  ))
  schema_validation_state$v8 <- v8
  v8
}

#' Validate a local API schema against its OpenAPI specification
#'
#' Check a local JSON or YAML document against the official Swagger 2.0, OpenAPI 3.0, 3.1 or 3.2 JSON Schema. Validation runs locally; nothing is uploaded.
#'
#' @details
#' The document is checked with the ajv build shipped in \pkg{jsonvalidate}, run
#' through \pkg{V8}, against the OpenAPI Initiative schemas bundled in
#' `inst/validation`. OAS 3.1 and 3.2 Schema Objects are checked against the
#' default JSON Schema 2020-12 dialect of their version; a document declaring another
#' `jsonSchemaDialect` is still checked against the default one.
#' Empty strings in `info.termsOfService`, `info.contact.url`,
#' `info.contact.email` and `info.license.url` are treated as omitted when
#' deciding validity. Findings of the strict check that only these placeholders
#' cause are listed with `level = 'warning'`; warnings neither make the report
#' invalid nor block generation. Other values are checked normally.
#'
#' Structural checks catch wrong types, missing required fields, unknown fields and
#' invalid keywords. They do not cover rules the specification states only in
#' prose, such as unique operation IDs or resolvable internal references.
#' Unparseable documents, non-object roots and duplicate keys are invalid. Other
#' versions and schemas with external references, including local sibling files,
#' are unsupported; bundle them into one document first. When
#' `specmill-references.yml` sits beside the schema, the document resolved
#' through its reviewed remote copies is validated instead, and any reference
#' left unresolved keeps it unsupported. Reference detection is
#' conservative: external \code{$ref} keys in example data also require review.
#'
#' Each finding carries a JSON pointer and a `level`. Errors under an operation
#' block that operation; errors under a path item block every operation on that
#' path. Shared components and root-level errors block the whole document. The original schema
#' is neither repaired nor replaced. Passing this check does not establish generator
#' support or live API compatibility.
#' @param file Existing local JSON or YAML OpenAPI document.
#' @return A list containing `status`, `reason`, source path and SHA-256, schema version, `validator`, operation identities, and normalized `findings`. Status is `passed`, `invalid`, or `unsupported`.
#' @examples
#' \dontrun{
#' report <- validate_schema("schema/openapi.json")
#' report$status
#' report$findings
#' }
#' @seealso \code{\link{generate_client}}
#' @export
validate_schema <- function(file) {
  selected <- tryCatch(resolve_importer(file), error = function(e) NULL)
  if (!is.null(selected) && is.function(selected$importer$validate)) {
    return(selected$importer$validate(file))
  }
  schema_validation_report(file)
}

schema_validation_report <- function(file, document = NULL) {
  config_string(file, 'schema file')
  file <- normalizePath(file, winslash = '/', mustWork = TRUE)
  report <- list(
    source = file,
    source_sha256 = digest::digest(file = file, algo = 'sha256'),
    schema_version = '',
    validator = paste0(
      'jsonvalidate ',
      utils::packageVersion('jsonvalidate'),
      ' (ajv)'
    ),
    status = 'invalid',
    reason = '',
    operations = list(),
    findings = list()
  )
  result <- function(status, reason) {
    report$status <- status
    report$reason <- reason
    report
  }
  reviewed_view <- !is.null(document)
  if (!reviewed_view) {
    document <- tryCatch(
      read_schema_document(file, resolve_references = FALSE),
      error = identity
    )
  }
  if (inherits(document, 'error')) {
    return(result('invalid', 'Cannot parse the local schema document.'))
  }
  if (!is.list(document) || is.null(names(document))) {
    return(result('invalid', 'Schema root must be an object.'))
  }
  operations <- schema_validation_operations(document)
  duplicate_keys <- function(node) {
    is.list(node) &&
      (anyDuplicated(names(node)) > 0L ||
        any(vapply(node, duplicate_keys, logical(1))))
  }
  if (duplicate_keys(document)) {
    return(result('invalid', 'Duplicate schema object keys are ambiguous.'))
  }
  report$operations <- operations
  version <- document$openapi %or% document$swagger %or% ''
  if (!openapi_supported_version(version)) {
    return(result(
      'unsupported',
      'Validation covers Swagger 2.0 and OpenAPI 3.0, 3.1 and 3.2 only.'
    ))
  }
  report$schema_version <- version
  # Reviewed remote references (specmill-references.yml) are validated as the
  # bundled document generation would produce; anything left is unsupported.
  locked <- file.exists(reference_lock_path(file))
  external_refs <- function(node) {
    if (!is.list(node)) {
      return(FALSE)
    }
    if (locked && !is.null(node[['x-specmill-reference-error']])) {
      return(TRUE)
    }
    ref <- node[['$ref']]
    if (
      is.character(ref) &&
        length(ref) == 1L &&
        !is.na(ref) &&
        !startsWith(ref, '#')
    ) {
      return(TRUE)
    }
    # ponytail: every external $ref is conservative, including example data;
    # a context-aware reference walker can relax literal examples if needed.
    any(vapply(node, external_refs, logical(1)))
  }
  if (locked && external_refs(document)) {
    document <- resolve_schema_references(document, file)
    attr(document, 'specmill_reference_dependencies') <- NULL
  }
  if (external_refs(document)) {
    return(result(
      'unsupported',
      'Validation requires a self-contained schema; bundle external references before generation.'
    ))
  }
  # Parsed maps, sequences and empty containers stay distinct, so the JSON
  # matches the source for JSON and YAML alike.
  json <- jsonlite::toJSON(
    document,
    auto_unbox = TRUE,
    null = 'null',
    digits = NA
  )
  if (reviewed_view) {
    report$reviewed_document_sha256 <- digest::digest(
      json,
      algo = 'sha256',
      serialize = FALSE
    )
  }
  v8 <- schema_validator()
  v8$assign('document', V8::JS(json))
  errors <- v8$get(
    sprintf('validate_document("%s", document)', substr(version, 1L, 3L)),
    simplifyVector = FALSE
  )
  report$findings <- schema_validation_findings(errors, operations, document)
  levels <- vapply(report$findings, `[[`, character(1), 'level')
  if (any(levels == 'error')) {
    result(
      'invalid',
      'The schema does not conform to its OpenAPI specification.'
    )
  } else if (length(levels)) {
    result(
      'passed',
      'The schema conforms to its OpenAPI specification; empty optional metadata is reported as warnings.'
    )
  } else {
    result('passed', 'The schema conforms to its OpenAPI specification.')
  }
}

schema_validation_policy <- function(policy) {
  if (!is.logical(policy) || length(policy) != 1L || is.na(policy)) {
    stop(
      'validation must be true or false; validator_url, cache_dir and timeout ',
      'were removed because validation now runs locally'
    )
  }
  policy
}

validated_service_operations <- function(service, reports) {
  service$files <- normalizePath(service$files, winslash = '/', mustWork = TRUE)
  source_reports <- reports[normalizePath(
    service$files,
    winslash = '/',
    mustWork = TRUE
  )]
  reviewed <- reviewed_response_validation(service, source_reports)
  source_reports <- reviewed$reports
  blocked <- Filter(
    function(report) {
      report$status %in% c('invalid', 'unsupported')
    },
    source_reports
  )
  document_blocked <- Filter(
    function(report) {
      report$status != 'invalid' ||
        !length(report$findings) ||
        any(vapply(
          report$findings,
          function(x) x$level == 'error' && x$scope == 'document',
          logical(1)
        ))
    },
    blocked
  )
  excluded_files <- vapply(document_blocked, `[[`, character(1), 'source')
  excluded_keys <- unlist(
    lapply(document_blocked, function(x) {
      vapply(x$operations, `[[`, character(1), 'key')
    }),
    use.names = FALSE
  )
  readable <- service
  readable$files <- setdiff(service$files, excluded_files)
  for (field in union(
    'names',
    grep('_overrides$', names(service$policy), value = TRUE)
  )) {
    readable$policy[[field]] <- service$policy[[field]][
      !names(service$policy[[field]]) %in% excluded_keys
    ]
  }
  readable$policy$override_keys <- setdiff(
    service$policy$override_keys,
    excluded_keys
  )
  readable$policy$validation_blocked_keys <- unique(unlist(
    lapply(blocked, function(report) {
      unlist(
        lapply(
          Filter(
            function(x) x$level == 'error' && x$scope == 'operation',
            report$findings
          ),
          `[[`,
          'keys'
        ),
        use.names = FALSE
      )
    }),
    use.names = FALSE
  ))
  blocked_routes <- names(Filter(
    function(routes) {
      any(vapply(
        routes,
        function(route) {
          any(vapply(
            blocked,
            function(report) {
              same_source <- identical(route$source, report$source) ||
                endsWith(report$source, paste0('/', route$source))
              keys <- if (report$source %in% excluded_files) {
                vapply(report$operations, `[[`, character(1), 'key')
              } else {
                unlist(
                  lapply(
                    Filter(function(x) x$level == 'error', report$findings),
                    `[[`,
                    'keys'
                  ),
                  use.names = FALSE
                )
              }
              same_source && route$key %in% keys
            },
            logical(1)
          ))
        },
        logical(1)
      ))
    },
    service$policy[['routes_overrides']] %or% list()
  ))
  readable$policy$validation_blocked_keys <- union(
    readable$policy$validation_blocked_keys,
    blocked_routes
  )
  if (!is.null(service$policy$include)) {
    readable$policy$include <- setdiff(service$policy$include, excluded_keys)
  }
  parsed <- if (length(readable$files)) {
    read_service_operations(readable)
  } else {
    list(
      operations = list(),
      diagnostics = list(),
      inventory = list(),
      mapping_diagnostics = list(),
      retained_diagnostics = list(),
      server_diagnostics = list()
    )
  }
  for (i in seq_along(parsed$inventory)) {
    operation <- parsed$inventory[[i]]
    if (!operation$key %in% blocked_routes) {
      next
    }
    selection <- operation_selection_reason(
      operation$key,
      operation$path,
      operation$method,
      service$policy
    )
    if (length(selection)) {
      operation$reason <- paste(selection, collapse = '; ')
    } else {
      operation$status <- 'unsupported'
      operation$reason <- 'A declared hook route is blocked by schema validation.'
      operation$classification <- 'schema_defect'
      operation$code <- 'schema_validation_route_blocked'
      operation$guidance <- 'Correct every declared route before generating this wrapper.'
      parsed$diagnostics[[length(parsed$diagnostics) + 1L]] <- operation
    }
    parsed$inventory[[i]] <- operation
  }
  for (report in blocked) {
    full <- report$source %in% excluded_files
    errors <- Filter(function(x) x$level == 'error', report$findings)
    keys <- if (full) {
      vapply(report$operations, `[[`, character(1), 'key')
    } else {
      unique(unlist(lapply(errors, `[[`, 'keys'), use.names = FALSE))
    }
    id <- service$policy$service %or% service$id %or% 'default'
    fields <- list(
      status = 'unsupported',
      reason = report$reason,
      classification = if (report$status == 'invalid') {
        'schema_defect'
      } else {
        'review_required'
      },
      code = paste0('schema_validation_', report$status),
      source_location = if (length(errors)) {
        errors[[1L]]$source_location
      } else {
        '#'
      },
      guidance = 'Correct or bundle the source before generation; request mappings cannot bypass schema validation.'
    )
    for (operation in report$operations) {
      if (!operation$key %in% keys) {
        next
      }
      # QUERY and additionalOperations entries keep the reader's own record:
      # they are never generated, so a defect in one blocks nothing.
      if (
        !full &&
          !operation$method %in%
            c(
              'GET',
              'POST',
              'PUT',
              'PATCH',
              'DELETE',
              'HEAD',
              'OPTIONS',
              'TRACE'
            )
      ) {
        next
      }
      operation$id <- paste(id, operation$key)
      operation$service <- id
      operation$source <- report$source
      operation$source_hash <- unname(tools::md5sum(report$source))
      operation <- utils::modifyList(operation, fields)
      if (!full) {
        matching <- Filter(
          function(x) operation$key %in% unlist(x$keys, use.names = FALSE),
          errors
        )
        operation$source_location <- matching[[1L]]$source_location
        operation$reason <- paste(
          unique(vapply(matching, `[[`, character(1), 'message')),
          collapse = '; '
        )
      }
      selected <- operation_selection_reason(
        operation$key,
        operation$path,
        operation$method,
        service$policy %or% list()
      )
      if (length(selected)) {
        operation$status <- 'excluded'
        operation$reason <- paste(selected, collapse = '; ')
        operation$classification <- 'policy_exclusion'
      } else if (!full) {
        parsed$diagnostics <- c(
          list(operation),
          Filter(function(x) x$id != operation$id, parsed$diagnostics)
        )
      }
      parsed$inventory <- c(
        Filter(function(x) x$id != operation$id, parsed$inventory),
        list(operation)
      )
    }
    if (full) {
      # A document blocker still applies when every operation was policy-excluded.
      fields$reason <- paste(
        unique(c(report$reason, if (length(errors)) errors[[1L]]$message)),
        collapse = '; '
      )
      parsed$diagnostics[[length(parsed$diagnostics) + 1L]] <- c(
        list(
          id = paste(id, 'SCHEMA', report$source),
          service = id,
          key = paste('SCHEMA', basename(report$source)),
          source = report$source
        ),
        fields
      )
    }
    remove <- function(x) {
      identical(
        normalizePath(x$source, winslash = '/', mustWork = FALSE),
        report$source
      ) &&
        x$key %in% keys
    }
    parsed$operations <- Filter(function(x) !remove(x), parsed$operations)
    parsed$mapping_diagnostics <- Filter(
      function(x) !remove(x),
      parsed$mapping_diagnostics
    )
    parsed$retained_diagnostics <- Filter(
      function(x) !remove(x),
      parsed$retained_diagnostics
    )
    parsed$server_diagnostics <- Filter(
      function(x) !remove(x),
      parsed$server_diagnostics
    )
  }
  parsed$reviewed_validation <- reviewed$views
  parsed
}
