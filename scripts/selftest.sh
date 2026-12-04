#!/usr/bin/env bash
# selftest.sh: the scripts' failure paths, which CI's fixtures (clean by
# design) never reach. Run from the repository root, with Go on PATH, and
# a running docker for look-again-names.sh, which reads YAML in the ruby
# tool image.
set -euo pipefail

root=$PWD
tmp=$(mktemp -d)
fail() {
  echo "::error::selftest: $*"
  exit 1
}

# Every tool stage resolves to a tag@sha256 reference.
for t in actionlint zizmor shellcheck hadolint ruff osv-scanner uv node tofu tflint ruby; do
  ref=$(bash scripts/tool-image.sh "$t")
  [[ $ref == *:*@sha256:* ]] || fail "tools/Dockerfile: $t is not tag@sha256: $ref"
done
if bash scripts/tool-image.sh nonesuch 2>/dev/null; then fail "tool-image.sh found a stage that doesn't exist"; fi

# .github/dependabot.yml's Docker entry, to the letter: no group
# (STANDARDS.md, Dependabot) and a limit that covers every pinned image in
# its two directories, or Dependabot holds back the ones over it.
#
# A tripwire for the edits that would undo that here (the group comes
# back, a directory or an image is added and the limit is not raised), not
# a reading of the file as Dependabot reads it: there is no YAML parser to
# read it with. It knows the one entry this repository has, in block
# style, and fails on any other, so the entry and this change together.
want='  - package-ecosystem: "docker"
    directories:
      - "/tools"
      - "/testdata/gosvc"
    schedule:
      interval: "daily"
    cooldown:
      default-days: 3
    open-pull-requests-limit: 13'
got=$(awk '/^  - package-ecosystem:/ { on = ($3 == "\"docker\"") } on && NF && $1 !~ /^#/' .github/dependabot.yml)
[ "$got" = "$want" ] || fail "dependabot.yml: the docker entry is not the one selftest.sh knows (no group, /tools and /testdata/gosvc, a limit of 13)"
# No second entry for docker: the key first in its entry or not, the key
# or the value quoted or not.
entries=$(grep -cE "^[[:space:]]*(-[[:space:]]*)?[\"']?package-ecosystem[\"']?[[:space:]]*:[[:space:]]*[\"']?docker[\"']?[[:space:]]*(#.*)?\$" .github/dependabot.yml || true)
[ "$entries" -eq 1 ] || fail "dependabot.yml has $entries docker entries, not one"
# What Dependabot reads images from, in those two directories themselves:
# each has its Dockerfile and no other manifest.
for d in tools testdata/gosvc; do
  manifests=$(git ls-files "$d" | grep -vE "^$d/.*/" | grep -iE '(dockerfile|containerfile|\.ya?ml$)' || true)
  [ "$manifests" = "$d/Dockerfile" ] || fail "$d has more than its one Dockerfile for Dependabot to read: count the images it finds there"
done
# Every stage that names an image by digest counts, with or without
# --platform; an image named twice counts twice, which errs towards a
# limit that is too high.
images=$(cat tools/Dockerfile testdata/gosvc/Dockerfile | grep -ciE '^[[:space:]]*FROM[[:space:]].*@sha256:')
[ "$images" -ge 1 ] && [ "$images" -le 13 ] || fail "dependabot.yml: open-pull-requests-limit 13 does not cover the $images pinned Docker images"

# gofmt: an unformatted file fails; vendor/, testdata/ and dot directories
# are left alone.
mkdir -p "$tmp/mod/vendor/x" "$tmp/mod/testdata" "$tmp/mod/.hidden"
printf 'module m\n\ngo 1.26.0\n' >"$tmp/mod/go.mod"
printf 'package m\n' >"$tmp/mod/m.go"
for d in vendor/x testdata .hidden; do printf 'package  x\n' >"$tmp/mod/$d/x.go"; done
(cd "$tmp/mod" && SADBOX_CI_BIN=/nonexistent bash "$root/scripts/go-check.sh" fmt) || fail "gofmt flagged vendor/, testdata/ or a dot directory"
printf 'package  m\n' >"$tmp/mod/m.go"
if (cd "$tmp/mod" && SADBOX_CI_BIN=/nonexistent bash "$root/scripts/go-check.sh" fmt); then fail "gofmt passed an unformatted file"; fi

# go-modules.sh fails when any module does, after running them all.
printf 'package m\n' >"$tmp/mod/m.go"
mkdir -p "$tmp/bad"
printf 'module b\n\ngo 1.26.0\n' >"$tmp/bad/go.mod"
printf 'package b\n\nfunc f() { var x int }\n' >"$tmp/bad/b.go"
if (cd "$tmp" && SADBOX_CI=$root RUNNER_TEMP=$tmp MODULES="bad mod" bash "$root/scripts/go-modules.sh" vet >"$tmp/out" 2>&1); then
  fail "go-modules.sh passed a module that doesn't vet"
fi
grep -q 'vet failed in: bad$' "$tmp/out" || { cat "$tmp/out"; fail "go-modules.sh didn't name the failing module"; }

# golangci-config.sh: the input, then the module's own file, then ours.
mkdir -p "$tmp/cfg/m"
(
  cd "$tmp/cfg"
  [ "$(SADBOX_CI=/ci bash "$root/scripts/golangci-config.sh" m)" = /ci/configs/golangci.yml ] || fail "golangci-config.sh: default"
  touch m/.golangci.toml
  [ "$(SADBOX_CI=/ci bash "$root/scripts/golangci-config.sh" m)" = "$(realpath m/.golangci.toml)" ] || fail "golangci-config.sh: the module's file"
  touch other.yml
  [ "$(GOLANGCI_CONFIG_INPUT=other.yml SADBOX_CI=/ci bash "$root/scripts/golangci-config.sh" m)" = "$(realpath other.yml)" ] || fail "golangci-config.sh: the input"
  if GOLANGCI_CONFIG_INPUT=missing.yml SADBOX_CI=/ci bash "$root/scripts/golangci-config.sh" m 2>/dev/null; then fail "golangci-config.sh: a missing input file"; fi
)

