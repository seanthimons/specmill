# Retain original schema evidence. A local override can be deliberately
# narrower than its siblings, and must not seed their shared wording.
proposal_inputs <- function(inventory) {
  uses <- inventory$uses
  rows <- uses[
    uses$schema_declared &
      uses$location %in%
        c('query', 'path', 'header', 'cookie'),
    ,
    drop = FALSE
  ]
  rows <- rows[order(rows$use_id, method = 'radix'), , drop = FALSE]
  rows$normalized <- gsub('_', '', configuration_words(rows$name), fixed = TRUE)
  rows$text <- rows$parameter_description
  missing <- !is.na(parameter_description_problem(rows$text, rows$name))
  rows$text[missing] <- rows$schema_description[missing]
  rows$text[
    !is.na(parameter_description_problem(rows$text, rows$name))
  ] <- NA_character_
  rows$item_type <- vapply(
    rows$constraints,
    function(x) {
      if (is.list(x$items) && length(x$items$type) == 1L) {
        x$items$type
      } else {
        NA_character_
      }
    },
    character(1)
  )
  rows$unit <- vapply(
    rows$text,
    proposal_units,
    character(1),
    USE.NAMES = FALSE
  )
  active <- inventory$parameter_rules
  active <- active[
    active$field == 'description' &
      !active$status %in% c('removed', 'unmatched'),
    ,
    drop = FALSE
  ]
  assignments <- function(i) {
    ids <- split(active$rule_id[i], active$use_id[i])
    labels <- vapply(ids, paste, character(1), collapse = ', ')
    unname(labels[match(rows$use_id, names(labels))])
  }
  rows$existing_rule <- assignments(active$status != 'incompatible')
  rows$incompatible_rule <- assignments(active$status == 'incompatible')
  rows
}

# Prefer repeated uses in the same service. When the only matches span
# groups, a candidate can reach at most one API.
proposal_scopes <- function(rows) {
  groups <- split(seq_len(nrow(rows)), rows$service)
  repeated <- groups[lengths(groups) > 1L]
  if (length(repeated)) repeated else list(seq_len(nrow(rows)))
}

name_proposals <- function(rows) {
  result <- list()
  groups <- split(
    which(nzchar(rows$normalized)),
    rows$normalized[nzchar(rows$normalized)]
  )
  for (indices in groups[lengths(groups) > 1L]) {
    group <- rows[indices, , drop = FALSE]
    for (i in proposal_scopes(group)) {
      result[[length(result) + 1L]] <- parameter_proposal(
        group[i, , drop = FALSE],
        'name',
        paste(
          'Normalized name',
          configuration_words(sort(unique(group$name), method = 'radix')[[1L]])
        )
      )
    }
  }
  result
}

# Keep incompatible declarations in view while building the most commonly
# supported selector. Ties are stable and always need individual review.
proposal_selector <- function(rows) {
  key <- paste(rows$type, rows$item_type, rows$schema_required)
  counts <- table(key)
  best <- sort(names(counts)[counts == max(counts)], method = 'radix')
  i <- match(best[[1L]], key)
  scope <- list(api = rows$api[[1L]])
  services <- unique(rows$service)
  if (length(services) == 1L) {
    scope$group <- services[[1L]]
  }
  fields <- sort(unique(rows$name), method = 'radix')
  rule <- list(
    scope = scope,
    location = rows$location[[1L]],
    names = as.list(fields),
    type = rows$type[[i]],
    required = rows$schema_required[[i]]
  )
  if (rule$type == 'array') {
    rule$items <- list(type = rows$item_type[[i]])
  }
  list(rule = rule, tied = length(best) > 1L)
}

