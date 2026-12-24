# Local, self-contained examples for author review. API keys and actual
# defaults are deliberately absent from the candidate descriptions.
proposal_route <- function(
  name,
  description,
  type = 'string',
  required = TRUE,
  group = 'chemicals',
  location = 'query',
  ...
) {
  list(
    name = name,
    description = description,
    type = type,
    required = required,
    group = group,
    location = location,
    extra = list(...)
  )
}

proposal_names <- function() {
  field <- function(name) proposal_route(name, 'Identifier of the chemical.')
  list(
    findChemical = field('chemicalId'),
    listHazards = field('chemical_id'),
    describeChemical = field('CHEMICAL_ID')
  )
}

proposal_schema <- function(file, routes, api = 'chemistry') {
  paths <- lapply(names(routes), function(wrapper) {
    r <- routes[[wrapper]]
    field <- c(
      list(
        name = r$name,
        `in` = r$location,
        description = r$description,
        required = r$required,
        schema = if (is.null(r$extra$schema)) {
          list(type = r$type)
        } else {
          r$extra$schema
        }
      ),
      r$extra[setdiff(names(r$extra), 'schema')]
    )
    list(
      get = list(
        tags = list(r$group),
        operationId = wrapper,
        parameters = list(field),
        responses = list('200' = list(description = 'OK'))
      )
    )
  })
  names(paths) <- paste0('/', names(routes))
  doc <- list(
    openapi = '3.0.3',
    info = list(title = api, version = '1'),
    servers = list(list(url = paste0('https://', api, '.invalid'))),
    paths = paths
  )
  jsonlite::write_json(doc, file, auto_unbox = TRUE, null = 'null')
  file
}

proposal_client <- function(root, routes = proposal_names()) {
  file <- tempfile(fileext = '.json')
  on.exit(unlink(file))
  parameter_client(root, proposal_schema(file, routes), 'chemistry')
}

test_that('name proposals retain wire spellings and reviewable group scope without writes', {
  root <- withr::local_tempdir()
  proposal_client(root)
  before <- parameter_hashes(root)
  inventory <- specmill::inspect_parameters(root)
  result <- specmill::propose_parameters(root)
  expect_identical(parameter_hashes(root), before)
  expect_identical(result, specmill::propose_parameters(root))
  rows <- result$suggestions
  expect_equal(nrow(rows), 1L)
  expect_identical(rows$basis, 'name')
  expect_identical(rows$api, 'chemistry')
  expect_identical(rows$service, 'chemicals')
  expect_identical(rows$location, 'query')
  expect_identical(rows$n_affected, 3L)
  expect_match(rows$evidence, 'chemical_id')
  expect_setequal(
    rows$names[[1L]],
    c('chemicalId', 'chemical_id', 'CHEMICAL_ID')
  )
  expect_setequal(result$uses$use_id, inventory$uses$use_id)
  expect_setequal(result$uses$wrapper, names(proposal_names()))
  expect_true(all(
    result$uses$rule_id == rows$rule_id & result$uses$match == 'affected'
  ))
  expect_identical(result$uses$wire_name, result$uses$name)
  draft <- yaml::yaml.load(result$yaml, handlers = list(seq = function(x) x))
  expect_identical(draft$rules, result$rules)
  rule <- draft$rules[[rows$rule_id]]
  expect_identical(rule$scope, list(api = 'chemistry', group = 'chemicals'))
  expect_identical(rule$names, as.list(rows$names[[1L]]))
  expect_identical(rule$description, 'Identifier of the chemical.')
  expect_identical(rule$type, 'string')
  expect_true(rule$required)
  expect_false(any(c('default', 'example', 'public_name') %in% names(rule)))
  expect_equal(nrow(parameter_generate(root, 'plan')$parameter_rules), 0L)
})

