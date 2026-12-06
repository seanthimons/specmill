test_that('whole numbers go on the wire as digits, not scientific notation', {
  template <- system.file(
    'templates/request.R',
    package = 'specmill',
    mustWork = TRUE
  )
  code <- paste(readLines(template), collapse = '\n')
  code <- gsub('BASE_URL', deparse('http://127.0.0.1:1'), code, fixed = TRUE)
  code <- gsub(
    'DRY_RUN_ENV',
    deparse('WIRE_NUMBERS_DRY_RUN'),
    code,
    fixed = TRUE
  )
  runtime <- new.env(parent = baseenv())
  eval(parse(text = code), runtime)
  withr::local_options(wire_numbers.dry_run = TRUE)

  request <- runtime$api_request(
    'GET',
    '/items/{id}',
    path_params = list(id = 3e9),
    query = list(ids = c(1e5, 2.5)),
    body = NULL,
    parameter_serialization = list(
      ids = list(
        name = 'ids',
        location = 'query',
        style = 'form',
        explode = FALSE,
        schema = list(type = 'array', items = list(type = 'number'))
      )
    )
  )
  expect_match(request$url, '/items/3000000000?', fixed = TRUE)
  expect_match(request$url, 'ids=100000,2.5', fixed = TRUE)
  expect_no_match(request$url, 'e+', fixed = TRUE)
  expect_identical(
    runtime$api_request('GET', '/n/{id}', list(id = -0), NULL, NULL)$url,
    'http://127.0.0.1:1/n/0'
  )
  expect_match(
    runtime$api_request('GET', '/n/{id}', list(id = 2^60), NULL, NULL)$url,
    '/n/1152921504606846976',
    fixed = TRUE
  )
})