proposal_matches <- function(rows, rule) {
  used <- parameter_review_rows(rows, seq_len(nrow(rows)))
  columns <- c(
    'wire_location',
    'wire_name',
    'type',
    'item_type',
    'schema_required',
    'public_type',
    'required',
    'text',
    'unit',
    'description_source',
    'status',
    'existing_rule',
    'incompatible_rule'
  )
  used[columns] <- rows[columns]
  used$reason <- vapply(
    seq_len(nrow(rows)),
    function(i) {
      schema <- c(list(type = rows$type[[i]]), rows$constraints[[i]])
      problem <- parameter_rule_mismatch(
        rule,
        list(schema = schema, required = rows$schema_required[[i]])
      )
      problem %or% ''
    },
    character(1)
  )
  used$match <- rep('affected', nrow(used))
  used$match[nzchar(used$reason)] <- 'incompatible'
  existing <- used$match == 'affected' & !is.na(rows$existing_rule)
  used$match[existing] <- 'covered'
  used$reason[existing] <- 'Existing rule'
  # Inspect the setting pointer only. A directory may itself be named operations.
  setting <- sub('^.*#/', '', rows$description_source)
  local <- used$match != 'incompatible' &
    grepl('^(groups/[^/]+/)?operations/', setting)
  used$match[local] <- 'exception'
  used$reason[local] <- 'Local operation description'
  other <- used$match == 'affected' &
    !rows$description_source %in% c('name', 'schema')
  used$match[other] <- 'unavailable'
  used$reason[other] <- 'Local policy needs scope review'
  unavailable <- used$match != 'incompatible' &
    (rows$status != 'selected' |
      is.na(rows$wire_name) |
      rows$name != rows$wire_name |
      rows$location != rows$wire_location)
  used$match[unavailable] <- 'unavailable'
  used$reason[unavailable] <- 'No direct generated input'
  env <- rows$default_state == 'environment'
  used$match[env] <- 'unavailable'
  used$reason[env] <- 'Environment-backed input'
  used
}

parameter_proposal <- function(rows, basis, evidence) {
  selector <- proposal_selector(rows)
  rule <- selector$rule
  fields <- unlist(rule$names, use.names = FALSE)
  id <- paste(
    'review',
    configuration_words(fields[[1L]]),
    substr(schema_identity(rule), 1L, 10L),
    sep = '_'
  )
  used <- proposal_matches(rows, rule)
  used$rule_id <- id
  affected <- used$match == 'affected'
  texts <- sort(unique(used$text[affected]), method = 'radix')
  units <- unique(used$unit[!is.na(used$unit)])
  generic <- any(
    rows$normalized %in%
      c('query', 'q', 'id', 'key', 'value', 'type', 'input', 'data', 'name')
  )
  supported <- rule$type %in%
    parameter_scalar_types ||
    (rule$type == 'array' && rule$items$type %in% parameter_scalar_types)
  flags <- c(
    if (generic) 'generic name',
    if (any(!is.na(used$incompatible_rule))) 'incompatible rule',
    if (any(used$match == 'exception')) 'local exception',
    if (is.null(rule$scope$group)) 'multiple groups',
    if (length(unique(paste(rows$type, rows$item_type))) > 1L) {
      'different types'
    },
    if (
      length(unique(rows$schema_required)) > 1L ||
        length(unique(rows$required)) > 1L
    ) {
      'different requiredness'
    },
    if (length(texts) > 1L) 'different descriptions'
  )
  blocked <- c(
    if (any(used$match == 'unavailable')) 'unavailable input',
    if (length(units) > 1L) 'different units',
    if (!supported) 'unsupported type',
    if (selector$tied || is.na(rule$required)) 'ambiguous selector',
    if (!length(texts)) 'no usable description',
    if (ambiguous_descriptions(texts) || (generic && length(texts) > 1L)) {
      'ambiguous meaning'
    },
    if (sum(affected) < 2L) 'fewer than two compatible inputs'
  )
  draft <- !length(blocked)
  if (draft) {
    rule$description <- texts[[1L]]
  }
  list(
    rule_id = id,
    basis = basis,
    evidence = evidence,
    api = rule$scope$api,
    service = rule$scope$group %or% NA_character_,
    location = rule$location,
    names = fields,
    type = rule$type,
    required = rule$required,
    n_affected = sum(affected),
    review = paste(c(flags, blocked), collapse = ', '),
    draft = draft,
    uses = used,
    rule = rule
  )
}

