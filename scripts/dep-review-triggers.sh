#!/usr/bin/env bash
# dep-review-triggers.sh: the dep-review gate's two callers start on
# workflow_run, which zizmor's dangerous-triggers audit reports.
# configs/zizmor.yml exempts the first (any dep-review.yaml) from that
# audit, and the second (any dep-review-look-again.yaml) exempts itself
# with a comment on its workflow_run line. Either exemption covers every
# trigger of the file, so refuse pull_request_target in them here: it
# would run with the repository's secrets in the default branch's context.
# Run from the repository root.
set -euo pipefail

status=0
while IFS= read -r -d '' f; do
  if grep -nE '(^|[^A-Za-z0-9_-])pull_request_target([^A-Za-z0-9_-]|$)' "$f"; then
    echo "::error file=$f::pull_request_target is not allowed in the dep-review gate's caller"
    status=1
  fi
done < <(find . -path ./.git -prune -o -type f \( -name dep-review.yaml -o -name dep-review.yml \
  -o -name dep-review-look-again.yaml -o -name dep-review-look-again.yml \) -print0)
exit $status