# detect.sh: an unknown linter in skip is an error; skipped linters don't run.
if SKIP=nonesuch bash scripts/detect.sh >/dev/null 2>&1; then fail "detect.sh accepted an unknown linter"; fi
out=$(SKIP="zizmor, npm" bash scripts/detect.sh)
grep -qx 'zizmor=false' <<<"$out" || fail "detect.sh ran a skipped linter"
grep -qx 'npm=false' <<<"$out" || fail "detect.sh ran a skipped linter"
grep -qx 'shellcheck=true' <<<"$out" || fail "detect.sh missed this repository's shell scripts"
if git ls-files --error-unmatch .github/workflows/actions.lock >/dev/null 2>&1; then want=true; else want=false; fi
grep -qx "actions-lock=$want" <<<"$out" || fail "detect.sh got actions-lock wrong (want $want)"

# files.sh: shebang detection, $EXCLUDE, and Dockerfiles but not their
# .dockerignore files; OpenTofu directories, each once, and roots (by
# their lockfile).
git init -q "$tmp/repo"
(
  cd "$tmp/repo"
  printf '#!/usr/bin/env bash\n' >tool
  printf '#!/bin/sh\n' >run.sh
  printf '#!/usr/bin/env python3\n' >py
  printf '#!/bin/zsh\n' >z
  printf 'FROM x\n' >Dockerfile.dev
  printf 'FROM x\n' >app.Dockerfile
  printf '*\n' >Dockerfile.dockerignore
  printf '*\n' >app.Dockerfile.dockerignore
  mkdir -p infra/a infra/mod
  printf "x\n" >infra/a/main.tf
  printf "x\n" >infra/a/vars.tf
  printf "x\n" >infra/a/.terraform.lock.hcl
  printf "x\n" >infra/mod/m.tofu
  printf "x\n" >top.tf
  git add .
  [ "$(bash "$root/scripts/files.sh" shell | tr '\0' ' ')" = "run.sh tool " ] || fail "files.sh shell: $(bash "$root/scripts/files.sh" shell | tr '\0' ' ')"
  [ "$(EXCLUDE='^tool$' bash "$root/scripts/files.sh" shell | tr '\0' ' ')" = "run.sh " ] || fail "files.sh: EXCLUDE"
  [ "$(bash "$root/scripts/files.sh" dockerfile | tr '\0' ' ')" = "Dockerfile.dev app.Dockerfile " ] || fail "files.sh dockerfile: $(bash "$root/scripts/files.sh" dockerfile | tr '\0' ' ')"
  [ "$(bash "$root/scripts/files.sh" tofu | tr "\0" " ")" = ". infra/a infra/mod " ] || fail "files.sh tofu: $(bash "$root/scripts/files.sh" tofu | tr "\0" " ")"
  [ "$(bash "$root/scripts/files.sh" tofuroot | tr "\0" " ")" = "infra/a " ] || fail "files.sh tofuroot: $(bash "$root/scripts/files.sh" tofuroot | tr "\0" " ")"
)

# binaries.sh: text passes; a binary file fails until .gitattributes
# declares it, and then fails again over the size allowed; every offender
# is named. detect.sh always runs it.
grep -qx 'binaries=true' <<<"$out" || fail "detect.sh left the binaries check out"
git init -q "$tmp/bin"
(
  cd "$tmp/bin"
  mkdir -p img build
  printf 'text\n' >notes.txt
  : >empty
  git add .
  bash "$root/scripts/binaries.sh" >/dev/null || fail "binaries.sh failed a repository of text"
  printf 'GIF89a\0\0\1' >img/a.gif
  printf '\177ELF\0\0\0' >build/tool
  git add .
  if got=$(bash "$root/scripts/binaries.sh"); then fail "binaries.sh passed undeclared binary files"; fi
  grep -q 'file=img/a.gif::' <<<"$got" || fail "binaries.sh didn't name img/a.gif: $got"
  grep -q 'file=build/tool::' <<<"$got" || fail "binaries.sh didn't name build/tool: $got"
  if grep -q 'notes.txt\|empty' <<<"$got"; then fail "binaries.sh named a text file: $got"; fi
  printf 'img/*.gif binary\n' >.gitattributes
  git add .
  if got=$(bash "$root/scripts/binaries.sh"); then fail "binaries.sh passed build/tool, which nothing declares"; fi
  if grep -q 'file=img/a.gif::' <<<"$got"; then fail "binaries.sh failed a declared file: $got"; fi
  git rm -q --cached build/tool
  bash "$root/scripts/binaries.sh" >/dev/null || fail "binaries.sh failed with every binary declared"
  if BINARY_MAX_BYTES=8 bash "$root/scripts/binaries.sh" >/dev/null; then fail "binaries.sh passed a declared file over the size allowed"; fi
  if BINARY_MAX_BYTES=5MB bash "$root/scripts/binaries.sh" >/dev/null 2>&1; then fail "binaries.sh took a size that isn't a number"; fi
  # A path that reads as a revision (":0:small" is stage 0 of small): its
  # own size counts, not small's.
  printf 'x\n' >small
  printf 'GIF89a\0\0\1 and more' >'0:small'
  printf 'img/*.gif binary\n0:small binary\n' >.gitattributes
  git add .
  if got=$(BINARY_MAX_BYTES=10 bash "$root/scripts/binaries.sh"); then fail "binaries.sh sized 0:small as another file: $got"; fi
  grep -q 'file=0:small::' <<<"$got" || fail "binaries.sh didn't name 0:small: $got"
  git rm -q --cached small '0:small'
  # -text alone (no end-of-line conversion) is not a declaration.
  printf 'img/*.gif -text\n' >.gitattributes
  git add .
  if bash "$root/scripts/binaries.sh" >/dev/null; then fail "binaries.sh took -text for a declaration"; fi
)

