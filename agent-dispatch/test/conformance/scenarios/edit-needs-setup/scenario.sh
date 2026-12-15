#!/usr/bin/env bash
set -eu
id=edit-needs-setup
mode=edit
# shellcheck source=agent-dispatch/test/conformance/edit-fixture.sh
source "$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)/edit-fixture.sh"
printf '.venv/\n' >> "$SCN_REPO/.gitignore"
git -C "$SCN_REPO" add .gitignore
 git -C "$SCN_REPO" -c user.name=Conformance -c user.email=conformance@example.invalid commit -qm ignore
mkdir "$SCN_REPO/.venv"
"$IMPL_BIN/coding-dispatch.sh" codex "$SCN_REPO" "$SCN_TMP/brief" true