test_that('description evidence works offline across distinct words and rejects boilerplate', {
  root <- withr::local_tempdir()
  fields <- list(
    descriptors = proposal_route(
      'smiles',
      'SMILES string describing a chemical structure.'
    ),
    fingerprint = proposal_route(
      'structure',
      'Encode the molecule using simplified molecular input line entry system notation.'
    ),
    registry = proposal_route(
      'inchi',
      'InChI notation for a chemical structure.'
    ),
    unrelated = proposal_route('product', 'Product inventory number.'),
    first = proposal_route('filter', 'Input string to use.'),
    second = proposal_route('identifier', 'Input string to use.'),
    placeholder = proposal_route('missing', 'TODO'),
    other = proposal_route('parameter', 'TODO'),
    deny = proposal_route(
      'excluded',
      'Do not supply a SMILES string for this molecule.'
    ),
    a = proposal_route(
      'limit',
      'Maximum count of search results to return.',
      type = 'integer'
    ),
    b = proposal_route(
      'pageSize',
      'Upper bound on the number of matching records.',
      type = 'integer'
    )
  )
  proposal_client(root, fields)
  before <- parameter_hashes(root)
  attempts <- 0L
  block <- function(...) {
    attempts <<- attempts + 1L
    stop('No network')
  }
  testthat::local_mocked_bindings(new_handle = block, .package = 'curl')
  testthat::local_mocked_bindings(req_perform = block, .package = 'httr2')
  result <- specmill::propose_parameters(root)
  expect_identical(attempts, 0L)
  expect_identical(before, parameter_hashes(root))
  expect_equal(nrow(result$suggestions), 2L)
  expect_true(all(result$suggestions$basis == 'description'))
  expect_setequal(
    result$uses$name,
    c('smiles', 'structure', 'pageSize', 'limit')
  )
  chemicals <- subset(result$suggestions, type == 'string')
  expect_setequal(chemicals$names[[1L]], c('smiles', 'structure'))
  expect_match(chemicals$evidence, 'smiles')
  expect_match(chemicals$evidence, 'chemical')
  expect_setequal(
    subset(result$uses, rule_id == chemicals$rule_id)$text,
    c(fields$descriptors$description, fields$fingerprint$description)
  )
  expect_setequal(
    subset(result$suggestions, type == 'integer')$names[[1L]],
    c('limit', 'pageSize')
  )
  expect_identical(result, specmill::propose_parameters(root))
})

test_that('the preview explains units, shapes and requiredness without widening a rule', {
  root <- withr::local_tempdir()
  duration <- function(unit, type = 'number', required = TRUE) {
    proposal_route('duration', paste('Elapsed time in', unit), type, required)
  }
  proposal_client(
    root,
    list(
      startTask = duration('seconds'),
      pollTask = duration('sec'),
      waitTask = duration('milliseconds'),
      timeText = duration('s', 'string'),
      stopTask = duration('s', required = FALSE),
      firstQuery = proposal_route('query', 'A postcode.'),
      nextQuery = proposal_route('query', 'International chemical notation.')
    )
  )
  p <- specmill::propose_parameters(root)
  expect_equal(nrow(p$suggestions), 2L)
  time <- subset(p$suggestions, type == 'number')
  expect_true(time$required)
  expect_identical(time$n_affected, 3L)
  expect_false(time$draft)
  expect_false(time$rule_id %in% names(p$rules))
  expect_match(time$review, 'units')
  expect_match(time$review, 'type')
  expect_match(time$review, 'requiredness')
  uses <- subset(p$uses, rule_id == time$rule_id)
  expect_setequal(
    subset(uses, match == 'incompatible')$wrapper,
    c('timeText', 'stopTask')
  )
  expect_setequal(subset(uses, match == 'affected')$unit, c('s', 'ms'))
  expect_match(
    subset(uses, wrapper == 'timeText')$reason,
    'Expected number but found string'
  )
  expect_match(subset(uses, wrapper == 'stopTask')$reason, 'Requiredness')
  expect_setequal(uses$type, c('number', 'string'))
  expect_setequal(uses$required, c(TRUE, FALSE))
  expect_setequal(uses$schema_required, c(TRUE, FALSE))
  generic <- subset(p$suggestions, type == 'string')
  expect_match(generic$review, 'generic')
  expect_match(generic$review, 'descriptions')
  expect_false(generic$draft)
  expect_length(p$rules, 0L)
})

