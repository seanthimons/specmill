# Compare schema declarations within one API, location and original field.
# Keep typed evidence beside the key used for equality, including explicit NULL.
parameter_review_rows <- function(uses, i) {
  result <- uses[
    i,
    c(
      'parameter_id',
      'use_id',
      'operation_id',
      'api',
      'service',
      'location',
      'name',
      'method',
      'path',
      'wrapper',
      'public_name',
      'source',
      'source_location'
    ),
    drop = FALSE
  ]
  rownames(result) <- NULL
  result
}

parameter_description_problem <- function(text, name) {
  text <- tolower(trimws(text))
  ifelse(
    is.na(text) | !nzchar(text),
    'absent',
    ifelse(
      text == tolower(name) |
        text %in%
          c(
            'tbd',
            'todo',
            'n/a',
            'none',
            'string',
            'description',
            'no description',
            'no description available',
            'placeholder',
            '...'
          ),
      'placeholder',
      NA_character_
    )
  )
}

# Enum order and object property order do not change accepted values.
parameter_comparison_key <- function(x) {
  canonical <- function(x) {
    if (is.numeric(x)) {
      return(as.numeric(x))
    }
    if (!is.list(x)) {
      return(x)
    }
    if (!is.null(names(x))) {
      x <- x[sort(names(x), method = 'radix')]
    }
    lapply(x, canonical)
  }
  digest::digest(canonical(x), algo = 'xxhash64')
}

parameter_value_set <- function(values) {
  if (!length(values)) {
    return(values)
  }
  keys <- vapply(values, parameter_comparison_key, character(1))
  unname(values[order(keys, method = 'radix')])
}

# Drop annotations on schema nodes, never fields with those names in an
# object's properties. Keep each original declaration in uses$constraints.
parameter_shape_evidence <- function(node) {
  if (!is.list(node)) {
    return(node)
  }
  node <- node[setdiff(
    names(node),
    c(
      'title',
      'description',
      'example',
      'examples',
      'default',
      'deprecated'
    )
  )]
  if (length(node[['properties']])) {
    node$properties <- lapply(node$properties, parameter_shape_evidence)
  }
  for (name in intersect(
    names(node),
    c('items', 'additionalProperties', 'not')
  )) {
    node[[name]] <- parameter_shape_evidence(node[[name]])
  }
  for (name in intersect(names(node), c('oneOf', 'anyOf', 'allOf'))) {
    node[[name]] <- parameter_value_set(lapply(
      node[[name]],
      parameter_shape_evidence
    ))
  }
  for (name in intersect(names(node), c('enum', 'required', 'type'))) {
    node[[name]] <- parameter_value_set(node[[name]])
  }
  node
}

parameter_bounds <- c(
  'minimum',
  'maximum',
  'exclusiveMinimum',
  'exclusiveMaximum',
  'multipleOf',
  'minLength',
  'maxLength',
  'minItems',
  'maxItems',
  'minProperties',
  'maxProperties'
)

# Validate one supplied value. Supplying the body explicitly and dropping all
# parameters uses the existing media checks without synthesizing other inputs.
parameter_candidate_problem <- function(value, p, raw, op, encode = NULL) {
  check <- function(x) {
    schema <- x$validation_schema %or% x$schema
    parameter_values(
      list(value = value),
      list(value = schema),
      body_value,
      list(value = x$location)
    )
    check_empty_query(x, value)
    if (!is.null(encode) && x$location != 'client') encode(value, x)
  }
  tryCatch(
    {
      if (
        p$location == 'client' &&
          (isTRUE(p$constrained) || !is.null(p$public_type) || is.null(raw))
      ) {
        check(p)
      }
      if (identical(raw$location, 'body')) {
        op$parameters <- list()
        # Explicit inputs replace the native body on the configured wrapper.
        # Direct bindings still have to satisfy the original schema.
        op$body <- raw$schema
        if (identical(op$text_encoding, 'lines')) {
          value <- testing_vectors(value)
        }
        operation_fixture_inputs(
          op,
          mode = 'minimal',
          public = setNames(list(value), body_argument_name(op))
        )
      } else if (!is.null(raw)) {
        check(raw)
      }
      NULL
    },
    error = conditionMessage
  )
}

