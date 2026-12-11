#!/bin/bash
# -*- coding: utf-8, tab-width: 2 -*-


function decide_overrides () {
  export LANG{,UAGE}=en_US.UTF-8  # make error messages search engine-friendly
  set -o errexit -o pipefail
  trap 'echo T: "Failed at $BASH_SOURCE line $LINENO: $BASH_COMMAND" >&2' ERR
  local PKG="$1"
  case "$PKG" in
    'This is here to keep git diff clean if nothing needs any override.' ) ;;

    tape ) echo 'glob=^15.0.3';; # github.com/tape-testing/tape/issues/620

  esac
}










decide_overrides "$@"; exit $?
