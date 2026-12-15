#!/usr/bin/env bash
set -eu
id=edit-subdir
mode=edit
# shellcheck source=agent-dispatch/test/conformance/edit-fixture.sh
source "$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)/edit-fixture.sh"
mkdir "$SCN_REPO/pkg"
printf 'base\n' > "$SCN_REPO/pkg/tracked.txt"
git -C "$SCN_REPO" add pkg
 git -C "$SCN_REPO" -c user.name=Conformance -c user.email=conformance@example.invalid commit -qm package
"$IMPL_BIN/coding-dispatch.sh" codex "$SCN_REPO/pkg" "$SCN_TMP/brief" 'test "${PWD##*/}" = pkg'
