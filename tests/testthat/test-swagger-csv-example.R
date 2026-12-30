test_that('a serialized Swagger CSV example can supply validated string items', {
  file <- withr::local_tempfile(fileext = '.json')
  fixtures <- function(
    example = '00123,44201',
    format = 'csv',
    limit = 5L,
    ...,
    openapi = FALSE
  ) {
    schema <- list(
      type = 'array',
      items = list(type = 'string', minLength = 5L, maxLength = limit)
    )
    p <- list(name = 'param', 'in' = 'query', required = TRUE)
    doc <- list(info = list(title = 'CSV', version = '1'))
    if (openapi) {
      doc$openapi <- '3.0.3'
      p$schema <- schema
      p$example <- example
      p$explode <- FALSE
    } else {
      doc$swagger <- '2.0'
      p <- c(p, schema, list(collectionFormat = format, 'x-example' = example))
    }
    doc$paths <- list(
      '/data' = list(
        get = list(
          operationId = 'fetch',
          parameters = list(p),
          responses = list('200' = list(description = 'OK'))
        )
      )
    )
    jsonlite::write_json(doc, file, auto_unbox = TRUE)
    specmill::operation_fixtures(
      specmill::read_operations(file)$operations,
      ...
    )$fetch
  }
  inputs <- fixtures()
  expect_identical(inputs$param, c('00123', '44201'))
  expect_identical(unname(attr(inputs, 'input_sources')), 'parameter_example')
  expect_identical(fixtures(limit = 20L)$param, '00123,44201')
  expect_identical(fixtures('00123')$param, '00123')
  expect_identical(
    fixtures(overrides = list(fetch = list(param = '98765')))$param,
    '98765'
  )
  expect_error(fixtures('00123,'), 'Invalid string')
  expect_error(fixtures('00123,12'), 'Invalid string')
  expect_error(fixtures(format = 'multi'), 'Invalid string')
  expect_error(fixtures(openapi = TRUE), 'Invalid string')
  expect_error(
    fixtures(overrides = list(fetch = list(param = '00123,98765'))),
    'Invalid string'
  )
})
