test_that('generated alternatives and rejections detect fixed values and lost guards', {
  root <- file.path(withr::local_tempdir(), 'autotrial')
  automatic_client(root)
  rows <- automatic_generate(root)$automatic_tests
  get <- subset(rows, wrapper == 'get_item' & layer == 'wrapper')
  expect_true(all(
    c('minimal', 'vary language', 'required item_id', 'enum language') %in%
      get$case
  ))
  expect_true('minimum page' %in% rows$case)
  expect_true(all(c('required body', 'required body title') %in% rows$case))
  expect_true(all(get$test %in% automatic_run(root)$test))
  fixed <- automatic_fault(
    root,
    'get_item.R',
    '"language" = params[["language"]]',
    '"language" = "en"'
  )
  expect_detection(
    fixed,
    'automatic autotrial get_item wrapper vary language',
    'case$request'
  )
  missing <- automatic_fault(
    root,
    'get_item.R',
    'if (base::is.null(item_id))',
    'if (FALSE)'
  )
  expect_true(get$test[get$case == 'required item_id'] %in% missing$test)
})

test_that('same-type inputs, defaults and limited domains have distinct coverage', {
  work <- withr::local_tempdir()
  schema <- file.path(work, 'pairs.yml')
  writeLines(
    c(
      "openapi: 3.0.3",
      "info: {title: Pairs, version: '1'}",
      'paths:',
      '  /pair:',
      '    get:',
      '      operationId: pair',
      '      parameters:',
      '        - {in: query, name: left, schema: {type: string}}',
      '        - {in: query, name: right, schema: {type: string}}',
      '        - {in: query, name: only, schema: {type: string, enum: [fixed]}}',
      '        - {in: query, name: language, schema: {type: string, enum: [en, fr], default: fr}}',
      '        - {in: query, name: flag, schema: {type: boolean}}',
      '        - {in: query, name: count, schema: {type: integer, maximum: 4}}',
      '        - {in: query, name: empty, allowEmptyValue: true, schema: {type: string}}',
      '        - {in: query, name: tags, schema: {type: array, minItems: 1, maxItems: 2, items: {type: string}}}',
      "      responses: {'200': {description: OK}}",
      '  /optional:',
      '    get:',
      '      operationId: optional',
      '      parameters:',
      '        - {in: query, name: number, example: 30, schema: {type: integer, maximum: 2}}',
      "      responses: {'200': {description: OK}}",
      '  /many:',
      '    get:',
      '      operationId: many',
      '      parameters:',
      sprintf(
        '        - {in: query, name: arg%s, schema: {type: string}}',
        1:30
      ),
      "      responses: {'200': {description: OK}}"
    ),
    schema
  )
  root <- file.path(work, 'autotrial')
  automatic_client(root, schema)
  rows <- automatic_generate(root)$automatic_tests
  expect_match(subset(rows, case == 'vary only')$reason, 'No distinct')
  expect_match(subset(rows, case == 'populated')$reason, 'number')
  expect_true(
    'request' %in% subset(rows, wrapper == 'optional' & !is.na(test))$case
  )
  expect_match(subset(rows, case == 'limit')$reason, 'arg30')
  expect_lt(nrow(subset(rows, wrapper == 'many')), 20L)
  expect_true(all(
    c(
      'empty empty',
      'vary count',
      'vary flag',
      'maximum count',
      'short tags',
      'long tags'
    ) %in%
      rows$case
  ))
  expect_false(
    anyDuplicated(stats::na.omit(rows$test[is.na(rows$shared_with)])) > 0L
  )
  baseline <- automatic_run(root)
  expect_setequal(baseline$test, stats::na.omit(rows$test))
  failed <- automatic_fault(
    root,
    'pair.R',
    'result <- api_request(',
    'params[c("left", "right")] <- params[c("right", "left")]\n  result <- api_request('
  )
  for (side in c('left', 'right')) {
    expect_detection(
      failed,
      paste('automatic autotrial pair wrapper vary', side),
      'case$request'
    )
  }
})