# dep-review-triggers.sh: the gate's callers may use workflow_run, never
# pull_request_target (zizmor's exemption for the file would hide it).
mkdir -p "$tmp/dr/.github/workflows"
(
  cd "$tmp/dr"
  printf 'on:\n  workflow_run:\n    workflows: [dep-review-trigger]\n  schedule:\n    - cron: "17 * * * *"\n' >.github/workflows/dep-review.yaml
  bash "$root/scripts/dep-review-triggers.sh" >/dev/null || fail "dep-review-triggers.sh refused a workflow_run caller"
  printf 'on:\n  workflow_run:\n    workflows: [dep-review-trigger]\n  pull_request_target:\n' >.github/workflows/dep-review.yaml
  if bash "$root/scripts/dep-review-triggers.sh" >/dev/null; then fail "dep-review-triggers.sh passed pull_request_target"; fi
  printf 'on: [workflow_run, pull_request_target]\n' >.github/workflows/dep-review.yml
  printf 'on:\n  workflow_run:\n' >.github/workflows/dep-review.yaml
  if bash "$root/scripts/dep-review-triggers.sh" >/dev/null; then fail "dep-review-triggers.sh passed pull_request_target in dep-review.yml"; fi
  rm .github/workflows/dep-review.yml
  # The gate's second caller: the comment that exempts its workflow_run
  # from zizmor hides pull_request_target from that audit as well.
  printf 'on:\n  workflow_run: # zizmor: ignore[dangerous-triggers]\n    workflows: [ci]\n  push:\n    branches: [main]\n' >.github/workflows/dep-review-look-again.yaml
  bash "$root/scripts/dep-review-triggers.sh" >/dev/null || fail "dep-review-triggers.sh refused a look-again caller"
  printf 'on:\n  workflow_run: # zizmor: ignore[dangerous-triggers]\n    workflows: [ci]\n  pull_request_target:\n' >.github/workflows/dep-review-look-again.yaml
  if bash "$root/scripts/dep-review-triggers.sh" >/dev/null; then fail "dep-review-triggers.sh passed pull_request_target in the look-again caller"; fi
)

# report-publish/report.sh, against a local listener that records what it
# was sent (testdata/report-publish/listen.py), with stand-ins for gh (a
# commit's place in history) and docker (an image's revision label): one
# line per image, the credentials as basic auth; a refused report or a bad
# input fails, and never names the endpoint (a public repository's log).
command -v python3 >/dev/null || fail "selftest needs python3 (report-publish's listener)"
command -v jq >/dev/null || fail "selftest needs jq (report-publish)"
mkdir -p "$tmp/rp/bin"
a=$(printf 'a%.0s' $(seq 40)) b=$(printf 'b%.0s' $(seq 40)) head=0123456789abcdef0123456789abcdef01234567
cat >"$tmp/rp/bin/gh" <<SH
#!/usr/bin/env bash
# gh api graphql ... -f o=<owner> -f n=<repo> -f oid=<sha>: the commit's totalCount.
[[ " \$* " == *" o=sadbox "* && " \$* " == *" n=ci "* ]] || exit 1
case " \$* " in
*" oid=$head "*) echo 192 ;;
*" oid=$a "*) echo 584 ;;
*" oid=$b "*) echo 585 ;;
*) ;; # not a commit here: nothing
esac
SH
cat >"$tmp/rp/bin/docker" <<SH
#!/usr/bin/env bash
# docker buildx imagetools inspect <ref>:latest --format '{{json .Image}}'
index() { printf '{"linux/amd64":{"config":{"Labels":{"org.opencontainers.image.revision":"%s"}}},"linux/arm64":{"config":{"Labels":{"org.opencontainers.image.revision":"%s"}}}}\n' "\$1" "\$2"; }
case "\$4" in
ghcr.io/x/sprobot:latest) index $a $a ;;
ghcr.io/x/threadbot:latest) index $b $b ;;
ghcr.io/x/mixed:latest) index $a $b ;;
ghcr.io/x/elsewhere:latest) index ${a//a/c} ${a//a/c} ;;
ghcr.io/x/nolabel:latest) echo '{"linux/amd64":{"config":{"Labels":{}}}}' ;;
*) exit 1 ;;
esac
SH
chmod +x "$tmp/rp/bin/gh" "$tmp/rp/bin/docker"
listen() { # listen <status>: sets $port and $listener
  rm -f "$tmp/rp/got" "$tmp/rp/port"
  python3 "$root/testdata/report-publish/listen.py" "$tmp/rp/got" "$1" >"$tmp/rp/port" &
  listener=$!
  for _ in $(seq 50); do
    if [ -s "$tmp/rp/port" ]; then break; fi
    sleep 0.1
  done
  port=$(cat "$tmp/rp/port")
  [ -n "$port" ] || fail "report-publish: the listener didn't start"
}
report() {
  env -i PATH="$tmp/rp/bin:$PATH" GITHUB_SHA=$head GITHUB_REPOSITORY=sadbox/ci GH_TOKEN=x "$@" bash "$root/report-publish/report.sh"
}