test_that('flat array item types are part of an approval and of its exceptions', {
  root <- withr::local_tempdir()
  ids <- function(type) {
    proposal_route(
      'ids',
      'The requested chemical identifiers.',
      type = 'array',
      schema = list(type = 'array', items = list(type = type))
    )
  }
  proposal_client(
    root,
    list(
      listById = ids('integer'),
      details = ids('integer'),
      byName = ids('string')
    )
  )
  p <- specmill::propose_parameters(root)
  expect_identical(p$suggestions$n_affected, 2L)
  expect_identical(p$rules[[1L]]$items, list(type = 'integer'))
  expect_match(p$suggestions$review, 'type')
  exception <- subset(p$uses, match == 'incompatible')
  expect_identical(exception$wrapper, 'byName')
  expect_match(exception$reason, 'array items')
  write_parameter_rules(root, p$rules)
  applied <- specmill::inspect_parameters(root)$parameter_rules
  expect_setequal(
    subset(applied, status == 'inherited')$wrapper,
    c('listById', 'details')
  )
  expect_identical(subset(applied, status == 'incompatible')$wrapper, 'byName')
})

test_that('empty proposals have a stable shape and never invent descriptions', {
  root <- withr::local_tempdir()
  parameter_client(root)
  full <- specmill::propose_parameters(root)
  parameter_schema_edit(root, function(doc) {
    doc$paths <- lapply(doc$paths, function(route) {
      route$get$parameters <- NULL
      route
    })
    doc
  })
  empty <- specmill::propose_parameters(root)
  for (name in c('uses', 'suggestions')) {
    expect_s3_class(empty[[name]], 'data.frame')
    expect_equal(nrow(empty[[name]]), 0L)
    expect_identical(names(empty[[name]]), names(full[[name]]))
    expect_identical(
      vapply(empty[[name]], typeof, character(1)),
      vapply(full[[name]], typeof, character(1))
    )
  }
  expect_length(empty$rules, 0L)
  expect_match(empty$yaml, 'rules: {}', fixed = TRUE)
  unique <- withr::local_tempdir()
  proposal_client(unique, list(only = proposal_route('query', 'A term.')))
  expect_identical(specmill::propose_parameters(unique), empty)
  missing <- withr::local_tempdir()
  proposal_client(
    missing,
    list(
      a = proposal_route('smiles', 'TODO'),
      b = proposal_route('SMILES', 'smiles')
    )
  )
  p <- specmill::propose_parameters(missing)
  expect_equal(nrow(p$suggestions), 1L)
  expect_match(p$suggestions$review, 'no usable description')
  expect_false(p$suggestions$draft)
  expect_length(p$rules, 0L)
  expect_true(all(is.na(p$uses$text)))
})

test_that('unrelated APIs and locations do not broaden a proposed rule', {
  root <- withr::local_tempdir()
  parameter_two_apis(root)
  p <- specmill::propose_parameters(root)
  limit <- subset(p$uses, name == 'limit')
  expect_setequal(limit$service, c('east_lookup', 'west_lookup'))
  expect_identical(length(unique(limit$rule_id)), 2L)
  for (id in unique(limit$rule_id)) {
    uses <- subset(limit, rule_id == id)
    expect_equal(nrow(uses), 3L)
    expect_identical(
      p$rules[[id]]$scope,
      list(api = unique(uses$api), group = unique(uses$service))
    )
  }
  groups <- withr::local_tempdir()
  proposal_client(
    groups,
    list(
      codes = proposal_route(
        'code',
        'Identifier of the chemical.',
        group = 'registry'
      ),
      queryId = proposal_route(
        'code',
        'Identifier of the chemical.',
        group = 'descriptors'
      ),
      header = proposal_route(
        'code',
        'Identifier of the chemical.',
        location = 'header'
      )
    )
  )
  result <- specmill::propose_parameters(groups)
  expect_setequal(result$uses$wrapper, c('codes', 'queryId'))
  expect_true(is.na(result$suggestions$service))
  expect_match(result$suggestions$review, 'multiple groups')
  expect_identical(result$rules[[1L]]$scope, list(api = 'chemistry'))
})

