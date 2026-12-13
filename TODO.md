# Open Tasks

One line per task, newest on top: date, status, who asked. An entry is removed when the task is implemented, entered in [FEATURES.md](FEATURES.md), tested green and entered in [TESTS.md](TESTS.md).

## Maintainer orders

Nothing open.

## From other sessions

- 2026-12-13, open, development/coder/ai: `timeout-minutes: 20` on the build job, once the callers whose build job runs over 20 minutes are split; longest successful build leg in the last three push runs, measured 2026-12-13: nodejs-build 92.8–279.1 min, todo 143.7–168.5 min, open-webui 40.7–50.5 min, vistapool-ui 26.1–34.1 min (one run), maestro 15.7–26.2 min, parliament-winterthur-tool 17.0–25.8 min, openclaw 17.9–25.3 min (build still runs every test, `test-jobs` not yet committed); between 15 and 20 min: hermes 16.7–19.7 min and opencode 15.5–17.3 min (both build with every test, `test-jobs` not yet committed), sandbox-base 17.0 min (one leg); not measured: nextcloud (no successful build in its newest 80 completed runs), n8n (no GitHub remote).
- 2026-12-01, in progress, session mwaeckerlin: B3, the build job builds the images a second time after the test and every later build resolves the parents again; workflow and check contracts, then commit, push and pipeline of scratch and of its callers.
