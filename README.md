# sadbox/ci

The standard base for sadbox projects:

- [STANDARDS.md](STANDARDS.md): the project baseline every repository
  follows. Changed by PR here, then the projects are brought in line.
- Reusable GitHub Actions workflows that run the CI checks it requires:
  - [`go.yml`](.github/workflows/go.yml): gofmt, go vet, go test -race,
    golangci-lint and govulncheck, natively on linux/amd64
    (`ubuntu-26.04`) and linux/arm64 (`ubuntu-26.04-arm`).
  - [`lint.yml`](.github/workflows/lint.yml): the linters and
    vulnerability checks for everything else, each run only where the
    repository has files for it.
- [`newer-than-latest`](newer-than-latest/action.yml): the action a
  publish workflow runs before it moves `:latest`, so a re-run of an old
  publish can't move it back.
- [`report-publish`](report-publish/action.yml): the action a publish
  workflow runs after it moves `:latest`, so Grafana Cloud knows which
  build the host should be running.

## Adopting it

Copy [examples/ci.yaml](examples/ci.yaml) to `.github/workflows/ci.yaml`
and pin both `uses:` lines to the commit of a release tag, with the tag in
the comment:

```yaml
jobs:
  go:
    uses: sadbox/ci/.github/workflows/go.yml@<sha> # vX.Y.Z
    permissions:
      contents: read
  lint:
    uses: sadbox/ci/.github/workflows/lint.yml@<sha> # vX.Y.Z
    permissions:
      contents: read
```

Dependabot's `github-actions` ecosystem (which every repository has)
updates reusable-workflow pins like action pins: a new tag here becomes a
PR moving the SHA and the comment, after the cooldown. Callers never use a
branch or a tag directly.