test_that('authors select one rule, preserve exceptions and inspect the next matching route', {
  root <- withr::local_tempdir()
  parameter_client(root)
  file <- parameter_policy_file(root)
  settings <- read_parameter_policy(file)
  settings$selection <- list(exclude = list('^/sparql$'))
  settings$operations[['GET /lookup/pair']] <- list(
    parameters = list('query limit' = list(name = 'rows', default = 12L))
  )
  settings$operations[['GET /lookup/term']] <- list(
    docs = list(parameters = list(limit = 'Author text for term lookups.'))
  )
  yaml::write_yaml(settings, file)
  inventory <- specmill::inspect_parameters(root)
  before <- parameter_hashes(root)
  p <- specmill::propose_parameters(root)
  expect_identical(before, parameter_hashes(root))
  targets <- subset(p$uses, name == 'limit')
  expect_identical(subset(targets, match == 'exception')$wrapper, 'lookupTerms')
  expect_match(subset(targets, match == 'exception')$reason, 'Local')
  expect_identical(subset(targets, public_name == 'rows')$wire_name, 'limit')
  expect_setequal(
    targets$use_id,
    subset(inventory$uses, service == 'lookup' & name == 'limit')$use_id
  )
  id <- unique(targets$rule_id)
  expect_length(id, 1L)
  expect_match(subset(p$suggestions, rule_id == id)$review, 'exception')
  expect_identical(subset(p$suggestions, rule_id == id)$n_affected, 2L)
  approved <- p$rules[id]
  expect_identical(
    approved[[1L]]$description,
    'Specifies the maximum number of matches to return.'
  )
  expect_false(grepl('Author text', p$yaml, fixed = TRUE))
  expect_length(approved[[1L]]$names, 1L)
  expect_null(approved[[1L]]$default)
  approved[[1L]]$description <- 'Maximum number of matching concepts.'
  write_parameter_rules(root, approved)
  before <- parameter_hashes(root)
  plan <- parameter_generate(root, 'plan')
  expect_identical(before, parameter_hashes(root))
  expect_setequal(
    subset(plan$parameter_rules, status == 'inherited')$wrapper,
    c('lookupPairs', 'lookupDescriptors')
  )
  expect_true(all(plan$parameter_rules$change == 'new'))
  expect_identical(
    subset(plan$parameter_rules, status == 'exception')$wrapper,
    'lookupTerms'
  )
  parameter_generate(root, 'apply')
  parameter_schema_edit(root, function(doc) {
    new <- doc$paths[['/lookup/descriptor']]
    new$get$operationId <- 'lookupChemicals'
    doc$paths[['/lookup/chemical']] <- new
    doc
  })
  before <- parameter_hashes(root)
  updated <- specmill::inspect_parameters(root)
  plan <- parameter_generate(root, 'plan')
  refreshed <- specmill::propose_parameters(root)
  expect_identical(parameter_hashes(root), before)
  expect_identical(plan$parameter_rules, updated$parameter_rules)
  expect_identical(
    subset(plan$parameter_rules, change == 'new')$wrapper,
    'lookupChemicals'
  )
  limits <- subset(updated$uses, name == 'limit')
  expect_identical(subset(limits, public_name == 'rows')$default[[1L]], 12L)
  expect_identical(
    subset(limits, wrapper == 'lookupTerms')$description,
    'Author text for term lookups.'
  )
  expect_identical(
    subset(limits, wrapper == 'lookupChemicals')$description,
    approved[[1L]]$description
  )
  expect_identical(
    subset(limits, wrapper == 'sparqlQuery')$default[[1L]],
    1000L
  )
  expect_false(id %in% names(refreshed$rules))
  covered <- subset(refreshed$uses, rule_id == id & match == 'covered')
  expect_setequal(
    covered$wrapper,
    c('lookupDescriptors', 'lookupPairs', 'lookupChemicals')
  )
  expect_true(all(covered$existing_rule == id))
  expect_match(
    subset(refreshed$suggestions, rule_id == id)$review,
    'existing rule'
  )
  parameter_generate(root, 'apply')
  stable <- parameter_hashes(root)
  parameter_generate(root, 'apply')
  parameter_generate(root, 'check')
  expect_identical(parameter_hashes(root), stable)
})