# The images a run just published, at its own commit.
listen 204
report REPORT_NAMES="sprobot stickybot" REPORT_URL="http://127.0.0.1:$port/api/v1/push/influx/write" REPORT_AUTH='12345:glc_to"k\en=' >"$tmp/rp/out" 2>&1 ||
  { cat "$tmp/rp/out"; fail "report-publish: an accepted report failed"; }
kill "$listener"
{
  IFS= read -r path && IFS= read -r auth && IFS= read -r ctype && IFS= read -r one && IFS= read -r two
} <"$tmp/rp/got" || fail "report-publish: the listener got $(cat "$tmp/rp/got")"
[ "$path" = /api/v1/push/influx/write ] || fail "report-publish: path $path"
[ "$auth" = '12345:glc_to"k\en=' ] || fail "report-publish: basic auth was $auth"
[ "$ctype" = text/plain ] || fail "report-publish: content type $ctype"
[[ $one =~ ^sadbox_image_published,name=sprobot,version=0123456\ timestamp_seconds=[0-9]{10},commits=192$ ]] || fail "report-publish: first line: $one"
[[ $two =~ ^sadbox_image_published,name=stickybot,version=0123456\ timestamp_seconds=[0-9]{10},commits=192$ ]] || fail "report-publish: second line: $two"
grep -qx 'reported sprobot at 0123456 (commit 192)' "$tmp/rp/out" || fail "report-publish: said $(cat "$tmp/rp/out")"

# What :latest is now (the scheduled run): each image's own revision.
listen 204
report REPORT_LATEST_OF="ghcr.io/x/sprobot ghcr.io/x/threadbot" REPORT_URL="http://127.0.0.1:$port/w" REPORT_AUTH=1:t >"$tmp/rp/out" 2>&1 ||
  { cat "$tmp/rp/out"; fail "report-publish: latest-of failed"; }
kill "$listener"
grep -Eqx 'sadbox_image_published,name=sprobot,version=aaaaaaa timestamp_seconds=[0-9]{10},commits=584' "$tmp/rp/got" || fail "report-publish: latest-of sent $(cat "$tmp/rp/got")"
grep -Eqx 'sadbox_image_published,name=threadbot,version=bbbbbbb timestamp_seconds=[0-9]{10},commits=585' "$tmp/rp/got" || fail "report-publish: latest-of sent $(cat "$tmp/rp/got")"

listen 401
if report REPORT_NAMES=sprobot REPORT_URL="http://127.0.0.1:$port/secret-path" REPORT_AUTH=12345:wrong >"$tmp/rp/out" 2>&1; then
  fail "report-publish: a refused report passed"
fi
kill "$listener"
grep -q 'HTTP 401' "$tmp/rp/out" || fail "report-publish: a refused report didn't give the status: $(cat "$tmp/rp/out")"
if grep -q -e 127.0.0.1 -e secret-path -e wrong "$tmp/rp/out"; then fail "report-publish: a failure named the endpoint or the credentials"; fi

# Nothing is sent for a bad name, version or image, a commit or a label
# that can't be found, both modes at once, neither, or without the secrets.
listen 204
for bad in 'REPORT_NAMES=Sprobot' 'REPORT_NAMES=a,b=c' 'REPORT_NAMES=' 'REPORT_VERSION=0123456789' 'REPORT_VERSION=main' \
  'REPORT_AUTH=' 'REPORT_URL=' "GITHUB_SHA=$b$b" "GITHUB_SHA=${a//a/d}" 'REPORT_LATEST_OF=ghcr.io/x/sprobot' \
  'REPORT_NAMES= REPORT_LATEST_OF=ghcr.io/x/mixed' 'REPORT_NAMES= REPORT_LATEST_OF=ghcr.io/x/nolabel' \
  'REPORT_NAMES= REPORT_LATEST_OF=ghcr.io/x/missing' 'REPORT_NAMES= REPORT_LATEST_OF=ghcr.io/x/elsewhere' \
  'REPORT_NAMES= REPORT_LATEST_OF=sprobot' 'REPORT_NAMES= REPORT_LATEST_OF=ghcr.io/x/Sprobot:latest'; do
  read -r -a override <<<"$bad"
  args=(REPORT_NAMES=sprobot REPORT_URL="http://127.0.0.1:$port/" REPORT_AUTH=1:t "${override[@]}")
  if report "${args[@]}" >"$tmp/rp/out" 2>&1; then fail "report-publish accepted $bad"; fi
  [ ! -e "$tmp/rp/got" ] || fail "report-publish sent a report for $bad"
done
kill "$listener"