The jobs need `contents: read` and nothing else: no secrets (zizmor's
online audits use the job's read-only token). The required status checks
are the jobs' names, e.g. `go / test (linux/amd64)`,
`go / test (linux/arm64)`, `lint / lint` and, where there is an ansible
directory, `lint / ansible`. lint.yml runs every linter as a step of one
job (skipped where it doesn't apply) except ansible, which runs code on
the host and so gets a runner of its own. Before v0.2.0 it was one job per
linter (`lint / actionlint`, `lint / zizmor`, ...); a skipped job counts as
passing.

### go.yml

**Docker mode** (the default) builds the Dockerfile's `test` target for
each platform and runs every check inside it, in its `WORKDIR`, so the
tests, the linters and the service all use the Go of the Dockerfile's
`golang:X.Y.Z@sha256:` build stage. The `test` target is the Go build
stage with the module's sources (and anything generated that they embed)
in its `WORKDIR`, which must be the module root:

```dockerfile
FROM golang:1.27.4@sha256:<digest> AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /svc .

# go.yml runs the checks in here; its CMD, if any, is ignored.
FROM build AS test
```

The image must run as root (the golang image does) and have `bash`.
golangci-lint and govulncheck are compiled inside the image too, so they
always support its Go. go test runs with `CGO_ENABLED=1` (the race
detector needs cgo) whatever the image sets.

**setup-go mode**, when `go-versions` is set, runs the same checks on the
runner after `actions/setup-go`, for each Go version and each module: for
a library with no image, or a tool built outside Docker.

| Input | Default | |
|---|---|---|
| `context` | `.` | Docker: the build context. |
| `dockerfile` | `<context>/Dockerfile` | Docker: the Dockerfile. |
| `test-target` | `test` | Docker: the target the checks run in. |
| `build-args` | | Docker: `NAME=VALUE` lines. |
| `go-versions` | | setup-go mode: a JSON list, e.g. `["1.26.x", "stable"]`; an entry ending in `go.mod` (`deploy/go.mod`) takes that file's version. |
| `modules` | `.` | setup-go: module directories, whitespace-separated. |
| `run-tests` | `true` | `false` when the caller runs its tests its own way (e.g. as root). |
| `go-test-flags` | | Extra `go test` flags. |
| `golangci-config` | | A golangci-lint configuration. |
| `timeout-minutes` | `30` | Per job. |

A repository with several services or modules calls go.yml once per
Dockerfile (Docker mode) or lists the modules (setup-go mode).

### lint.yml

| Linter | Runs when the repository has | Configuration it looks for |
|---|---|---|
| actionlint | always | `.github/actionlint.yaml` |
| zizmor | always | `zizmor.yml`, `.github/zizmor.yml` |
| the dep-review gate's callers (with zizmor) | `dep-review.yaml` or `dep-review-look-again.yaml`: neither may start on `pull_request_target`, and every workflow the second waits for (`on.workflow_run.workflows`) must be the name of a workflow here that starts on `pull_request` | |
| binaries | always: a tracked file git takes for binary fails unless a `.gitattributes` line declares it `binary`, or if it is larger than `binary-max-bytes` | `.gitattributes` |
| shellcheck | `*.sh`, `*.bash`, `*.ksh`, `*.dash`, or a sh/bash/dash/ksh shebang | `.shellcheckrc` |
| hadolint | `Dockerfile*`, `Containerfile*`, `*.Dockerfile` | `.hadolint.yaml` |
| ruff check | `*.py` | `ruff.toml`, `pyproject.toml` `[tool.ruff]` |
| osv-scanner | `uv.lock` | `osv-scanner.toml` beside the lockfile |
| npm | `package-lock.json`: `npm ci --ignore-scripts`, `npm audit --omit=dev`, `npm audit signatures`, and eslint where an eslint config exists | the eslint config |
| ansible | the `ansible-directory`: `ansible-playbook --syntax-check` on each playbook with the directory's own locked uv environment, and ansible-lint with its collections | `.ansible-lint`, `.config/ansible-lint.yml` |
| tofu | `*.tf`, `*.tofu`: `tofu fmt -check`; in each root (a directory with a `.terraform.lock.hcl`), `tofu init -backend=false -lockfile=readonly` and `tofu validate`, with no credentials or state; tflint in every directory with `*.tf` files | `.tflint.hcl` in the repository root |
| actions-lock | a tracked `.github/workflows/actions.lock`: `gh actions-lock --verify` (a repository not yet onboarded has none, and skips it) | |
| go-workflow | always: every Go module (a directory with a tracked `go.mod`) is covered by a call of `go.yml` in the repository's workflows, or listed in `go-exempt`. Not a `skip` name, and `exclude` does not apply | |

Files are the repository's tracked files (`git ls-files`).

| Input | Default | |
|---|---|---|
| `skip` | | Linters not to run: `actionlint zizmor binaries shellcheck hadolint ruff osv-scanner npm eslint ansible tofu actions-lock`. |
| `exclude` | | An extended regex; matching paths are not linted (the binaries check ignores it). |
| `binary-max-bytes` | `5242880` | The largest a declared binary file may be. |
| `ansible-directory` | `ansible` | |
| `ansible-playbooks` | top-level `*.yml` naming `hosts:` or `import_playbook:` | Relative to `ansible-directory`. |
| `actionlint-config`, `zizmor-config`, `hadolint-config`, `ansible-lint-config`, `tflint-config` | | A configuration file. |
| `zizmor-online` | `true` | zizmor's online audits (known-vulnerable actions, impostor commits). |
| `go-exempt` | | Go module directories that `go.yml` need not check, each a deviation recorded in [STANDARDS.md](STANDARDS.md). Not affected by `skip` or `exclude`. |

Output: `linters`, the JSON list of the linters that ran.

### newer-than-latest

A step before the one that moves `:latest`, after the registry login. It
reads the commit `:latest` was built from (its
`org.opencontainers.image.revision` label) and asks GitHub how this run's
commit stands to it:

```yaml
      - name: Is this commit as new as :latest's?
        id: newer
        uses: sadbox/ci/newer-than-latest@vX.Y.Z
        with:
          image: ghcr.io/sadbox/rproxy

      - name: Tag both platforms
        env:
          NEWER: ${{ steps.newer.outputs.newer }}
        run: |
          tags=(-t "${ref}:sha-${GITHUB_SHA::7}")
          if [ "$NEWER" = true ]; then tags+=(-t "${ref}:latest"); fi
          docker buildx imagetools create "${tags[@]}" "${ref}@${amd64}" "${ref}@${arm64}"

      - name: Tell Grafana what :latest now is
        if: steps.newer.outputs.newer == 'true'
        uses: sadbox/ci/report-publish@vX.Y.Z
        # ...
```

`newer` is `false` only when `:latest`'s commit is ahead of this one: a
re-run of an old publish after a newer one, which would otherwise hand the
host an older build. It is `true` when there is nothing to move back from
(no `:latest` yet, no revision label, a commit that isn't in this
repository's history). When the registry or the API doesn't answer, the
step fails rather than guess. The job needs `contents: read`.

### report-publish

A step, not a workflow, so it costs no extra job. Right after the step
that moves `:latest`, in a job that runs in the repository's `publish`
environment:

```yaml
  publish-merge:
    environment: publish # holds the two secrets; the default branch only
    permissions:
      contents: read # the commit's place in history, from GitHub's API
      packages: write
    steps:
      # ... the step that moves :latest ...
      - name: Tell Grafana what :latest now is
        uses: sadbox/ci/report-publish@vX.Y.Z
        with:
          names: sprobot stickybot
          url: ${{ secrets.GRAFANA_PUBLISH_URL }}
          auth: ${{ secrets.GRAFANA_PUBLISH_AUTH }}
```

And once a day, in a workflow of its own (`report-latest.yaml`), what
`:latest` is now, read from the registry: it repairs a report that was
missed, so the reports can't stay wrong for more than a day.

```yaml
on:
  schedule:
    - cron: "23 5 * * *"
  workflow_dispatch:

jobs:
  report-latest:
    runs-on: ubuntu-26.04
    timeout-minutes: 5
    environment: publish
    permissions:
      contents: read
      packages: read
    steps:
      - name: Login to GHCR
        uses: docker/login-action@vX.Y.Z
        with:
          registry: ghcr.io
          username: ${{ github.actor }}
          password: ${{ github.token }}

      - name: Tell Grafana what :latest is
        uses: sadbox/ci/report-publish@vX.Y.Z
        with:
          latest-of: ghcr.io/espresso-aficionados/sprobot ghcr.io/espresso-aficionados/stickybot
          url: ${{ secrets.GRAFANA_PUBLISH_URL }}
          auth: ${{ secrets.GRAFANA_PUBLISH_AUTH }}
```

Either way it sends one sample per image to Grafana Cloud's Influx
line-protocol endpoint, two series by `name` and `version`:
`sadbox_image_published_timestamp_seconds`, the time of the report, and
`sadbox_image_published_commits`, the build's place in the repository's
history (how many commits it has behind it, from GitHub's API). History on
a default branch only grows, so the higher number is the newer build
whatever order the reports arrived in. The name is the container that runs
the image on the host (what its `sadbox_container_info` calls it; with
`latest-of`, the image's last path component), so the series join. A
step-level action: the caller names the tag and `gh actions-lock` pins the
commit (STANDARDS.md, GitHub Actions).

| Input | Default | |
|---|---|---|
| `names` | | Space-separated; each `[a-z0-9][a-z0-9-]*`. The images this run just made `:latest`, at its commit. |
| `latest-of` | | Instead of `names`: image repositories, space-separated. What each one's `:latest` is now, by its `org.opencontainers.image.revision` label. |
| `version` | the commit's first 7 characters | With `names`: what the host reports as the build. |
| `url`, `auth` | | The `publish` environment's secrets. `auth` is `<instance id>:<token>`, a `metrics:write` token. |

It fails the job when the report isn't accepted, a commit or a label can't
be found, or the secrets are missing (a job outside the environment, or
not on the default branch), and never prints the endpoint or the
credentials.

## Configuration

Each tool takes, in order: the workflow's `*-config` input; the
repository's own file where the tool looks for it (the tables above; for
golangci-lint, `.golangci.{yml,yaml,toml,json}` in the module); else the
default here in [configs/](configs/). A repository's file replaces the
default entirely, so start from a copy of it to extend it. ruff,
shellcheck and osv-scanner have no defaults here: their own defaults
apply.

## Tool versions

Every version is pinned here, in a file Dependabot updates (Dependabot
does not update `docker run` or `uses: docker://` references in
workflows, so the images are listed as Dockerfile stages):

| What | Pinned in | Dependabot ecosystem |
|---|---|---|
| actionlint, zizmor, shellcheck, hadolint, ruff, osv-scanner, uv, node, tofu, tflint, ruby | [tools/Dockerfile](tools/Dockerfile) (`tag@sha256`) | `docker` |
| golangci-lint, govulncheck | [tools/go/go.mod](tools/go/go.mod) (`tool` directives) | `gomod` |
| ansible-lint | [tools/ansible/uv.lock](tools/ansible/uv.lock) | `uv` |
| actions | the workflows (full SHA, `# vX.Y.Z`) | `github-actions` |

The workflows fetch this repository at their own commit
(`job.workflow_sha`), so a caller's pin fixes the workflows, the scripts,
the default configurations and every tool version together.

## Releasing

Merge to `main`, then push a signed tag `vX.Y.Z` on the merge commit
(`git tag -s`). Dependabot proposes it to the callers. A change that
makes a check stricter is a minor version; one that needs callers to
change (an input renamed, a Dockerfile requirement) is a major version.

## Layout

- `.github/workflows/`: `go.yml`, `lint.yml`, and `ci.yml` (this
  repository's CI: lint.yml on itself, go.yml in both modes against
  `testdata/gosvc` on both architectures, and `scripts/selftest.sh`).
- `scripts/`: what the workflows run; `selftest.sh` tests their failure
  paths.
- `newer-than-latest/`, `report-publish/`: the actions and their scripts
  (tested by `selftest.sh`, report-publish against a local listener).
- `configs/`: the default tool configurations.
- `tools/`: the tool version pins.
- `testdata/`: fixtures CI runs the workflows against.
- `examples/ci.yaml`: a caller.