test_that('overlapping candidates and reserved IDs cannot overwrite reviewed choices', {
  root <- withr::local_tempdir()
  routes <- proposal_names()
  proposal_client(root, routes)
  first <- specmill::propose_parameters(root)
  reserved <- first$rules
  reserved[[1L]]$names <- list('archived')
  write_parameter_rules(root, reserved)
  again <- specmill::propose_parameters(root)
  expect_false(again$suggestions$draft)
  expect_match(again$suggestions$review, 'existing rule')
  expect_length(again$rules, 0L)
  pairs <- withr::local_tempdir()
  routes$third <- proposal_route('structure', 'Molecule identifier.')
  proposal_client(pairs, routes)
  result <- specmill::propose_parameters(pairs)
  expect_setequal(result$suggestions$basis, c('name', 'description'))
  expect_true(all(grepl('overlap', result$suggestions$review)))
  expect_true(all(result$suggestions$draft[result$suggestions$basis == 'name']))
  expect_false(any(result$suggestions$draft[
    result$suggestions$basis == 'description'
  ]))
  expect_length(result$rules, 1L)
  expect_identical(result$rules, first$rules)
})

test_that('similar template text does not conflate date endpoints or coordinate axes', {
  # Abbreviated ECHO air monitoring descriptions in specmill-schemas af23ee7.
  root <- withr::local_tempdir()
  corner <- function(axis, position) {
    proposal_route(
      paste0(axis, position),
      paste(
        axis,
        'of',
        position,
        'corner of the box that bounds the resulting facilities. The latitude and longitude of both corners of the bounding box must be provided.'
      )
    )
  }
  proposal_client(
    root,
    list(
      from = proposal_route(
        'p_begin_dt',
        'The beginning date (mm/dd/yyyy) for the sample period.'
      ),
      until = proposal_route(
        'p_end_dt',
        'The end date (mm/dd/yyyy) for the sample period.'
      ),
      lat = proposal_route('p_lat', 'Latitude location in decimal degrees.'),
      lon = proposal_route('p_long', 'Longitude location in decimal degrees.'),
      y = proposal_route('ymax', 'Maximum latitude value in decimal degrees.'),
      minY = proposal_route(
        'ymin',
        'Minimum latitude value in decimal degrees.'
      ),
      first = corner('Latitude', '1st'),
      second = corner('Longitude', '1st'),
      last = corner('Latitude', '2nd'),
      smiles = proposal_route('smiles', 'SMILES string.'),
      structure = proposal_route('structure', 'Molecule in SMILES notation.'),
      other = proposal_route('mol', 'Molecule in InChI notation.')
    )
  )
  p <- specmill::propose_parameters(root)
  expect_equal(nrow(p$suggestions), 1L)
  expect_setequal(p$uses$name, c('smiles', 'structure'))
  expect_true(all(p$suggestions$draft))
  expect_match(p$suggestions$evidence, 'smiles')
})

test_that('multiple senses of the same name do not justify a wider description rule', {
  root <- withr::local_tempdir()
  proposal_client(
    root,
    list(
      a = proposal_route('smiles', 'A SMILES string describing the molecule.'),
      b = proposal_route(
        'structure',
        'A chemical structure in SMILES notation.'
      ),
      c = proposal_route('structure', 'A hierarchy of organizational units.'),
      d = proposal_route('offset', 'Start index for the results.'),
      e = proposal_route(
        'offset',
        'Start index for the results.',
        type = 'integer'
      )
    )
  )
  p <- specmill::propose_parameters(root)
  pair <- subset(p$suggestions, basis == 'description')
  expect_false(pair$draft)
  expect_match(pair$review, 'ambiguous')
  expect_setequal(
    subset(p$uses, rule_id == pair$rule_id)$wrapper,
    c('a', 'b', 'c')
  )
  offset <- subset(
    p$suggestions,
    rule_id %in% p$uses$rule_id[p$uses$name == 'offset']
  )
  expect_false(offset$draft)
  expect_match(offset$review, 'ambiguous selector')
})