# newer-than-latest/newer.sh, with stand-ins for docker (what :latest was
# built from) and gh (how that commit stands to this one): false only when
# :latest is ahead; true when there is nothing to move back from; a
# registry or an API that doesn't answer fails rather than guess.
mkdir -p "$tmp/nl/bin"
rev() { printf "$1%.0s" $(seq 40); }
cat >"$tmp/nl/bin/docker" <<SH
#!/usr/bin/env bash
index() { printf '{"linux/amd64":{"config":{"Labels":{"org.opencontainers.image.revision":"%s"}}},"linux/arm64":{"config":{"Labels":{"org.opencontainers.image.revision":"%s"}}}}\n' "\$1" "\$1"; }
case "\$4" in
ghcr.io/x/older:latest) index $(rev a) ;;
ghcr.io/x/later:latest) index $(rev b) ;;
ghcr.io/x/same:latest) index $head ;;
ghcr.io/x/elsewhere:latest) index $(rev c) ;;
ghcr.io/x/apidown:latest) index $(rev d) ;;
ghcr.io/x/branchy:latest) index $(rev e) ;;
ghcr.io/x/nolabel:latest) echo '{"linux/amd64":{"config":{"Labels":{}}}}' ;;
ghcr.io/x/missing:latest) echo "ERROR: ghcr.io/x/missing:latest: not found" >&2 && exit 1 ;;
*) echo "ERROR: connection refused" >&2 && exit 1 ;;
esac
SH
cat >"$tmp/nl/bin/gh" <<SH
#!/usr/bin/env bash
# gh api repos/<repo>/compare/<base>...<head> --jq .status
case "\$2" in
repos/sadbox/ci/compare/$(rev a)...$head) echo ahead ;;
repos/sadbox/ci/compare/$(rev b)...$head) echo behind ;;
repos/sadbox/ci/compare/$(rev e)...$head) echo diverged ;;
repos/sadbox/ci/compare/$(rev c)...$head) echo "gh: Not Found (HTTP 404)" >&2 && exit 1 ;;
*) echo "gh: Server Error (HTTP 500)" >&2 && exit 1 ;;
esac
SH
chmod +x "$tmp/nl/bin/docker" "$tmp/nl/bin/gh"
newer() { # newer <image>: prints what it wrote to GITHUB_OUTPUT
  : >"$tmp/nl/out"
  env -i PATH="$tmp/nl/bin:$PATH" GITHUB_SHA=$head GITHUB_REPOSITORY=sadbox/ci GH_TOKEN=x GITHUB_OUTPUT="$tmp/nl/out" \
    IMAGE="$1" bash "$root/newer-than-latest/newer.sh" >"$tmp/nl/log" 2>&1 || return 1
  cat "$tmp/nl/out"
}
for image in older same elsewhere branchy nolabel missing; do
  [ "$(newer "ghcr.io/x/$image")" = newer=true ] || { cat "$tmp/nl/log"; fail "newer-than-latest: $image should be newer=true"; }
done
[ "$(newer ghcr.io/x/later)" = newer=false ] || { cat "$tmp/nl/log"; fail "newer-than-latest: a later :latest should be newer=false"; }
grep -q 'not moving it back' "$tmp/nl/log" || fail "newer-than-latest: didn't say why: $(cat "$tmp/nl/log")"
for image in ghcr.io/x/apidown ghcr.io/x/regdown 'ghcr.io/x/Bad:latest' older; do
  if newer "$image" >/dev/null; then fail "newer-than-latest decided for $image"; fi
  [ ! -s "$tmp/nl/out" ] || fail "newer-than-latest wrote an output for $image"
done

# go-workflow.sh: every Go module (outside testdata/, vendor/, dot dirs) is
# in a go.yml call's context or modules, or exempt; a stale exemption fails.
gw() { # gw DIR [GO_EXEMPT]: go-workflow.sh's exit status in DIR
  (cd "$1" && GO_EXEMPT=${2:-} bash "$root/scripts/go-workflow.sh" >"$tmp/gw.log" 2>&1)
}
mkdir -p "$tmp/gw/.github/workflows" "$tmp/gw/svc" "$tmp/gw/lib" "$tmp/gw/testdata/x" "$tmp/gw/.hidden"
for d in . svc lib testdata/x .hidden; do printf 'module m\n\ngo 1.26.0\n' >"$tmp/gw/$d/go.mod"; done
git -C "$tmp/gw" init -q
gwf() { printf '%s\n' "$@" >"$tmp/gw/.github/workflows/ci.yml"; git -C "$tmp/gw" add -A; }
gwf 'jobs:' '  test:' '    runs-on: x' '    steps: [{run: go test ./...}]'
if gw "$tmp/gw"; then fail "go-workflow passed modules no go.yml call checks"; fi
grep -q 'module in svc' "$tmp/gw.log" || { cat "$tmp/gw.log"; fail "go-workflow didn't name svc"; }
if grep -qE 'module in (testdata|\.hidden)' "$tmp/gw.log"; then fail "go-workflow counted a testdata/ or dot-directory module"; fi
gwf 'jobs:' \
  '  docker:' '    uses: sadbox/ci/.github/workflows/go.yml@0123 # v0' '    with:' '      context: ./svc/' \
  '  # uses: sadbox/ci/.github/workflows/go.yml@0123' \
  '  setup:' '    uses: "sadbox/ci/.github/workflows/go.yml@0123"' '    with:' "      go-versions: '[\"stable\"]'" '      modules: |' '        .' '        lib' \
  '  other:' '    runs-on: x' '    steps: [{run: "echo context: nope"}]'
gw "$tmp/gw" || { cat "$tmp/gw.log"; fail "go-workflow: context ./svc/ and block modules . lib should cover every module"; }
gwf 'jobs:' '  docker:' '    uses: sadbox/ci/.github/workflows/go.yml@0123' '    with:' '      context: svc' '  lint:' '    uses: sadbox/ci/.github/workflows/lint.yml@0123'
if gw "$tmp/gw"; then fail "go-workflow: a call with context svc covered the root module"; fi
gw "$tmp/gw" ". lib" || { cat "$tmp/gw.log"; fail "go-workflow: exempt . and lib should pass"; }
if gw "$tmp/gw" ". lib gone"; then fail "go-workflow passed a stale exemption"; fi
grep -q 'go-exempt: gone has no go.mod' "$tmp/gw.log" || { cat "$tmp/gw.log"; fail "go-workflow didn't name the stale exemption"; }
# shellcheck disable=SC2016 # a workflow expression, literally
gwf 'jobs:' '  docker:' '    uses: ./.github/workflows/go.yml' '    with:' '      context: ${{ inputs.context }}'
gw "$tmp/gw" || { cat "$tmp/gw.log"; fail "go-workflow: an expression should count as covering every module"; }
grep -q 'notice' "$tmp/gw.log" || fail "go-workflow: no notice for an expression"

