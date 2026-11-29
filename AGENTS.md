# AGENTS.md

For agents and contributors. The [README](README.md) documents the workflows,
the actions and their inputs; [STANDARDS.md](STANDARDS.md) is the baseline
they enforce. This file is what to know before changing or reviewing them.

## What this is

The shared base for sadbox projects: a project baseline (`STANDARDS.md`) that
every repository follows, two reusable GitHub Actions workflows (`go.yml`,
`lint.yml`) that run the CI checks it requires, and two composite actions
(`newer-than-latest`, `report-publish`) for publish workflows. The workflows
are thin: bash scripts in `scripts/` do the work, with default tool
configurations in `configs/` and tool versions pinned in `tools/`. It has no
artifact of its own: other repositories use it by reference to a tagged
commit, so a change here is a change to their CI once they take the tag.

## Build, test, run

There is no build. The one local test command, run from the repository root:

```
bash scripts/selftest.sh   # needs Go, python3 and jq on PATH
```

It tests what the scripts must refuse: their failure paths, and both actions'
scripts against stand-ins for `gh`, `docker` and the metrics endpoint. The
workflows themselves are tested in CI only, by running them on this
repository and on the fixtures under `testdata/`.

## CI and release

- `.github/workflows/ci.yml` runs on every pull request and every push to
  `main`, with no path filter. Its jobs:
  - `lint`: `lint.yml` on this repository (workflows, scripts,
    `tools/Dockerfile`, the fixtures), with `testdata/ansible` as the ansible
    directory.
  - `go-docker`, `go-setup-go`: `go.yml` in each of its two modes against
    `testdata/gosvc`, on linux/amd64 and linux/arm64.
  - `selftest`: `scripts/selftest.sh`, then both actions as a caller runs
    them (`report-publish` against a local listener, `newer-than-latest`
    against the real registry and API).
- A merge to `main` reaches no caller; nor does a Dependabot bump merged
  here, until the next tag. A release is a signed tag `vX.Y.Z` on the merge
  commit; no workflow here runs on a tag or creates one. A change that makes
  a check stricter is a minor version, and one that callers must change for
  is a major version (README, Releasing).
- Callers pin the reusable workflows by full commit SHA with the tag in a
  comment (`uses: sadbox/ci/.github/workflows/go.yml@<sha> # vX.Y.Z`), and the
  two actions by exact tag, which the caller's workflow lockfile pins to a
  commit. Their Dependabot proposes each new tag after its cooldown.
- Each workflow fetches this repository at its own commit
  (`job.workflow_sha`), so one caller pin fixes the workflows, the scripts,
  the default configurations and every tool version together.

## Conventions

- **What callers see is an interface.** Input names and defaults, outputs
  (`linters`, `newer`), the `skip` names, job names, what Docker mode requires
  of a Dockerfile's `test` target, the permissions asked for (`contents: read`,
  no secrets) and the series `report-publish` sends are all relied on outside
  this repository. A change to any of them falls under the release rule above.
- **The workflows follow STANDARDS.md's GitHub Actions section themselves**:
  top-level `permissions: {}` or `contents: read`, `timeout-minutes` on every
  job with steps, runners `ubuntu-26.04` and `ubuntu-26.04-arm`, step `uses:`
  by exact tag, and inputs passed to shells through `env:`, never `${{ }}`
  inside `run:`.
- **Tool versions are pinned where Dependabot can move them** (README, Tool
  versions): tool images as stages of `tools/Dockerfile`, the Go tools in
  `tools/go/go.mod`, ansible-lint in `tools/ansible/uv.lock`. The one tool
  pinned elsewhere is `gh actions-lock` (below).
- **`lint.yml`'s `lint` job runs none of the repository's code on the host.**
  Its tool containers mount the checkout read-only; npm, whose container
  writes `node_modules` into the checkout, comes last. A check that runs code
  on the host gets a job of its own, as `ansible` does; one that takes
  seconds is a step, not a job (STANDARDS.md, GitHub Actions).
- **Every applicable check runs, then the job fails.** Linter steps are
  guarded with `!cancelled()`, and loops over modules or directories run them
  all and name the ones that failed.
- **Scripts** are bash, each with a header comment saying what it does and
  what it reads (arguments, environment); they report failures as `::error::`.
- **Tests come in two halves.** The fixtures under `testdata/` are clean by
  design: CI shows the workflows pass on them. What a script must refuse is a
  case in `scripts/selftest.sh`.
- **STANDARDS.md is changed by PR, then the projects are brought in line.** A
  rule goes in its own section; one project's exception goes under
  Deviations, with the reason. Each `go-exempt` entry a caller passes to
  `lint.yml` is a deviation recorded there.

## Easy to get wrong