test_that('a draft is opt-in, separate from active inputs and never overwritten', {
  root <- withr::local_tempdir()
  parameter_client(root)
  plain <- specmill::propose_parameters(root)
  before <- parameter_hashes(root)
  for (name in c(
    'apis/other.yml',
    'man/draft.yml',
    'schema/extra.yml',
    'R/review.R',
    'inst/example.yml',
    'tests/draft.yml',
    '.specmill/input.yml',
    '.git/hooks/post-checkout',
    'specmill.yml',
    '../draft.yml',
    file.path(root, 'outside.yml')
  )) {
    expect_error(
      specmill::propose_parameters(root, file = name),
      'Proposal file|Unsafe project path'
    )
  }
  expect_identical(before, parameter_hashes(root))
  draft <- 'review/parameters.yml'
  path <- file.path(root, draft)
  saved <- specmill::propose_parameters(root, file = draft)
  expect_identical(saved, plain)
  expect_identical(paste(readLines(path), collapse = '\n'), saved$yaml)
  expect_match(saved$yaml, 'Unreviewed')
  expect_identical(
    yaml::read_yaml(path, handlers = list(seq = function(x) x))$rules,
    saved$rules
  )
  after <- parameter_hashes(root)
  expect_identical(after[names(before)], before)
  expect_identical(setdiff(names(after), names(before)), path)
  writeLines('local notes', path)
  expect_error(
    specmill::propose_parameters(root, file = draft),
    'Proposal file'
  )
  expect_identical(readLines(path), 'local notes')
  expect_equal(nrow(parameter_generate(root, 'plan')$parameter_rules), 0L)
  expect_identical(plain, specmill::propose_parameters(root))
})

test_that('a draft cannot be picked up by a custom schema pattern', {
  root <- withr::local_tempdir()
  parameter_client(root)
  subdir <- file.path(root, 'captures')
  dir.create(subdir)
  file.copy(
    file.path(root, 'schema/openapi.json'),
    file.path(subdir, 'source.json')
  )
  file <- parameter_policy_file(root)
  cfg <- read_parameter_policy(file)
  cfg$schemas <- list(patterns = list('captures/*'))
  yaml::write_yaml(cfg, file)
  before <- parameter_hashes(root)
  expect_error(
    specmill::propose_parameters(root, file = 'captures/draft.yml'),
    'schema pattern'
  )
  expect_identical(before, parameter_hashes(root))
})

test_that('a draft refuses a symlink in its parent path', {
  skip_on_os('windows')
  root <- withr::local_tempdir()
  outside <- withr::local_tempdir()
  parameter_client(root)
  expect_true(file.symlink(outside, file.path(root, 'review')))
  expect_error(
    specmill::propose_parameters(root, file = 'review/draft.yml'),
    'Symlink'
  )
  expect_length(list.files(outside), 0L)
})

