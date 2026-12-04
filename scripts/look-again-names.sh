#!/usr/bin/env bash
# look-again-names.sh: where the repository has the dep-review gate's
# second caller (.github/workflows/dep-review-look-again.yaml), check that
# every workflow it waits for exists and can finish on a Dependabot
# branch. The rules are in look-again-names.rb, which reads the files as
# YAML in the ruby tool image. A repository without that caller pulls no
# image. Run from the repository root.
set -euo pipefail

ci=${SADBOX_CI:-$RUNNER_TEMP/sadbox-ci}

# Tracked files only, and only directly in .github/workflows, where GitHub
# reads workflows from (`:(glob)` keeps `*` from crossing a `/`).
mapfile -d '' again < <(git ls-files -z -- ':(glob).github/workflows/dep-review-look-again.yaml' ':(glob).github/workflows/dep-review-look-again.yml')
if [ ${#again[@]} -eq 0 ]; then exit 0; fi
mapfile -d '' workflows < <(git ls-files -z -- ':(glob).github/workflows/*.yml' ':(glob).github/workflows/*.yaml')

docker run --rm -v "$PWD:/repo:ro" -v "$ci:/sadbox-ci:ro" -w /repo --entrypoint ruby \
  "$(bash "$ci/scripts/tool-image.sh" ruby)" /sadbox-ci/scripts/look-again-names.rb "${again[@]}" -- "${workflows[@]}"
