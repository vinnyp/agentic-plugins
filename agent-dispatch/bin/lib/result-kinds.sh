#!/usr/bin/env bash
# Shared result-kind exit codes. Unknown kinds produce no output and fail.
result_kind_code() {
  case "$1" in
    ok) echo 0 ;;
    build-failed) echo 1 ;;
    error) echo 2 ;;
    unavailable) echo 6 ;;
    refused) echo 9 ;;
    unfinished) echo 10 ;;
    hung) echo 11 ;;
    build-unverified) echo 12 ;;
    rejected) echo 13 ;;
    interrupted) echo 143 ;;
    *) return 1 ;;
  esac
}
