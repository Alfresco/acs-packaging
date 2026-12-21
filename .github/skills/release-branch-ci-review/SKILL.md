---
name: release-branch-ci-review
description: Review a pull request that changes .github/workflows/ci.yml or .github/ci/ for changes that would break CI on release branches. Use whenever either path is in the diff.
---

# Release branch CI compatibility review

Every supported release branch (`release/*`) runs master's `.github/workflows/ci.yml` through a short caller:
`uses: Alfresco/acs-packaging/.github/workflows/ci.yml@master` with `secrets: inherit` and its own `with:` settings.
A change merged to master's `ci.yml` or `.github/ci/` runs on every release branch at its next push, against that
branch's code, with no backport. A release branch's code can be years older than master's.

How settings work:

- `.github/ci/defaults.yml` holds master's settings. `resolve-ci-config.sh` uses them only when master (or a PR into
  master) runs its own CI.
- When a release branch calls master, a list it does not pass means "none", and the scalar settings
  (`java-version`, `alf-licence-s3-path`, `python-version`, `dtas-version`) must be passed.
- Jobs with a setting are skipped when their list is `[]`. Every other job is a fixed job and runs on every branch.

## What to check

Flag each of these, naming the job or line and the release branches it would break:

1. **Inputs.** A removed or renamed `workflow_call` input breaks every caller that passes it. A new input must have
   a default, and an empty value must keep today's behaviour on release branches (none, or a required error with a
   clear message).
2. **New or changed fixed jobs and steps.** Anything that is not gated by a setting runs on every release branch.
   Check that it only relies on files, Maven modules, profiles, compose files, scripts and tools that exist on the
   oldest supported branch, or that it reads the thing it needs from a setting.
3. **Release-specific values.** Hard-coded Java, Python, licence, image tags, DB versions, DTAS versions or test
   suite names belong in `defaults.yml` and a setting, not in `ci.yml`. Changing them in `ci.yml` changes every branch.
4. **Settings.** A new setting needs: the input, the resolver (`resolve`, validation, output line), the commit_parser
   output, the `if:` guard on `!= '[]'`, `defaults.yml`, the list in `setup-release-branch-ci.sh`, and bats tests.
   Changing the shape of a list entry breaks callers that pass the old shape.
5. **Branch scripts.** `scripts/ci/*.sh` and other repository files come from the calling branch, not master.
   A step that calls a script, passes a new argument or env var to it, or expects a new output from it breaks
   branches whose script predates the change.
6. **Secrets and permissions.** A new secret is fine with `secrets: inherit` only if it exists at repo or org level.
   A job that needs a new `permissions:` value fails on release branches until each caller grants it, because a
   called workflow cannot exceed its caller's permissions.
7. **Job outputs.** Values that look like passwords are dropped from job outputs. Keep credentials out of
   `defaults.yml` and the resolver's outputs; map them inside the job instead.
8. **Re-runs.** "Re-run all jobs" on a release branch picks up master's latest CI. "Re-run failed jobs" or a
   single-job re-run, including the auto-retry workflow, reuses the first attempt's version. To try a master CI fix
   on a release branch, re-run all jobs or push a new commit.
9. **Tests.** A change to `.github/ci/` must update `.github/ci/tests/ci-scripts.bats`.

If none of these apply, say that the change is safe for release branches and why, in one sentence.