# release-asset.sh, with stand-ins for curl (it records each request and
# answers as RA_MODE says, in the form the script's -w asks for: status,
# URL, the last response's Retry-After) and sleep (it records each wait):
# the asset is asked of the API with the token, as JSON for the release
# and as bytes for the asset, never of the release's download URL on
# github.com; a status that may pass is tried again, after as long as the
# answer asks; a rate limit, a refusal, a missing release and a Retry-After
# that is long, a date or unreadable are not; a request that fails names
# the status and the host and nothing more of the URL; a release without
# the asset, or with two of that name, and an empty token fail.
mkdir -p "$tmp/ra/bin"
cat >"$tmp/ra/bin/sleep" <<'SH'
#!/usr/bin/env bash
echo "$1" >>"$RA_LOG.sleep"
SH
cat >"$tmp/ra/bin/curl" <<'SH'
#!/usr/bin/env bash
out='' url='' auth=no accept='' format=''
while [ $# -gt 0 ]; do
  case $1 in
  -o) out=$2 && shift ;;
  -w) format=$2 && shift ;;
  -H)
    case $2 in
    "Authorization: Bearer tok") auth=yes ;;
    "Accept: "*) accept=${2#Accept: } ;;
    esac
    shift
    ;;
  --proto | --max-time) shift ;;
  https://*) url=$1 ;;
  esac
  shift
done
[ "$format" = '%{http_code} %{url_effective} %header{retry-after}' ] || exit 2
echo "$auth $accept $url" >>"$RA_LOG"
asked=$(wc -l <"$RA_LOG")
# refuse STATUS [RETRY-AFTER [URL]]
refuse() {
  printf '%s %s %s' "$1" "${3:-$url}" "${2:-}"
  exit 22
}
case $RA_MODE:$accept:$url in
stop-*) refuse "${RA_MODE#stop-}" ;;
none:application/vnd.github+json:*/releases/tags/v1) echo '{"assets":[{"name":"other","id":7}]}' >"$out" ;;
twice:application/vnd.github+json:*/releases/tags/v1) echo '{"assets":[{"name":"tool","id":41},{"name":"tool","id":42}]}' >"$out" ;;
*:application/vnd.github+json:*/releases/tags/v1) echo '{"assets":[{"name":"other","id":7},{"name":"tool","id":42}]}' >"$out" ;;
ok:application/octet-stream:*/releases/assets/42) echo payload >"$out" ;;
flaky:application/octet-stream:*/releases/assets/42)
  # The release, then the asset: refused twice, then served.
  if [ "$asked" -lt 4 ]; then refuse 618 '' 'https://assets.example/blob?sig=SECRET'; fi
  echo payload >"$out"
  ;;
never:application/octet-stream:*/releases/assets/42) refuse 618 '' 'https://assets.example/blob?sig=SECRET' ;;
later:application/octet-stream:*/releases/assets/42)
  if [ "$asked" -lt 3 ]; then refuse 503 7; fi
  echo payload >"$out"
  ;;
after-*:application/octet-stream:*/releases/assets/42) refuse 503 "$RA_AFTER" ;;
*) refuse 404 ;;
esac
printf '200 %s ' "$url"
SH
chmod +x "$tmp/ra/bin/curl" "$tmp/ra/bin/sleep"
ra() {
  local mode=$1
  shift
  rm -f "$tmp/ra/log" "$tmp/ra/log.sleep" "$tmp/ra/out"
  env PATH="$tmp/ra/bin:$PATH" RA_MODE="$mode" RA_LOG="$tmp/ra/log" "$@" \
    bash "$root/scripts/release-asset.sh" o/r v1 tool "$tmp/ra/out" >"$tmp/ra/said" 2>&1
}
ra_release='yes application/vnd.github+json https://api.github.com/repos/o/r/releases/tags/v1'
ra_asset='yes application/octet-stream https://api.github.com/repos/o/r/releases/assets/42'
ra ok GH_TOKEN=tok || { cat "$tmp/ra/said"; fail "release-asset.sh failed a download that answered"; }
[ "$(cat "$tmp/ra/out")" = payload ] || fail "release-asset.sh didn't write the asset"
[ "$(cat "$tmp/ra/log")" = "$ra_release"$'\n'"$ra_asset" ] || { cat "$tmp/ra/log"; fail "release-asset.sh didn't ask the API, with the token, for the release and then its asset's bytes"; }
[ "$(ls "$tmp/ra")" = $'bin\nlog\nout\nsaid' ] || { ls "$tmp/ra"; fail "release-asset.sh left a file of its own behind"; }
ra flaky GH_TOKEN=tok || { cat "$tmp/ra/said"; fail "release-asset.sh gave up on a status that passed"; }
[ "$(cat "$tmp/ra/out")" = payload ] || fail "release-asset.sh didn't write the asset it got on a later try"
[ "$(cat "$tmp/ra/log")" = "$ra_release"$'\n'"$ra_asset"$'\n'"$ra_asset"$'\n'"$ra_asset" ] || { cat "$tmp/ra/log"; fail "release-asset.sh didn't try the asset again"; }
[ "$(cat "$tmp/ra/log.sleep")" = $'3\n3' ] || { cat "$tmp/ra/log.sleep"; fail "release-asset.sh didn't wait three seconds between tries"; }
if ra never GH_TOKEN=tok; then fail "release-asset.sh passed a download that failed"; fi
[ "$(wc -l <"$tmp/ra/log")" -eq 6 ] || { cat "$tmp/ra/log"; fail "release-asset.sh didn't stop after five tries"; }
grep -q 'error::.*HTTP 618 from assets.example$' "$tmp/ra/said" || { cat "$tmp/ra/said"; fail "release-asset.sh didn't name the status and the host"; }
if grep -q 'SECRET' "$tmp/ra/said"; then fail "release-asset.sh printed a redirect's query string"; fi
ra later GH_TOKEN=tok || { cat "$tmp/ra/said"; fail "release-asset.sh gave up on an answer that asked it to wait"; }
[ "$(cat "$tmp/ra/log.sleep")" = 7 ] || { cat "$tmp/ra/log.sleep"; fail "release-asset.sh didn't wait as long as Retry-After asked"; }
# Whole seconds, zero-padded or not: the longer of that and three.
for after in 2:3 0:3 00:3 007:7 08:8 60:60 0060:60; do
  if ra after-short GH_TOKEN=tok RA_AFTER="${after%:*}"; then fail "release-asset.sh passed a download that failed"; fi
  [ "$(sort -u "$tmp/ra/log.sleep")" = "${after#*:}" ] && [ "$(wc -l <"$tmp/ra/log")" -eq 6 ] ||
    { cat "$tmp/ra/log.sleep"; fail "release-asset.sh: a Retry-After of ${after%:*} should wait ${after#*:}s before each of five tries"; }
