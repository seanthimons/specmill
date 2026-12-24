lookup_default <- function(value = 25L) {
  rule <- lookup_rule()
  rule$description <- NULL
  rule['default'] <- list(value)
  rule
}

lookup_limits <- function(report) {
  subset(report$uses, name == 'limit' & service == 'lookup')
}

query_defaults <- function(report) {
  subset(report$parameter_rules, field == 'default' & !is.na(use_id))
}
