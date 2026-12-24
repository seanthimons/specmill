# MeSH query declarations from specmill-schemas af23ee7, captures/nlm/mesh.swagger.json.
# Responses and server details are deliberately local test metadata.
parameter_client <- function(
  root,
  schema = test_path('fixtures', 'parameters', 'mesh.swagger.json'),
  package = 'mesh',
  companions = character()
) {
  specmill::initialize_client(
    root,
    schema,
    package = package,
    companions = companions,
    title = 'Parameter review',
    author = list(
      given = 'Test',
      family = 'Maintainer',
      email = 'test@example.org'
    ),
    license = 'MIT + file LICENSE'
  )
}

parameter_hashes <- function(root) {
  tools::md5sum(list.files(
    root,
    all.files = TRUE,
    recursive = TRUE,
    full.names = TRUE
  ))
}
