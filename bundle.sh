#!/bin/bash
# -*- coding: utf-8, tab-width: 2 -*-


function bundle_cli_main () {
  export LANG{,UAGE}=en_US.UTF-8  # make error messages search engine-friendly
  set -o errexit -o pipefail
  trap 'echo T: "Failed at $BASH_SOURCE line $LINENO: $BASH_COMMAND" >&2' ERR
  local SELFPATH="$(readlink -m -- "$BASH_SOURCE"/..)"
  exec 7>>"${GITHUB_STEP_SUMMARY:-/tmp.stepsum.txt}"

  local TODO="$TODO"
  [ "$#:$1" == 1:--env-todo ] || TODO="$*"
  TODO="${TODO//$'\n'/ }"
  echo $'\n'"Original todo list: \`$TODO\`" >&7
  TODO+=' '
  local VAL=
  while [ -n "$TODO" ]; do
    VAL="${TODO%% *}"
    TODO="${TODO#* }"
    [ -z "$VAL" ] || bundle_one_package "$VAL"
  done
}


function bundle_one_package () {
  [ "$#" == 1 ] || return 4$(
    echo E: $FUNCNAME: 'Need exactly one argument: package_spec' >&2)
  local PKG="$1"
  [ -n "$PKG" ] || return 4$(echo E: $FUNCNAME: 'Empty package_spec' >&2)

  local FLAGS="$PKG#" # Adding a trailing # ensures next line matches, and it
  PKG="${PKG%%'#'*}"  # also will become the trailing space we need in FLAGS.
  FLAGS="${FLAGS#*'#'}"
  FLAGS=" ${FLAGS//'#'/ }" # Flags now guaranteed to have space on both sides.

  [[ "$FLAGS" != *' skip '* ]] || return 0 # All done! Glad we could help.

  local ORG=
  case "$PKG" in
    @/* ) echo E: 'Empty org name in package name!' >&2; return 4;;
    @*/* ) ORG="${PKG%%/*}"; ORG="${ORG#@}"; PKG="${PKG#*/}";;
  esac

  local VER=
  case "$PKG" in
    *@* ) VER="${PKG##*@}"; PKG="${PKG%@*}";;
  esac

  local KEY= VAL= BAD=
  for KEY in ORG PKG VER; do
    eval 'VAL="$'"$KEY"'"'
    BAD="${VAL//[0-9a-z_.-]/}"
    [ -z "$BAD" ] || return 4$(
      echo E: "Unsupported characters in input slot $KEY: $BAD" >&2)
    case "$VAL" in
      '' ) ;;
      [a-z0-9]* ) ;;
      * )
        echo E: "Input slot $KEY must start with a letter or digit!" >&2
        return 4;;
    esac
  done
  [ -n "$PKG" ] || return 4$(echo E: 'Package name is mandatory!' >&2)
  [ -n "$VER" ] || VER='latest'

  local OUT_DIR='tmp.bundled'
  mkdir --parents -- "$OUT_DIR"

  local SUB="$PKG"
  [ -z "$ORG" ] || SUB="@$ORG/$SUB"
  echo D: "Gonna bundle $SUB@$VER:"
  VAL='`æ`[`@µ`](https://www.npmjs.com/package/æ?activeTab=versions)'
  VAL="${VAL//'æ'/$SUB}"
  VAL="${VAL//'µ'/$VER}"
  echo $'\n#### 📦️ Bundle: '"$VAL" >&7
  bundle_configure_overrides

  local OVERALL_RV=0
  # Use ghciu with ci-log= for stuff where errors shall be in step summary.
  ghciu . ci-log=tmp.log.npm-install.log.txt \
    . npm install --save "$SUB@$VER" || OVERALL_RV=4

  # Use ghciu-vdo directly (without all the default ghciu CLI reporting)
  # for stuff that can be buried in the raw log.
  VDO_TEE_LOG=tmp.log.npm-ls-all.txt ghciu-vdo npm ls --all || OVERALL_RV=4
  npm ls --all --json >tmp.log.npm-ls-all.json  || OVERALL_RV=4
  ghciu . ci-log=tmp.log.npm-audit.log.txt \
    . npm audit --dry-run --audit-level=low || OVERALL_RV=4
  ghciu . ci-log=tmp.log.audit-ci.log.txt \
    . ghciu://util/nodejs/ci_audit.sh || OVERALL_RV=4
  git checkout HEAD -- package.json

  VER="$(jq --raw-output .version <"node_modules/$SUB/package.json")"
  case "$VER" in
    [0-9]*.[0-9]*.[0-9]* ) ;;
    * )
      echo E: "Failed to detect effective version of $SUB: Got '$VER'" >&2
      return 4;;
  esac

  local ARTIFACT_NAME="${SUB//'/'/.}@$VER"
  echo "ARTIFACT_NAME=$ARTIFACT_NAME" >>"$GITHUB_ENV"
  echo $'\n'"Artifact name will be \`$ARTIFACT_NAME\`" >&7
  echo >&7

  [ -z "$ORG" ] || mkdir --parents -- "$OUT_DIR/@$ORG"
  bundle_rm_trash node_modules/
  mv --no-target-directory -- {node_modules,"$OUT_DIR"}/"$SUB"
  [ -z "$ORG" ] || rmdir -- "node_modules/@$ORG" 2>/dev/null || true
  mv --target-directory="$OUT_DIR/$SUB" -- node_modules
  rmdir -- "$OUT_DIR/$SUB/node_modules" 2>/dev/null || true

  local ORIG= DEST="tmp.logs/$ARTIFACT_NAME"
  mkdir --parents -- "$DEST"
  for ORIG in tmp.log.*; do
    mv --no-target-directory -- "$ORIG" "$DEST/${ORIG#tmp.log.}"
  done

  # ( echo ; ./dirtreemd.sh "$OUT_DIR" "$SUB" ) >&7

  return "$OVERALL_RV"
}