proposal_summary <- function(proposals) {
  column <- function(key, type = character(1)) {
    vapply(proposals, `[[`, type, key, USE.NAMES = FALSE)
  }
  data.frame(
    rule_id = column('rule_id'),
    basis = column('basis'),
    evidence = column('evidence'),
    api = column('api'),
    service = column('service'),
    location = column('location'),
    names = I(lapply(proposals, `[[`, 'names')),
    type = column('type'),
    required = column('required', logical(1)),
    n_affected = column('n_affected', integer(1)),
    review = column('review'),
    draft = column('draft', logical(1))
  )
}

# A single review file must not propose competing descriptions. Keep
# name-based candidates when they also participate in a semantic match.
proposal_conflicts <- function(suggestions, uses, reserved, rules) {
  flag <- function(current, reason) {
    ifelse(nzchar(current), paste(current, reason, sep = ', '), reason)
  }
  assigned <- uses$rule_id[!is.na(uses$existing_rule)]
  existing <- suggestions$rule_id %in% c(reserved, assigned)
  suggestions$review[existing] <- flag(
    suggestions$review[existing],
    'existing rule'
  )
  suggestions$draft[existing] <- FALSE
  eligible <- uses[
    uses$match == 'affected' &
      uses$rule_id %in% suggestions$rule_id[suggestions$draft],
    ,
    drop = FALSE
  ]
  duplicate <- duplicated(eligible$use_id) |
    duplicated(eligible$use_id, fromLast = TRUE)
  overlap <- suggestions$rule_id %in% eligible$rule_id[duplicate]
  suggestions$review[overlap] <- flag(
    suggestions$review[overlap],
    'overlapping proposals'
  )
  suggestions$yaml <- vapply(
    seq_len(nrow(suggestions)),
    function(i) {
      if (!suggestions$draft[[i]]) {
        return(NA_character_)
      }
      parameter_proposal_yaml(rules[i], suggestions[i, , drop = FALSE])
    },
    character(1)
  )
  suggestions$draft[overlap & suggestions$basis == 'description'] <- FALSE
  suggestions
}

parameter_proposal_yaml <- function(rules, suggestions) {
  flagged <- suggestions$draft & nzchar(suggestions$review)
  header <- c(
    '# Unreviewed. Copy only approved rules into the catalogue.',
    '# Check affected uses and exceptions with propose_parameters().',
    if (any(flagged)) {
      paste('#', suggestions$rule_id[flagged], suggestions$review[flagged])
    }
  )
  paste(
    c(header, sub('\n$', '', yaml::as.yaml(list(rules = rules)))),
    collapse = '\n'
  )
}

proposal_destination <- function(root, file) {
  target <- project_path(root, config_string(file, 'proposal file'))
  relative <- tolower(gsub('\\\\', '/', file))
  protected <- '^(tests|apis|r|man|inst|schema|schemas|[.]git|[.]github|[.]specmill)(/|$)|^specmill[.]yml$'
  if (grepl(protected, relative) || file.exists(target)) {
    stop(
      'Proposal file must be new and outside policy, schema and generated directories: ',
      file
    )
  }
  target
}

# Mirror just the proposed relative path in an empty temporary directory.
# Use the loader's own glob semantics, including character classes and
# repeated separators, without creating an input in the actual client.
check_proposal_patterns <- function(root, config, file) {
  project <- read_config_yaml(project_path(root, config))
  patterns <- unlist(
    lapply(project$services, function(path) {
      policy <- read_config_yaml(project_path(root, path))
      lapply(c(list(policy), policy$groups), function(x) x$schemas$patterns)
    }),
    use.names = FALSE
  )
  if (!length(patterns)) {
    return(invisible(NULL))
  }
  scratch <- tempfile('specmill-proposal-')
  if (!dir.create(scratch)) {
    stop('Unable to check proposal path')
  }
  on.exit(unlink(scratch, recursive = TRUE))
  probe <- project_path(scratch, file)
  dir.create(dirname(probe), recursive = TRUE, showWarnings = FALSE)
  if (!file.create(probe)) {
    stop('Unable to check proposal path')
  }
  for (pattern in unique(patterns)) {
    if (length(Sys.glob(project_path(scratch, pattern)))) {
      stop('Proposal file matches schema pattern: ', pattern)
    }
  }
  invisible(NULL)
}