# Audit only declared values. No synthesis, callbacks or external references.
# Preserve every candidate so a valid value cannot hide a bad sibling.
parameter_example_evidence <- function(row, p, raw, op, unknown) {
  schema <- raw$validation_schema %or% raw$schema %or% p$schema
  result <- list()
  add <- function(
    value,
    source,
    index = NULL,
    unavailable = NULL,
    stale = NULL
  ) {
    at <- source
    if (source == 'reviewed' && !is.null(row$shared_example_source)) {
      at <- row$reviewed_examples_source
    } else if (source == 'reviewed') {
      at <- schema_location(
        schema_location(row$reviewed_examples_source, index),
        stale %or% row$public_name
      )
    } else if (!is.null(index)) {
      at <- schema_location(source, index)
    }
    problem <- NULL
    reason <- NULL
    if (!is.null(stale)) {
      problem <- 'invalid'
      reason <- paste('docs example names unknown argument:', stale)
    } else if (!is.null(unavailable)) {
      problem <- 'external'
      reason <- unavailable
    } else if (is.null(value) && row$location != 'body') {
      problem <- if (isTRUE(row$required)) 'invalid' else 'omitted'
      reason <- 'NULL omits the parameter'
    } else if (source != 'reviewed' && example_placeholder(value)) {
      problem <- 'placeholder'
      reason <- 'Placeholder in inline example'
    } else {
      reason <- parameter_candidate_problem(value, p, raw, op)
      if (!is.null(reason)) {
        problem <- 'invalid'
        constraints <- intersect(
          c('minLength', 'maxLength', 'pattern'),
          names(schema)
        )
        if (length(constraints) && endsWith(reason, 'Invalid string')) {
          reason <- paste0(
            reason,
            '. Check ',
            paste(constraints, collapse = ', ')
          )
        }
      }
    }
    result[[length(result) + 1L]] <<- list(
      source = source,
      evidence_source = at,
      value = value,
      problem = problem,
      reason = reason
    )
  }
  for (i in seq_along(row$reviewed_examples)) {
    call <- row$reviewed_examples[[i]]
    if (length(call)) {
      add(call[[1L]], 'reviewed', i - 1L)
    }
    # A renamed parameter can still be referenced by its old name. Keep
    # unmatched names on the operation when no use can be identified.
    if (length(unknown) && row$name %in% names(unknown[[i]])) {
      add(unknown[[i]][[row$name]], 'reviewed', i - 1L, stale = row$name)
    }
  }
  source <- if (row$location == 'body') 'media_example' else 'parameter_example'
  if ('example' %in% names(row$parameter_example)) {
    add(row$parameter_example[['example']], source)
  }
  for (i in seq_along(row$parameter_examples)) {
    item <- row$parameter_examples[[i]]
    key <- names(row$parameter_examples)[[i]] %or% (i - 1L)
    if (is.list(item) && 'value' %in% names(item)) {
      add(item[['value']], source, key)
    } else {
      add(
        NULL,
        source,
        key,
        'No inline value. External references are not read.'
      )
    }
  }
  if ('example' %in% names(row$schema_example)) {
    add(row$schema_example[['example']], 'schema_example')
  }
  for (i in seq_along(row$schema_examples)) {
    add(row$schema_examples[[i]], 'schema_example', i - 1L)
  }
  result
}

