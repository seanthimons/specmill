# A small, inspectable vocabulary keeps the evidence reproducible without an
# embedding model or network access. Never consult examples or request values.
description_concepts <- function(text) {
  if (is.na(text)) {
    return(character())
  }
  text <- tolower(text)
  if (grepl('\\b(no|not|except|exclude|without|never)\\b', text)) {
    return(character())
  }
  text <- gsub(
    'simplified molecular[ -]input[ -]line[ -]entry[ -]system',
    'smiles',
    text
  )
  text <- gsub('upper bound', 'maximum', text, fixed = TRUE)
  words <- strsplit(text, '[^[:alnum:]]+')[[1L]]
  aliases <- c(
    molecule = 'chemical',
    molecular = 'chemical',
    compound = 'chemical',
    substance = 'chemical',
    id = 'identifier',
    identifiers = 'identifier',
    ids = 'identifier',
    max = 'maximum',
    min = 'minimum',
    number = 'count',
    quantity = 'count',
    matching = 'search',
    match = 'search',
    matches = 'search',
    find = 'search',
    records = 'result',
    record = 'result',
    entries = 'result',
    rows = 'result',
    results = 'result',
    items = 'result',
    returned = 'return',
    returning = 'return'
  )
  known <- words %in% names(aliases)
  words[known] <- unname(aliases[words[known]])
  ignore <- c(
    'a',
    'an',
    'the',
    'of',
    'that',
    'this',
    'for',
    'with',
    'by',
    'to',
    'at',
    'be',
    'in',
    'on',
    'as',
    'or',
    'and',
    'is',
    'are',
    'can',
    'must',
    'should',
    'will',
    'you',
    'your',
    'from',
    'input',
    'output',
    'parameter',
    'field',
    'value',
    'values',
    'string',
    'text',
    'return',
    'provide',
    'supply',
    'given',
    'use',
    'used',
    'using',
    'describing',
    'description',
    'encode',
    'encoded',
    'encoding',
    'representation',
    'represented',
    'notation',
    'format'
  )
  setdiff(words[nchar(words) > 1L], ignore)
}

# Even near-identical templates can describe opposite ends of a range.
# Preserve the *first* axis mentioned when both appear in the instructions.
description_overlap <- function(a, b) {
  if (!length(a) || !length(b)) {
    return(NULL)
  }
  formats <- c('smiles', 'inchi', 'inchikey')
  roles <- c(
    formats,
    'minimum',
    'maximum',
    'first',
    'last',
    'begin',
    'beginning',
    'start',
    'end',
    'before',
    'after',
    'latitude',
    'longitude',
    'primary',
    'secondary',
    'lower',
    'upper'
  )
  if (!identical(intersect(a, roles), intersect(b, roles))) {
    return(NULL)
  }
  shared <- intersect(a, b)
  if (!length(shared)) {
    return(NULL)
  }
  # Allow one extra concept, not a substitution between two distinct nouns.
  total <- length(union(a, b))
  if (total - length(shared) > 1L) {
    return(NULL)
  }
  if (length(shared) < 2L && !any(shared %in% formats)) {
    return(NULL)
  }
  list(shared = sort(shared, method = 'radix'), total = total)
}

# Do not extend a pair's evidence to unrelated meanings of the same name.
ambiguous_descriptions <- function(texts) {
  if (length(texts) < 2L) {
    return(FALSE)
  }
  terms <- lapply(texts, description_concepts)
  for (i in seq_len(length(terms) - 1L)) {
    for (j in seq.int(i + 1L, length(terms))) {
      if (is.null(description_overlap(terms[[i]], terms[[j]]))) return(TRUE)
    }
  }
  FALSE
}

# Compare distinct definitions sharing a concept. Evidence is pairwise: a link
# from A to B and another from B to C do not imply that A means C.
description_pairs <- function(rows) {
  definitions <- unique(rows[
    !is.na(rows$text) & nzchar(rows$normalized),
    c('normalized', 'text'),
    drop = FALSE
  ])
  terms <- lapply(definitions$text, description_concepts)
  index <- split(
    rep(seq_along(terms), lengths(terms)),
    unlist(terms, use.names = FALSE)
  )
  best <- list()
  for (i in seq_along(terms)) {
    a <- terms[[i]]
    neighbors <- unique(unlist(index[a], use.names = FALSE))
    for (j in neighbors[neighbors > i]) {
      pair <- definitions$normalized[c(i, j)]
      if (pair[[1L]] == pair[[2L]]) {
        next
      }
      match <- description_overlap(a, terms[[j]])
      if (is.null(match)) {
        next
      }
      overlap <- match$shared
      total <- match$total
      score <- length(overlap) / total
      fields <- sort(pair, method = 'radix')
      key <- paste(fields, collapse = ' ')
      if (is.null(best[[key]]) || best[[key]]$score < score) {
        best[[key]] <- list(
          fields = fields,
          score = score,
          evidence = paste0(
            'Shared concepts (',
            length(overlap),
            '/',
            total,
            '): ',
            paste(overlap, collapse = ', ')
          )
        )
      }
    }
  }
  best
}

description_proposals <- function(rows) {
  groups <- split(seq_len(nrow(rows)), rows$service)
  if (length(groups) > 1L) {
    groups <- c(groups, list(seq_len(nrow(rows))))
  }
  found <- character()
  result <- list()
  for (i in groups[lengths(groups) > 1L]) {
    scope <- rows[i, , drop = FALSE]
    matches <- description_pairs(scope)
    if (length(unique(scope$service)) > 1L) {
      matches <- matches[setdiff(names(matches), found)]
    }
    found <- union(found, names(matches))
    for (match in matches) {
      result[[length(result) + 1L]] <- parameter_proposal(
        scope[scope$normalized %in% match$fields, , drop = FALSE],
        'description',
        match$evidence
      )
    }
  }
  result
}

# Treat a difference in explicit units as a warning, never a conversion.
proposal_units <- function(text) {
  if (is.na(text)) {
    return(NA_character_)
  }
  aliases <- c(
    second = 's',
    seconds = 's',
    sec = 's',
    secs = 's',
    millisecond = 'ms',
    milliseconds = 'ms',
    msec = 'ms',
    minute = 'min',
    minutes = 'min',
    mins = 'min',
    hour = 'h',
    hours = 'h',
    hr = 'h',
    hrs = 'h',
    days = 'day',
    weeks = 'week',
    months = 'month',
    years = 'year',
    metre = 'm',
    metres = 'm',
    meter = 'm',
    meters = 'm',
    kilometre = 'km',
    kilometres = 'km',
    kilometer = 'km',
    kilometers = 'km',
    mile = 'mi',
    miles = 'mi',
    foot = 'ft',
    feet = 'ft',
    kilogram = 'kg',
    kilograms = 'kg',
    gram = 'g',
    grams = 'g',
    milligram = 'mg',
    milligrams = 'mg',
    celsius = '\u00b0c',
    fahrenheit = '\u00b0f',
    percent = '%',
    percentage = '%'
  )
  words <- strsplit(tolower(text), "[^a-z%\u00b0']+")[[1L]]
  units <- c(
    aliases[words[words %in% names(aliases)]],
    intersect(words, aliases)
  )
  if (!length(units)) {
    return(NA_character_)
  }
  paste(sort(unique(units), method = 'radix'), collapse = '/')
}
