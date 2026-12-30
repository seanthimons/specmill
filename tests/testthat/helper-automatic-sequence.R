automatic_sequence_client <- function(work) {
  schema <- file.path(work, 'sequence.yml')
  writeLines(
    c(
      "openapi: 3.0.3",
      "info: {title: Sequence, version: '1'}",
      'paths:',
      '  /pages:',
      '    get:',
      '      operationId: pages',
      '      parameters:',
      '        - {in: query, name: page, schema: {type: integer, minimum: 1}}',
      "      responses: {'200': {description: OK}}",
      '  /offset:',
      '    get:',
      '      operationId: offsets',
      '      parameters:',
      '        - {in: query, name: offset, schema: {type: integer}}',
      '        - {in: query, name: limit, schema: {type: integer}}',
      "      responses: {'200': {description: OK}}",
      '  /cursor:',
      '    get:',
      '      operationId: cursors',
      '      parameters:',
      '        - {in: query, name: token, schema: {type: string}}',
      "      responses: {'200': {description: OK}}",
      '  /items/{kind}:',
      '    get:',
      '      operationId: items',
      '      parameters:',
      '        - {in: path, name: kind, required: true, schema: {type: string}}',
      '        - {in: query, name: page, schema: {type: integer}}',
      "      responses: {'200': {description: OK}}",
      '  /bulk:',
      '    post:',
      '      operationId: bulk',
      '      requestBody:',
      '        required: true',
      '        content:',
      '          application/json:',
      '            schema: {type: array, items: {type: string}}',
      "      responses: {'200': {description: OK}}",
      '  /status:',
      '    get:',
      '      operationId: get_status',
      "      responses: {'200': {description: OK}}"
    ),
    schema
  )
  root <- file.path(work, 'autotrial')
  automatic_client(root, schema, companions = c('batching', 'pagination'))
  path <- file.path(root, 'apis/default.yml')
  lines <- readLines(path)
  lines[
    lines == 'defaults: {}'
  ] <- 'defaults: {pagination: {mode: page, parameter: page, start: 1}}'
  lines[lines == 'operations: {}'] <- paste(
    c(
      'operations:',
      '  GET /offset:',
      '    pagination: {mode: offset, parameter: offset, start: 0, page_size: 4, size_parameter: limit, metadata: false}',
      '  GET /cursor:',
      '    pagination: {mode: cursor, parameter: token, start: ~, next_cursor: after_page}',
      '  GET /items/{kind}:',
      '    batch: {fan_out: kind, on_error: drop}',
      '  POST /bulk:',
      '    batch: {max_items: 2, split: true, on_error: drop}'
    ),
    collapse = '\n'
  )
  writeLines(lines, path)
  writeLines(
    "after_page <- function(page) stop('unreviewed cursor callback ran')",
    file.path(root, 'R/cursor.R')
  )
  root
}