parameter_missing <- function(uses, description_problem) {
  rows <- list()
  add <- function(i, field, problem, reason, source) {
    rows[[length(rows) + 1L]] <<- list(
      i = i,
      field = field,
      problem = problem,
      reason = reason,
      evidence_source = source
    )
  }
  for (i in which(uses$status != 'excluded')) {
    if (!is.na(description_problem[[i]])) {
      add(
        i,
        'description',
        description_problem[[i]],
        'No usable description',
        uses$description_source[[i]]
      )
    }
    if (!is.na(uses$default_problem[[i]])) {
      add(
        i,
        'default',
        'invalid',
        uses$default_problem[[i]],
        uses$default_source[[i]]
      )
    }
    if (!is.na(uses$masked_default_problem[[i]])) {
      add(
        i,
        'default',
        'masked_invalid',
        uses$masked_default_problem[[i]],
        'schema'
      )
    }
    evidence <- uses$example_evidence[[i]]
    if (!length(evidence)) {
      add(i, 'example', 'absent', 'No declared example', 'none')
    }
    for (item in evidence) {
      if (!is.null(item$problem)) {
        add(i, 'example', item$problem, item$reason, item$evidence_source)
      }
    }
  }
  indices <- vapply(rows, `[[`, integer(1), 'i')
  table <- parameter_review_rows(uses, indices)
  table$has_example <- uses$has_example[indices]
  for (name in c('field', 'problem', 'reason', 'evidence_source')) {
    table[[name]] <- vapply(rows, `[[`, character(1), name)
  }
  table
}