- **Two checkouts.** A script runs with the caller's checkout as its current
  directory and takes this repository's files from beside itself or from
  `$SADBOX_CI` (default `$RUNNER_TEMP/sadbox-ci`; `/sadbox-ci` in containers).
  In this repository's own CI both are this repository, so a path taken from the
  wrong one can pass here and fail in a caller. The step that fetches this
  repository passes no credentials, and is repeated in all four jobs of
  `go.yml` and `lint.yml`.
- **"The repository's files" are tracked files** (`git ls-files`). Only the
  checks that list files through `scripts/files.sh` honour the caller's
  `exclude`, and the go-workflow check ignores `skip` as well.
- **Job names are callers' required status checks**: `test (<platform>)` in
  `go.yml` (`test (go <version>, <platform>)` in setup-go mode), `lint` and
  `ansible` in `lint.yml`, each after the caller's job id (`lint / lint`).
  Renaming a job, or moving a step into a new job, changes them.
- **`tools/Dockerfile` is never built.** `scripts/tool-image.sh` reads each
  image reference from its `FROM <ref> AS <tool>` line, so a stage stays on
  one line, pinned `tag@sha256`. `selftest.sh` lists the stages by name.
- **`gh actions-lock` is pinned in `scripts/lint.sh`**, by version and by the
  release asset's sha256, where Dependabot cannot see it. Both move together,
  and STANDARDS.md names the same version.
- **`.github/workflows/actions.lock` is generated** by `gh actions-lock`, in
  the PR that changes a workflow's `uses:`; never edit it by hand. `lint.yml`
  verifies it, and a workflow with a `uses:` the lockfile does not list fails
  before any job starts.
- **The list of linters is repeated**: `scripts/detect.sh` (the `known` list,
  the loop, `applies`), `scripts/lint.sh`, `lint.yml` (header comment, `skip`
  description, steps), the README's tables and STANDARDS.md's Other languages
  table. An unknown name in a caller's `skip` fails its `lint` job.
- **`scripts/go-workflow.sh` reads workflows line by line**, not as YAML. It
  matches `uses:` lines naming `sadbox/ci/.github/workflows/go.yml` or
  `./.github/workflows/go.yml` and reads their `context:` and `modules:`
  lines, so it depends on that path and on those two input names.
- **The default zizmor configuration exempts `dep-review.yaml`** from the
  `dangerous-triggers` audit. `scripts/dep-review-triggers.sh`, run before
  zizmor, is what still refuses `pull_request_target` in that file.
- **A caller's own configuration file replaces the default in `configs/`
  entirely**, so a change to a default reaches only callers without one.
- **`report-publish` never prints the endpoint or the credentials**: a caller
  may be a public repository. curl's own messages are dropped, the credentials
  reach curl on stdin, and `selftest.sh` checks that a failure names neither.
- **STANDARDS.md and the code cite each other.** It names
  `scripts/go-workflow.sh`, `configs/zizmor.yml`, `examples/ci.yaml`, the
  `binaries` step and its size limit, the `lint / lint` check and the
  `sadbox_image_published_*` series; `configs/zizmor.yml` and the comments in
  the workflows, scripts and actions cite its sections in turn.

## Code Review Rules

For whoever reviews a change here: Codex on a pull request, `codex-review`
before a push, or a person. The rest of this file is context for a review
too.

- **Findings only.** Do not change code, push commits or open pull requests.
- **Correctness first.** Wrong behaviour, an unhandled failure path, a race,
  a change that does not do what its description says. Style belongs to the
  linters.
- **Read past the diff:** the callers of what changed, the tests that cover
  it and the docs that describe it. A doc the change leaves wrong is a
  finding.
- **Check what the change assumes about an external API, tool or
  dependency** against its documentation or source, and say when you could
  not.
- **A behaviour change needs a test that fails without it.** Say when there
  is none.
- **What this file calls deliberate is not a defect.** If the decision
  itself looks wrong, raise it as a question.

### Dependabot pull requests

Addressed to Codex's review on GitHub, and to nobody else.

- Do not review a pull request that Dependabot opened: author
  `dependabot[bot]`, branch `dependabot/...`. The dependency gate
  (`sadbox/dep-review`, called from `.github/workflows/dep-review.yaml`)
  reads those updates and decides on them. Report no findings, and say in
  one line that the pull request is left to the gate.
- This goes by who opened the pull request, not by what it changes. A
  dependency update that a person or another agent opened is reviewed like
  any other change. If you cannot tell who opened it, review it.

## Where the detail lives

- [README.md](README.md): adopting the workflows, their inputs, which linter
  runs when, where each tool looks for configuration, the tool version pins,
  releasing, and the layout.
- [STANDARDS.md](STANDARDS.md): the baseline, and the recorded deviations.
- [examples/ci.yaml](examples/ci.yaml): a caller.
- The header comments of [go.yml](.github/workflows/go.yml),
  [lint.yml](.github/workflows/lint.yml) and
  [ci.yml](.github/workflows/ci.yml), of each file in `scripts/` and
  `configs/`, and of both `action.yml` files: what each does, and why.