done
for after in 61 061 600 1234567890 'Wed, 02 Dec 2026 07:28:00 GMT' soon -1 7.5; do
  if ra after-long GH_TOKEN=tok RA_AFTER="$after"; then fail "release-asset.sh passed a download that failed"; fi
  [ "$(cat "$tmp/ra/log")" = "$ra_release"$'\n'"$ra_asset" ] && [ ! -e "$tmp/ra/log.sleep" ] || { cat "$tmp/ra/log"; fail "release-asset.sh waited for, or asked again after, a Retry-After of '$after'"; }
  if grep -qF -- "$after" "$tmp/ra/said"; then fail "release-asset.sh printed what a Retry-After said"; fi
done
for status in 401 403 404 429; do
  if ra "stop-$status" GH_TOKEN=tok; then fail "release-asset.sh passed a request answered $status"; fi
  [ "$(cat "$tmp/ra/log")" = "$ra_release" ] || { cat "$tmp/ra/log"; fail "release-asset.sh asked again after a $status"; }
done
for mode in none twice; do
  if ra "$mode" GH_TOKEN=tok; then fail "release-asset.sh passed a release with $mode of the asset"; fi
  grep -q 'no single asset named tool' "$tmp/ra/said" || { cat "$tmp/ra/said"; fail "release-asset.sh ($mode) didn't say the asset is missing"; }
  [ ! -e "$tmp/ra/out" ] || fail "release-asset.sh ($mode) wrote an asset"
done
if ra ok GH_TOKEN=; then fail "release-asset.sh ran without a token"; fi
[ ! -e "$tmp/ra/log" ] || fail "release-asset.sh made a request without a token"

