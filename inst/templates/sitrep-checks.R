# Client-owned, never regenerated. Keep this private function and its checks
# offline. Use non-sensitive, unique names. Return a list of functions taking
# no arguments. Each returns one field as in these examples.
.sitrep_checks <- function() {
  base::list(
    # database = function() list(file = database_path()),
    # token = function() list(env = 'EXTRA_TOKEN'),
    # configured = function() list(flag = isTRUE(getOption('myclient.ready')))
  )
}
