# shellcheck shell=bash
# All platform paths belong to this fixture, including getconf's real-path rows.
setup_codex_review_isolation() {
  local root=$1
  mkdir -p "$root/bin" "$root/review-cache" "$root/user-temp" "$root/temp"
  export PATH="$root/bin:$PATH"
  export TMPDIR="$root/temp"
  export DISPATCH_CODEX_REVIEW_CACHE_DIR="$root/review-cache"
  export DISPATCH_CODEX_USER_TEMP_DIR="$root/user-temp"
  printf '#!/usr/bin/env bash\necho Darwin\n' > "$root/bin/uname"
  printf '#!/usr/bin/env bash\ncase "$1" in DARWIN_USER_TEMP_DIR) echo "%s/user-temp" ;; DARWIN_USER_CACHE_DIR) echo "%s/review-cache" ;; *) exit 1 ;; esac\n' "$root" "$root" > "$root/bin/getconf"
  chmod +x "$root/bin/uname" "$root/bin/getconf"
}