function bundle_rm_trash () {
  local SUB="$1"
  [ -d "$SUB" ] || return 4$(echo E: $FUNCNAME: "Not a directory: $SUB" >&2)
  local ITEM= VAL=
  for ITEM in "$SUB"/{.,}*; do
    ! [ -L "$ITEM" ] || continue
    VAL="$(basename -- "$ITEM")"
    ! [ -d "$ITEM" ] || VAL+=/
    VAL="${VAL,,}"
    VAL="${VAL/%.yml/.yaml}"
    case "$VAL" in
      .git/ | \
      .github/ | \
      '' ) rm --recursive -- "$ITEM";;

      */ ) "$FUNCNAME" "$ITEM";;

      .package-lock.json | \
      funding.yaml | \
      package-lock.json | \
      '' ) rm -- "$ITEM";;
    esac
  done
  rmdir -- "$SUB" 2>/dev/null || true
}


function bundle_configure_overrides () {
  local OVR=()
  local VAL= # <- pre-define to preserve return value of real assignment
  VAL="$( "$SELFPATH"/decide_overrides.sh "$SUB" )"
  # Run grep in process substitution to ignore pipefail and errexit:
  readarray -t OVR < <( echo "$VAL" | grep -oPe '\S+' | sort -Vu )
  VAL="${OVR[*]}"
  [ -z "$VAL" ] || VAL='`'"$VAL"'`'
  VAL='Dependency version overrides required for `'"$SUB"'`: '"${VAL:-(none)}"
  echo D: "$VAL"; echo D: "$VAL" >&7
  set -- "${OVR[@]/#/overrides.}"
  [ "$#" -ge 1 ] || return 0

  set -- npm pkg set "$@"
  echo D: "Gonna adjust:$(printf -- ' ‹%s›' "$@")"
  "$@"

  VAL="$(npm pkg get overrides | tr -s '\n ' ' ')"
  VAL='The overrides field now says: `'"${VAL% }"'`'
  echo D: "$VAL"; echo D: "$VAL" >&7
}









bundle_cli_main "$@"; exit $?