test_that('drafts never infer defaults, expose credentials or assume a direct wire mapping', {
  root <- withr::local_tempdir()
  token <- proposal_route(
    'apiKey',
    'Access credential.',
    location = 'header',
    required = FALSE,
    example = 'private-example-canary',
    schema = list(type = 'string', default = 'private-default-canary')
  )
  excluded <- proposal_route(
    'hidden',
    'This flag is optional.',
    type = 'boolean',
    required = FALSE
  )
  base <- proposal_route(
    'limit',
    'Up to 50 matches.',
    type = 'integer',
    required = FALSE,
    example = 5L,
    schema = list(type = 'integer', default = 10L)
  )
  proposal_client(
    root,
    list(
      one = token,
      two = token,
      three = excluded,
      four = excluded,
      five = base,
      six = base
    )
  )
  path <- parameter_policy_file(root, 'chemicals')
  settings <- read_parameter_policy(path)
  settings$operations[['GET /one']] <- list(
    parameters = list('header apiKey' = list(env = 'SPEC_PROPOSE_KEY'))
  )
  settings$operations[['GET /three']] <- list(
    parameters = list('query hidden' = list(exclude = TRUE))
  )
  yaml::write_yaml(settings, path)
  withr::local_envvar(c(SPEC_PROPOSE_KEY = 'private-env-canary'))
  p <- specmill::propose_parameters(root)
  expect_false(any(grepl('private-.*canary', deparse(p))))
  expect_setequal(
    subset(p$uses, match == 'unavailable')$wrapper,
    c('one', 'three')
  )
  expect_length(p$rules, 1L)
  expect_identical(p$rules[[1L]]$names, list('limit'))
  expect_identical(p$rules[[1L]]$description, 'Up to 50 matches.')
  expect_false(any(
    c('example', 'default', 'public_name') %in% names(p$rules[[1L]])
  ))
  expect_false(grepl('default:|example:', p$yaml))
})

test_that('rule IDs, evidence and YAML do not depend on schema order', {
  root <- withr::local_tempdir()
  proposal_client(
    root,
    c(
      proposal_names(),
      list(
        getStructure = proposal_route(
          'structure',
          'Molecular notation in SMILES.'
        ),
        getSmiles = proposal_route('smiles', 'SMILES notation for a chemical.')
      )
    )
  )
  first <- specmill::propose_parameters(root)
  parameter_schema_edit(root, function(doc) {
    doc$paths <- rev(doc$paths)
    doc
  })
  expect_identical(specmill::propose_parameters(root), first)
  expect_equal(nrow(first$suggestions), 2L)
  expect_identical(length(first$rules), 2L)
})

test_that('authors can select an alias rule instead of two overlapping name drafts', {
  root <- withr::local_tempdir()
  # ECHO qid and p_qid can both be repeated on related routes.
  one <- proposal_route('p_qid', 'Identifier for the previous search.')
  two <- proposal_route('qid', 'ID for the previous search.')
  proposal_client(root, list(a = one, b = one, c = two, d = two))
  p <- specmill::propose_parameters(root)
  expect_equal(nrow(p$suggestions), 3L)
  expect_equal(length(p$rules), 2L)
  pair <- subset(p$suggestions, basis == 'description')
  expect_match(pair$review, 'overlap')
  expect_false(pair$draft)
  expect_match(pair$yaml, 'Unreviewed')
  expect_false(grepl(pair$rule_id, p$yaml, fixed = TRUE))
  choice <- yaml::yaml.load(
    pair$yaml,
    handlers = list(seq = function(x) x)
  )$rules
  expect_identical(names(choice), pair$rule_id)
  expect_setequal(unlist(choice[[1L]]$names), c('qid', 'p_qid'))
  write_parameter_rules(root, choice)
  applied <- specmill::inspect_parameters(root)$parameter_rules
  expect_setequal(applied$wrapper, c('a', 'b', 'c', 'd'))
  expect_true(all(applied$status == 'inherited'))
  expect_true(all(is.na(specmill::propose_parameters(root)$suggestions$yaml)))
})

test_that('schema pattern checks use the same path even with repeated separators', {
  root <- withr::local_tempdir()
  parameter_client(root)
  dir.create(file.path(root, 'captures'))
  file.copy(
    file.path(root, 'schema/openapi.json'),
    file.path(root, 'captures/dsource.json')
  )
  path <- parameter_policy_file(root)
  cfg <- read_parameter_policy(path)
  cfg$schemas <- list(patterns = list('captures/d*'))
  yaml::write_yaml(cfg, path)
  before <- parameter_hashes(root)
  expect_error(
    specmill::propose_parameters(root, file = 'captures//draft.yml'),
    'schema pattern'
  )
  expect_identical(parameter_hashes(root), before)
})