parameter_review <- function(uses) {
  n <- nrow(uses)
  schema <- rep('schema', n)
  present <- rep('value', n)
  declared <- present
  declared[!uses$schema_declared] <- 'absent'
  groups <- split(seq_len(n), uses$parameter_id)
  multiple <- groups[lengths(groups) > 1L]
  conflicts <- overrides <- list()
  conflict <- function(
    field,
    layer,
    values,
    states = present,
    sources = schema,
    include = rep(TRUE, n),
    overridden = rep(FALSE, n)
  ) {
    variants <- integer(n)
    for (indices in multiple) {
      i <- indices[include[indices]]
      if (length(i) < 2L) {
        next
      }
      key <- vapply(
        i,
        function(j) {
          parameter_comparison_key(list(states[[j]], values[[j]]))
        },
        character(1)
      )
      if (length(unique(key)) > 1L) variants[i] <- match(key, unique(key))
    }
    i <- which(variants > 0L)
    result <- parameter_review_rows(uses, i)
    result$field <- rep(field, length(i))
    result$layer <- rep(layer, length(i))
    result$variant <- variants[i]
    result$state <- states[i]
    result$value <- as.list(values[i])
    result$evidence_source <- sources[i]
    result$overridden <- overridden[i]
    conflicts[[length(conflicts) + 1L]] <<- result
  }
  compare <- function(
    field,
    upstream,
    effective,
    sources,
    raw_state = declared,
    state = present,
    raw_known = uses$schema_declared,
    known = rep(TRUE, n),
    shared = TRUE
  ) {
    edited <- !is.na(sources) &
      !sources %in% c('schema', 'generated', 'none', 'name')
    if (shared) {
      conflict(field, 'schema', upstream, raw_state, include = raw_known)
      conflict(field, 'effective', effective, state, sources, known, edited)
    }
    i <- which(edited)
    result <- parameter_review_rows(uses, i)
    result$field <- rep(field, length(i))
    result$upstream_state <- raw_state[i]
    result$upstream <- as.list(upstream[i])
    result$state <- state[i]
    result$value <- as.list(effective[i])
    result$evidence_source <- sources[i]
    overrides[[length(overrides) + 1L]] <<- result
  }

  compare(
    'public_name',
    uses$name,
    uses$public_name,
    uses$public_name_source,
    shared = FALSE
  )
  compare(
    'exclude',
    rep(FALSE, n),
    uses$status == 'excluded',
    uses$exclusion_source,
    shared = FALSE
  )
  compare(
    'required',
    uses$schema_required,
    uses$required,
    uses$required_source,
    raw_known = !is.na(uses$schema_required),
    known = !is.na(uses$required)
  )
  compare(
    'default',
    uses$schema_default,
    uses$default,
    uses$default_source,
    uses$schema_default_state,
    uses$default_state,
    known = uses$default_state != 'unavailable'
  )
  description <- uses$parameter_description
  fallback <- !is.na(parameter_description_problem(description, uses$name)) &
    !is.na(uses$schema_description)
  description[fallback] <- uses$schema_description[fallback]
  raw_problem <- parameter_description_problem(description, uses$name)
  problem <- parameter_description_problem(uses$description, uses$name)
  compare(
    'description',
    description,
    uses$description,
    uses$description_source,
    raw_known = is.na(raw_problem),
    known = is.na(problem)
  )
  # Parameter-level text is still evidence when help falls back to the name.
  fallback <- uses$description_source == 'name'
  problem[fallback] <- raw_problem[fallback]
  compare(
    'type',
    uses$type,
    uses$public_type,
    uses$public_type_source,
    raw_known = uses$type != 'unknown',
    known = !is.na(uses$public_name) & uses$public_type != 'unknown'
  )
  conflict(
    'enum',
    'schema',
    lapply(uses$enum, parameter_value_set),
    include = uses$schema_declared
  )
  bounds <- function(x) x[intersect(names(x), parameter_bounds)]
  shapes <- function(types, constraints) {
    lapply(seq_len(n), function(i) {
      type <- types[[i]]
      shape <- if (type %in% c('object', 'array')) type else 'scalar'
      x <- constraints[[i]]
      c(
        list(
          shape = shape,
          style = uses$style[[i]],
          explode = uses$explode[[i]],
          allow_empty_value = uses$allow_empty_value[[i]]
        ),
        parameter_shape_evidence(x[setdiff(names(x), parameter_bounds)])
      )
    })
  }
  source_for <- function(fields) {
    local <- vapply(
      seq_len(n),
      function(i) {
        any(
          c(
            names(uses$public_constraints[[i]]),
            names(uses$constraints[[i]])
          ) %in%
            fields
        )
      },
      logical(1)
    )
    ifelse(
      local,
      uses$constraints_source,
      ifelse(uses$schema_declared, 'schema', 'generated')
    )
  }
  compare(
    'bounds',
    lapply(uses$constraints, bounds),
    lapply(uses$public_constraints, bounds),
    source_for(parameter_bounds)
  )
  compare(
    'shape',
    shapes(uses$type, uses$constraints),
    shapes(uses$public_type, uses$public_constraints),
    source_for(c('items', 'format'))
  )
  example_values <- function(reviewed) {
    lapply(uses$example_evidence, function(candidates) {
      selected <- Filter(
        function(x) identical(x$source, 'reviewed') == reviewed,
        candidates
      )
      lapply(
        Filter(function(x) !identical(x$problem, 'external'), selected),
        `[[`,
        'value'
      )
    })
  }
  examples <- example_values(FALSE)
  reviewed <- example_values(TRUE)
  has_reviewed <- vapply(
    uses$reviewed_examples,
    function(x) any(lengths(x) > 0L),
    logical(1)
  )
  sources <- schema
  sources[has_reviewed] <- uses$reviewed_examples_source[has_reviewed]
  effective <- examples
  effective[has_reviewed] <- reviewed[has_reviewed]
  compare(
    'example',
    examples,
    effective,
    sources,
    raw_state = ifelse(lengths(examples), 'value', 'absent'),
    state = ifelse(lengths(effective), 'value', 'absent'),
    raw_known = lengths(examples) > 0L,
    known = lengths(effective) > 0L
  )
  combine <- function(frames) {
    result <- do.call(rbind, frames)
    result <- result[
      order(result$parameter_id, result$use_id, result$field, method = 'radix'),
      ,
      drop = FALSE
    ]
    rownames(result) <- NULL
    result
  }
  list(
    conflicts = combine(conflicts),
    missing = parameter_missing(uses, problem),
    overrides = combine(overrides)
  )
}
