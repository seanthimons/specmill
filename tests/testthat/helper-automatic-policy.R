automatic_policy_client <- function(work) {
  schema <- file.path(work, 'policy.yml')
  writeLines(
    c(
      'openapi: 3.0.3',
      "info: {title: Policy, version: '1'}",
      'components:',
      '  securitySchemes:',
      '    header: {type: apiKey, in: header, name: X-Unit-Key}',
      '    bearer: {type: http, scheme: bearer}',
      '    query: {type: apiKey, in: query, name: code}',
      '    cookie: {type: apiKey, in: cookie, name: session}',
      'security: [{header: []}]',
      'paths:',
      '  /items:',
      '    get:',
      '      operationId: get_items',
      '      parameters: [{in: query, name: q, schema: {type: string}}]',
      "      responses: {'200': {description: OK}}",
      '  /more:',
      '    get:',
      '      operationId: get_more',
      '      parameters: [{in: query, name: q, schema: {type: string}}]',
      "      responses: {'200': {description: OK}}",
      '  /public:',
      '    get:',
      '      operationId: public_status',
      '      security: []',
      '      parameters: [{in: header, name: X-Token, example: example-to-omit, schema: {type: string}}]',
      "      responses: {'200': {description: OK}}",
      '  /write:',
      '    post:',
      '      operationId: write_once',
      '      security: [{bearer: []}, {header: []}]',
      "      responses: {'200': {description: OK}}",
      '  /again:',
      '    post:',
      '      operationId: write_again',
      '      security: [{query: [], cookie: []}]',
      '      requestBody:',
      '        required: true',
      '        content:',
      '          application/json:',
      '            schema: {type: object, properties: {password: {type: string, example: example-to-omit}}}',
      "      responses: {'200': {description: OK}}"
    ),
    schema
  )
  root <- file.path(work, 'autotrial')
  automatic_client(root, schema, companions = 'cache')
  path <- file.path(root, 'apis/default.yml')
  lines <- readLines(path)
  lines[
    lines == 'defaults: {}'
  ] <- 'defaults: {request_controls: {max_retries: 1}, response_cache: {store: disk}}'
  lines[lines == 'operations: {}'] <- paste(
    c(
      'operations:',
      '  GET /public:',
      '    response_cache: ~',
      '    request_controls: {max_retries: 0}',
      '  POST /again:',
      '    request_controls: {retry_writes: true}'
    ),
    collapse = '\n'
  )
  writeLines(lines, path)
  root
}