write_parameter_proposal <- function(root, config, file, target, text) {
  check_proposal_patterns(root, config, file)
  dir.create(dirname(target), recursive = TRUE, showWarnings = FALSE)
  connection <- file(target, open = 'wx', encoding = 'UTF-8')
  on.exit(close(connection))
  writeLines(text, connection)
}

#' Propose reusable parameter descriptions
#'
#' Find related input fields using local schema metadata. A proposal is a
#' review aid. Only an author can add a rule to the active catalogue.
#' @param root Existing client directory.
#' @param config Project YAML path relative to `root`.
#' @param callbacks Explicit development callback environment.
#' @param file Optional path for a new, inactive YAML draft, relative to `root`.
#'   Use a review directory outside policy, schema and generated directories.
#'   Existing files and symbolic links are refused.
#' @return Invisibly, a list with four components.
#' * `suggestions` has one row per proposed selector. Check its `basis`,
#'   `evidence`, API, service, wire names, type, requiredness and `review`
#'   flags. A missing service denotes API scope. `draft` indicates inclusion
#'   in the combined draft. The row's `yaml` can also offer a mutually
#'   exclusive alternative. It is missing when individual review is required.
#' * `uses` joins each suggestion by `rule_id` to the `use_id` from
#'   [inspect_parameters()]. It records the original field, wire binding,
#'   public argument, source, upstream text, units and reasons for exceptions.
#' * `rules` contains the noncompeting description drafts, keyed by rule ID.
#' * `yaml` is the same combined proposal as text, including review comments.
#' @details
#' No requests are sent. Matching stays within an API and location and
#' prefers repeated uses within a group. Name matching ignores separators
#' and case. Description matching uses a small local vocabulary, shared
#' concepts and checks for conflicting meanings. It can miss synonyms or
#' suggest false positives. Review the evidence and scope before selecting
#' any wording. A generic name, unit or other flag is a prompt for review.
#'
#' Only compatible inputs can inherit a reviewed rule. Copy selected rules
#' to the project's `parameters_file` and use `generate_client()` in plan
#' mode to review the effect. Proposals never activate policy, change public
#' names or infer defaults from examples. With no matches, both tables
#' have zero rows and the YAML contains an empty rules map.
#' @examples
#' \dontrun{
#' root <- '/path/to/client'
#' review <- propose_parameters(root)
#' subset(review$uses, name == 'limit')
#' cat(review$yaml)
#' }
#' @seealso [inspect_parameters()], [generate_client()],
#'   [Proposal guide](https://seanthimons.github.io/specmill/articles/maintenance.html#propose-parameter-groups)
#' @export
propose_parameters <- function(
  root,
  config = 'specmill.yml',
  callbacks = new.env(parent = emptyenv()),
  file = NULL
) {
  if (!is.null(file)) {
    target <- proposal_destination(root, file)
  }
  inventory <- inspect_parameters(root, config, callbacks)
  rows <- proposal_inputs(inventory)
  buckets <- split(seq_len(nrow(rows)), paste(rows$api, rows$location))
  proposals <- list()
  for (i in buckets) {
    scope <- rows[i, , drop = FALSE]
    proposals <- c(
      proposals,
      name_proposals(scope),
      description_proposals(scope)
    )
  }
  suggestions <- proposal_summary(proposals)
  uses <- if (length(proposals)) {
    do.call(rbind, lapply(proposals, `[[`, 'uses'))
  } else {
    empty <- proposal_matches(rows[0, , drop = FALSE], NULL)
    empty$rule_id <- character()
    empty
  }
  choices <- setNames(lapply(proposals, `[[`, 'rule'), suggestions$rule_id)
  suggestions <- proposal_conflicts(
    suggestions,
    uses,
    inventory$parameter_rules$rule_id,
    choices
  )
  rules <- choices[suggestions$draft]
  text <- parameter_proposal_yaml(rules, suggestions)
  if (!is.null(file)) {
    write_parameter_proposal(root, config, file, target, text)
  }
  invisible(list(
    suggestions = suggestions,
    uses = uses,
    rules = rules,
    yaml = text
  ))
}
