# Keep roxygen and literal spellings when checking generated snippets across
# line wraps. An opening parenthesis can be followed by a line break.
wrapper_text <- function(root, name) {
  path <- file.path(root, 'R', paste0(name, '.R'))
  lines <- trimws(readLines(path))
  paste0(lines, ifelse(endsWith(lines, '('), '', ' '), collapse = '')
}