# look-again-names.sh: the gate's look-again caller waits for workflows by
# name. Each rule of look-again-names.rb has a case that only it refuses,
# told by its message. Needs docker (the ruby tool image).
mkdir -p "$tmp/lan/.github/workflows"
(
  cd "$tmp/lan"
  git init -q .
  wf=.github/workflows
  names() { SADBOX_CI=$root bash "$root/scripts/look-again-names.sh" 2>&1; }
  # again LIST: the caller, waiting for LIST (the text after `workflows:`).
  again() {
    printf 'name: dep-review-look-again\non:\n  workflow_run: # zizmor: ignore[dangerous-triggers]\n    workflows: %s\n    types: [completed]\n  push:\n    branches: [main]\njobs: {}\n' "$1" >$wf/dep-review-look-again.yaml
    git add -A .
  }
  # refused WHAT MESSAGE: the files as they are fail with MESSAGE.
  refused() {
    local out
    git add -A .
    if out=$(names); then fail "look-again-names.sh passed $1"; fi
    case "$out" in *"$2"*) ;; *) fail "look-again-names.sh refused $1 for another reason: $out" ;; esac
  }
  # refuses LIST MESSAGE: the caller waiting for LIST fails with MESSAGE.
  refuses() {
    again "$1"
    refused "workflows: $1" "$2"
  }

  # No such caller, or one git does not track: nothing to check, and no
  # image is pulled (the docker that would be run here fails).
  mkdir "$tmp/lan-stub"
  printf '#!/bin/sh\nexit 97\n' >"$tmp/lan-stub/docker"
  chmod +x "$tmp/lan-stub/docker"
  printf 'name: ci\non: [pull_request]\n' >$wf/ci.yml
  git add -A .
  PATH=$tmp/lan-stub:$PATH names >/dev/null || fail "look-again-names.sh ran docker, or failed, without a look-again caller"
  printf 'on:\n  workflow_run:\n    workflows: [gone]\n' >$wf/dep-review-look-again.yaml
  PATH=$tmp/lan-stub:$PATH names >/dev/null || fail "look-again-names.sh read an untracked look-again caller"

  # The three forms of `on:`, a quoted name with a comma and a comment
  # after it, and a workflow without a name, which is called by its path.
  printf "name: 'Build, test' # required\non:\n  pull_request:\n    branches: [main]\n" >$wf/build.yaml
  printf 'on: pull_request\n' >$wf/unnamed.yml
  printf 'name: lint\non:\n  workflow_call:\n' >$wf/lint.yml
  printf 'name: publish\non:\n  push:\n    branches: [main]\n' >$wf/publish.yml
  printf 'name: dep-review\non:\n  workflow_run:\n    workflows: [dep-review-trigger]\n  pull_request:\n' >$wf/dep-review.yaml
  again '[ci, "Build, test", .github/workflows/unnamed.yml]'
  names >/dev/null || fail "look-again-names.sh refused three workflows that exist: $(names)"

  refuses '[ci, test]' 'no workflow of this repository has that name'
  refuses '["ci*"]' 'reads as a pattern'
  refuses '["Build C\\+\\+"]' 'reads as a pattern'
  refuses '[dep-review]' "is the gate's own workflow"
  refuses '[dep-review-look-again]' "is the gate's own workflow"
  refuses '[lint]' 'does not start on pull_request'
  refuses '[publish]' 'does not start on pull_request'
  refuses '[]' 'is not a workflow name or a list of them'
  refuses '{ci: true}' 'is not a workflow name or a list of them'
  # YAML aliases are followed: in the list, and in a workflow's name,
  # whose anchor stands deeper in the file than the alias.
  printf 'env:\n  x: &n aliased\nname: *n\non: [pull_request]\n' >$wf/aliased.yml
  printf 'env:\n  x: &one ci\n  y: &list [*one, aliased]\non:\n  workflow_run:\n    workflows: *list\n' >$wf/dep-review-look-again.yaml
  git add -A .
  names >/dev/null || fail "look-again-names.sh did not follow aliases: $(names)"
  printf 'env:\n  x: &one gone\non:\n  workflow_run:\n    workflows: [*one]\n' >$wf/dep-review-look-again.yaml
  refused 'a missing workflow named through an alias' 'waits for a workflow named "gone"'
  git rm -q -f --cached $wf/aliased.yml
  rm $wf/aliased.yml
  # One name without a list, as GitHub also takes it.
  again 'ci'
  names >/dev/null || fail "look-again-names.sh refused workflows: ci: $(names)"
  refuses 'test' 'no workflow of this repository has that name'
  # A name that stands only in a comment or in another value is not in
  # the list.
  refuses $'[test] # [ci]\n    note: "workflows: [ci]"' 'no workflow of this repository has that name'
  # A workflow in a subdirectory is none GitHub reads.
  mkdir -p $wf/more
  printf 'name: test\non: [pull_request]\n' >$wf/more/test.yml
  refuses '[test]' 'no workflow of this repository has that name'
)

# lint.sh zizmor: the two checks of the gate's callers and zizmor all run,
# then the step fails. Here the first check fails (pull_request_target in
# the gate's caller), and zizmor, a stand-in docker that records what it
# is asked to run, is still started.
mkdir -p "$tmp/lz/.github/workflows" "$tmp/lz-bin"
(
  cd "$tmp/lz"
  git init -q .
  printf 'on:\n  workflow_run:\n    workflows: [dep-review-trigger]\n  pull_request_target:\n' >.github/workflows/dep-review.yaml
  git add -A .
  printf '#!/bin/sh\necho "$@" >>"%s/lz/docker.log"\n' "$tmp" >"$tmp/lz-bin/docker"
  chmod +x "$tmp/lz-bin/docker"
  if PATH=$tmp/lz-bin:$PATH SADBOX_CI=$root ZIZMOR_ONLINE=false bash "$root/scripts/lint.sh" zizmor >/dev/null 2>&1; then
    fail "lint.sh zizmor passed although dep-review-triggers.sh failed"
  fi
  grep -q -- "$(bash "$root/scripts/tool-image.sh" zizmor) --offline" docker.log 2>/dev/null || fail "lint.sh zizmor did not run zizmor after dep-review-triggers.sh failed"
  # And with nothing wrong, the step passes.
  printf 'on:\n  workflow_run:\n    workflows: [dep-review-trigger]\n' >.github/workflows/dep-review.yaml
  PATH=$tmp/lz-bin:$PATH SADBOX_CI=$root ZIZMOR_ONLINE=false bash "$root/scripts/lint.sh" zizmor >/dev/null 2>&1 || fail "lint.sh zizmor failed with nothing wrong"
  # The second check failing (the stand-in fails for the ruby image, as a
  # look-again caller with a bad name would) does not stop zizmor either.
  printf 'on:\n  workflow_run:\n    workflows: [ci]\n' >.github/workflows/dep-review-look-again.yaml
  git add -A .
  rm docker.log
  printf '#!/bin/sh\necho "$@" >>"%s/lz/docker.log"\ncase "$*" in *"%s"*) exit 1 ;; esac\n' "$tmp" "$(bash "$root/scripts/tool-image.sh" ruby)" >"$tmp/lz-bin/docker"
  if PATH=$tmp/lz-bin:$PATH SADBOX_CI=$root ZIZMOR_ONLINE=false bash "$root/scripts/lint.sh" zizmor >/dev/null 2>&1; then
    fail "lint.sh zizmor passed although look-again-names.sh failed"
  fi
  grep -q -- "$(bash "$root/scripts/tool-image.sh" ruby) /sadbox-ci/scripts/look-again-names.rb" docker.log || fail "lint.sh zizmor did not run look-again-names.rb"
  grep -q -- "$(bash "$root/scripts/tool-image.sh" zizmor) --offline" docker.log || fail "lint.sh zizmor did not run zizmor after look-again-names.sh failed"
)

echo "selftest: ok"
