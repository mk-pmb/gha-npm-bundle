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
  local HAD_MINOR_ERRORS=
  local VAL=
  while [ -n "$TODO" ]; do
    VAL="${TODO%% *}"
    TODO="${TODO#* }"
    [ -z "$VAL" ] || bundle_one_package "$VAL"
  done

  [ -n "$HAD_MINOR_ERRORS" ] || return 0
  ( echo
    echo '&nbsp;'
    echo
    echo "## ⚠️ Task completed with minor errors, see above."
    echo
    echo '&nbsp;'
    echo
  ) >&7
  return 2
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

  local NM='node_modules' KEY= VAL= BAD=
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

  bundle_one_package__maybe_audit_fix || OVERALL_RV=4

  npm ls --all --json >tmp.log.npm-ls-all.json  || OVERALL_RV=4
  ghciu . ci-log=tmp.log.npm-audit-verify.log.txt \
    . npm audit --dry-run --audit-level=low || OVERALL_RV=4
  ghciu . ci-log=tmp.log.audit-ci.log.txt \
    . ghciu://util/nodejs/ci_audit.sh || OVERALL_RV=4

  bundle_one_package__cleanup_after_npm

  VER="$(jq --raw-output .version <"$NM/$SUB/package.json")"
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
  bundle_rm_trash "$NM/"

  # Move main package into OUT_DIR.
  # If we had multiple variants, add a counter to the destination path.
  KEY="$OUT_DIR/$SUB"
  VAL=2 # suffix counter will only take effect starting with 2nd package.
  local ORIG="$NM/$SUB" DEST="$KEY"
  while [ -d "$DEST" ]; do
    printf -v DEST -- '%s#%04u' "$KEY" "$VAL"
    (( VAL += 1 ))
  done
  mv --no-target-directory -- "$ORIG" "$DEST"

  # Move dependencies into the main package.
  [ -z "$ORG" ] || rmdir -- "$NM/@$ORG" 2>/dev/null || true

  # If the main package already has its own node_modules subdir,
  # a direct move will fail. So instead we try to move each dep,
  # if there are any.
  bundle_one_package__mv_paths "$DEST" "$NM"/{@[a-z]*/,}

  # Now move the logs.
  DEST="tmp.logs/$ARTIFACT_NAME"
  mkdir --parents -- "$DEST"
  for ORIG in tmp.log.*; do
    mv --no-target-directory -- "$ORIG" "$DEST/${ORIG#tmp.log.}"
  done

  # ( echo ; ./dirtreemd.sh "$OUT_DIR" "$SUB" ) >&7

  return "$OVERALL_RV"
}


function bundle_one_package__maybe_audit_fix () {
  local PL='--package-lock'
  local OPT="$PL=true" # without, audit fix will ignore whether lock exists!
  case "$FLAGS" in
    *' audit-force '* ) OPT+=' --force';;
    *' audit-fix '* ) ;;
    * ) return 0;;
  esac

  # Create lock to avoid "npm error fix cannot be used without a package-lock":
  ghciu npm install $PL-only .

  ghciu . ci-log=tmp.log.npm-audit-fix.log.txt . npm audit fix $OPT ||
    true # At least we tried. Let the default guards do the complaining.
}


function bundle_one_package__cleanup_after_npm () {
  # Clean up what npm may have changed, so the next bundle (if multiple
  # in todo) will start at known-good state.

  git checkout HEAD -- package.json || return 4$(
    echo E: 'Failed to revert package.json!' >&2)
  >>package-lock.json && rm -- package-lock.json || return 4$(
    echo E: 'Failed to clean up our package-lock.json!' >&2)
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


function bundle_one_package__mv_paths () {
  local DEST_BASE="${1%/}"; shift
  local SRC_DIR= SRC_SUB= DEST_DIR=
  while [ "$#" -ge 1 ]; do
    SRC_DIR="${1%/}"; shift
    [ -d "$SRC_DIR" ] || continue
    for SRC_SUB in "$SRC_DIR"/{.,}[a-z]*/; do
      SRC_SUB="${SRC_SUB%/}"
      [ -d "$SRC_SUB" ] || continue
      DEST_DIR="$DEST_BASE/$SRC_SUB"
      DEST_DIR="${DEST_DIR%/*}"
      mkdir --parents -- "$DEST_DIR"
      if [ -d "$DEST_DIR/${SRC_SUB##*/}" ]; then
        echo W: $FUNCNAME: >&2 \
          "Cannot move $SRC_SUB -> $DEST_DIR/: Target exists!"
        continue
      fi
      mv --no-clobber --target-directory="$DEST_DIR" -- "$SRC_SUB"
      [ -d "$SRC_SUB" ] || continue
      echo E: "Failed to move $SRC_SUB -> $DEST_DIR/" >&2
      return 4
    done
    [ -d "$SRC_DIR" ] || continue
    rmdir -- "$SRC_DIR" && continue || true
    echo "⚠️ Failed to move! \`$SRC_DIR\` → \`$DEST_DIR\`" >&7
    HAD_MINOR_ERRORS=+
    DEST_DIR="${SRC_DIR//'/'/.}"
    DEST_DIR="$DEST_BASE/__mv_fails__.$DEST_DIR.$RANDOM"
    mv --verbose --no-target-directory -- "$SRC_DIR" "$DEST_DIR"
  done
}









bundle_cli_main "$@"; exit $?
