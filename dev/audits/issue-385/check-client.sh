#!/usr/bin/env bash
# Run on a benchmark or adoption directory. Leave all logs beside the client.
set -euo pipefail
cd "$1"
package=$2
test -d "$package/tests/testthat"
test -d deps
mkdir installed home
export HOME="$PWD/home"
export R_LIBS_USER="$PWD/deps" R_LIBS_SITE=NULL R_LIBS="$PWD/installed"
export R_ENVIRON_USER=/dev/null R_PROFILE_USER=/dev/null
export CI=true NOT_CRAN=true
export _R_CHECK_CRAN_INCOMING_=false _R_CHECK_CRAN_INCOMING_REMOTE_=false
export _R_CHECK_FUTURE_FILE_TIMESTAMPS_=false _R_CHECK_SYSTEM_CLOCK_=false
# No dependency downloads. R is already provisioned and HTTP tests use loopback.
export NO_PROXY=localhost,127.0.0.1 no_proxy=localhost,127.0.0.1
export http_proxy=http://127.0.0.1:9 https_proxy=http://127.0.0.1:9
export HTTP_PROXY="$http_proxy" HTTPS_PROXY="$https_proxy"
unset AQS_KEY AQS_EMAIL AQSUALLY_AQS_API_AUTH AQSUALLY_RECORD AQSTRIAL_AQS_API_AUTH AQSTRIAL_RECORD CATALOGUETRIAL_RECORD ADOPTTRIAL_RECORD
Rscript --vanilla -e 'stopifnot(!requireNamespace("specmill", quietly = TRUE))'
R CMD build --no-manual "$package" > build.log 2>&1
archives=("$package"_*.tar.gz)
test "${#archives[@]}" -eq 1
R CMD INSTALL --install-tests --library="$PWD/installed" "${archives[0]}" > install.log 2>&1
(
  cd "installed/$package/tests"
  time Rscript --vanilla testthat.R
) > installed.log 2>&1
R CMD check --no-manual "${archives[0]}" > check.log 2>&1
grep 'PASS ' installed.log
grep '^real' installed.log
grep 'PASS ' "$package.Rcheck/tests/testthat.Rout"
grep '^Status:' "$package.Rcheck/00check.log"
grep -q 'FAIL 0 .*WARN 0 .*SKIP 0 .*PASS [1-9]' installed.log
grep -q 'FAIL 0 .*WARN 0 .*SKIP 0 .*PASS [1-9]' "$package.Rcheck/tests/testthat.Rout"
grep -q '^Status: OK' "$package.Rcheck/00check.log"