test_that('existing incompatible rules cannot claim coverage of another shape', {
  root <- withr::local_tempdir()
  proposal_client(root)
  wrong <- specmill::propose_parameters(root)$rules[[1L]]
  wrong$type <- 'integer'
  write_parameter_rules(root, list(integer_id = wrong))
  p <- specmill::propose_parameters(root)
  expect_identical(p$suggestions$n_affected, 3L)
  expect_true(p$suggestions$draft)
  expect_true(all(p$uses$match == 'affected'))
  expect_true(all(is.na(p$uses$existing_rule)))
  expect_true(all(p$uses$incompatible_rule == 'integer_id'))
  expect_match(p$suggestions$review, 'incompatible rule')
  write_parameter_rules(root, c(list(integer_id = wrong), p$rules))
  plan <- specmill::inspect_parameters(root)$parameter_rules
  expect_equal(sum(plan$status == 'inherited'), 3L)
  expect_equal(sum(plan$status == 'incompatible'), 3L)
})

test_that('a generic description cannot bridge two conflicting meanings', {
  root <- withr::local_tempdir()
  proposal_client(
    root,
    list(
      common = proposal_route('RECORD_ID', 'Record identifier'),
      order = proposal_route('recordId', 'Record identifier for order'),
      customer = proposal_route('record_id', 'Record identifier for customer')
    )
  )
  p <- specmill::propose_parameters(root)
  expect_match(p$suggestions$review, 'ambiguous meaning')
  expect_false(p$suggestions$draft)
  expect_true(is.na(p$suggestions$yaml))
  expect_length(p$rules, 0L)
})

test_that('case and optional word separators yield the same name candidate', {
  root <- withr::local_tempdir()
  original <- proposal_names()
  proposal_client(
    root,
    c(
      original,
      list(other = proposal_route('chemicalid', 'Identifier of the chemical.'))
    )
  )
  p <- specmill::propose_parameters(root)
  expect_identical(p$suggestions$basis, 'name')
  expect_setequal(
    p$suggestions$names[[1L]],
    c('chemicalId', 'chemicalid', 'chemical_id', 'CHEMICAL_ID')
  )
  expect_identical(p$suggestions$n_affected, 4L)
})

test_that('operation exceptions use the YAML setting rather than a directory name', {
  root <- withr::local_tempdir()
  limit <- proposal_route('limit', 'A number of matches.')
  proposal_client(root, list(one = limit, two = limit, three = limit))
  path <- parameter_policy_file(root, 'chemicals')
  cfg <- read_parameter_policy(path)
  cfg$defaults$parameters[['query limit']] <- list(
    description = 'A group default.'
  )
  project <- file.path(root, 'specmill.yml')
  dir.create(file.path(root, 'apis/operations'))
  yaml::write_yaml(cfg, file.path(root, 'apis/operations/chemicals.yml'))
  writeLines(
    sub(
      'apis/chemicals.yml',
      'apis/operations/chemicals.yml',
      readLines(project),
      fixed = TRUE
    ),
    project
  )
  p <- specmill::propose_parameters(root)
  limits <- subset(p$uses, name == 'limit')
  expect_equal(nrow(limits), 3L)
  expect_true(all(limits$match == 'unavailable'))
  expect_true(all(grepl('scope review', limits$reason)))
})

test_that('draft guards honor the schema loader character class globs', {
  skip_on_os('windows')
  root <- withr::local_tempdir()
  parameter_client(root)
  dir.create(file.path(root, 'captures'))
  file.copy(
    file.path(root, 'schema/openapi.json'),
    file.path(root, 'captures/source.json')
  )
  path <- parameter_policy_file(root)
  cfg <- read_parameter_policy(path)
  cfg$schemas <- list(patterns = list('captures/[]ts]*'))
  yaml::write_yaml(cfg, path)
  before <- parameter_hashes(root)
  expect_error(
    specmill::propose_parameters(root, file = 'captures/test.yml'),
    'schema pattern'
  )
  expect_identical(parameter_hashes(root), before)
})
