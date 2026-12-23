parameter_rule_baseline <- function(root) {
  file <- project_path(root, '.specmill/manifest.json')
  if (file.exists(file)) jsonlite::read_json(file)$parameter_rules
}

# Keep only the applied declarations in the manifest. Transient comparisons
# are computed from that snapshot, never written back as new observations.
parameter_rule_report <- function(rules, records, baseline) {
  index <- function(rows) {
    keys <- vapply(
      rows,
      function(x) paste(x$rule_id, x$field, x$use_id),
      character(1)
    )
    setNames(rows, keys)
  }
  current <- index(records)
  previous <- index(baseline %or% list())
  rows <- lapply(union(names(current), names(previous)), function(key) {
    now <- current[[key]]
    old <- previous[[key]]
    if (is.null(now)) {
      now <- old
      now$status <- 'removed'
      now$reason <- 'Rule or matching input no longer present'
      now$effective <- now$effective_source <- NULL
      change <- 'lost'
    } else if (is.null(old)) {
      change <- if (now$status == 'incompatible') 'incompatible' else 'new'
    } else if (old$status != 'incompatible' && now$status == 'incompatible') {
      change <- 'lost'
    } else if (old$status == 'incompatible' && now$status != 'incompatible') {
      change <- 'new'
    } else {
      change <- if (identical(old, now)) 'unchanged' else 'changed'
    }
    now$change <- change
    now$previous <- old$effective
    now$previous_source <- old$effective_source
    now
  })
  matched <- vapply(
    Filter(function(x) x$status != 'incompatible', records),
    `[[`,
    character(1),
    'rule_id'
  )
  for (rule in rules[setdiff(names(rules), matched)]) {
    for (field in names(rule$fields)) {
      rows[[length(rows) + 1L]] <- list(
        rule_id = rule$id,
        field = field,
        api = rule$api,
        service = rule$group,
        location = rule$location,
        type = rule$type,
        required = rule$required,
        status = 'unmatched',
        change = 'unmatched',
        reason = 'No compatible uses',
        source = schema_location(rule$at, field),
        value = rule$fields[[field]]
      )
    }
  }
  columns <- c(
    'rule_id',
    'field',
    'status',
    'change',
    'reason',
    'api',
    'service',
    'operation_id',
    'use_id',
    'method',
    'path',
    'wrapper',
    'location',
    'name',
    'public_name',
    'type',
    'source',
    'effective_source',
    'previous_source'
  )
  result <- as.data.frame(
    setNames(
      lapply(columns, function(field) {
        vapply(
          rows,
          function(row) row[[field]] %or% NA_character_,
          character(1),
          USE.NAMES = FALSE
        )
      }),
      columns
    ),
    stringsAsFactors = FALSE
  )
  result$required <- vapply(rows, function(x) x$required %or% NA, logical(1))
  for (field in c('value', 'effective', 'previous')) {
    result[[field]] <- lapply(rows, `[[`, field)
  }
  result <- result[
    order(result$rule_id, result$field, result$use_id, method = 'radix'),
    ,
    drop = FALSE
  ]
  rownames(result) <- NULL
  result
}

print_parameter_rules <- function(rows) {
  cat('Parameter rules\n')
  for (i in seq_len(nrow(rows))) {
    x <- rows[i, ]
    target <- if (!is.na(x$wrapper)) {
      paste0(x$wrapper, ' (', x$location, ' ', x$name, ')')
    } else {
      'no matching wrapper'
    }
    cat(
      '  ',
      x$rule_id,
      ' / ',
      x$field,
      ' / ',
      x$change,
      ' / ',
      x$status,
      '  ',
      target,
      if (nzchar(x$reason)) paste0('  ', x$reason),
      '\n    ',
      x$source,
      sep = ''
    )
    if (!is.na(x$effective_source) && x$source != x$effective_source) {
      cat('  effective source ', x$effective_source, sep = '')
    }
    if (!is.null(x$effective[[1L]])) {
      cat('  ', r_literal(x$effective[[1L]]), sep = '')
    }
    cat('\n')
  }
}

# Account for every unexpected definition using both the last applied rule
# identity and the independent schema-removal report for its wrapper.
removed_rule_wrappers <- function(extra, owner, baseline, changes) {
  ids <- unlist(owner$operations, use.names = FALSE)
  previous <- Filter(
    function(x) x$operation_id %in% ids,
    baseline$parameter_rules
  )
  recorded <- vapply(previous, `[[`, character(1), 'wrapper')
  removed <- unlist(
    lapply(changes, `[[`, 'affected_functions'),
    use.names = FALSE
  )
  all(extra %in% intersect(removed, recorded))
}
