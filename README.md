# Shell-free runtime base

**Start production images with an unprivileged user and add only their runtime files.**

`mwaeckerlin/scratch` provides the users, groups, home directories and environment variables shared by the mwaeckerlin image family. It starts from Docker's empty `scratch` image and contains no shell, package manager or application tools. A derived image supplies its executable and every library it needs.

An earlier build was recorded at approximately 2.06kB. Image size varies between builds and architectures.

## Image authors

Use this **runtime base** for the final stage of a multi-stage build. It sets `USER` to `${RUN_USER}`, so derived images inherit the unprivileged user `somebody`.

Build the application in [mwaeckerlin/very-base](https://github.com/mwaeckerlin/very-base), [mwaeckerlin/build](https://github.com/mwaeckerlin/build) or [mwaeckerlin/nodejs-build](https://github.com/mwaeckerlin/nodejs-build). **These are build-only images and must never run in production.** Copy only the required runtime files into the final stage.

For software built on Ubuntu, whose runtime artifacts need glibc, use [mwaeckerlin/ubuntu-scratch](https://github.com/mwaeckerlin/ubuntu-scratch) as the final stage instead: the same users with the same ids, the same variables, with the package commands of `apt`.

### Build arguments

- `lang` to set language, defaults to `en_US.UTF-8`

### Environment variables

Derived images reference these variables to share the family's users and package commands. Keep their names and values consistent with the base image.

#### Runtime user

Use these variables for user name, group and home:

- `RUN_USER`: set to `somebody`
- `RUN_GROUP`: set to `somebody`
- `RUN_HOME`: set to `/home/somebody`

If you need to share data on volumes between containers, and if you therefore must have a predefined group id, then use the following:

  - `SHARED_GROUP_NAME`: set to `shared-access`
  - `SHARED_GROUP_ID`: set to `500`

#### Build helpers

Use these variables in `RUN` commands in your docker file. E.g. install package `gcc` (the GNU Compiler Collection) using: `RUN $PKG_INSTALL gcc`, or give the run user access to path `/target`: `RUN $ALLOW_USER /target`

  - `PKG_INSTALL`: set to `apk add --no-cache --clean-protected -u`
  - `PKG_REMOVE`: set to `apk del --no-cache --purge`
  - `PKG_SEARCH`: set to `apk search --no-cache`
  - `PKG_CLEANUP1`: set to `apk del --no-cache busybox alpine-baselayout`
  - `PKG_CLEANUP2`: set to `apk del --no-cache --purge apk-tools zlib alpine-keys`
  - `ALLOW_USER`: give access to a path to `$RUN_USER`, set to `chown -R ${RUN_USER}:${RUN_GROUP}`
  - `ALLOW_BUILD`: give access to a path to `$BUILD_USER`, set to `chown -R ${BUILD_USER}:${BUILD_GROUP}`

See [mwaeckerlin/nodejs-build](https://github.com/mwaeckerlin/nodejs-build) for an example of a build image.

Use these variables for user name, group and home at build time, use `$RUN_USER` at run time:

  - `BUILD_USER`: set to `coder`
  - `BUILD_GROUP`: set to `coder`
  - `BUILD_HOME`: set to `/home/coder`

Internally used system variables:

  - `LANG`: set to build argument `${lang}`, normally set to `en_US.UTF-8`
  - `PS1`: coloured shell prompt containing the user, container name, host and working directory; used by build images that add a shell

## Development

```sh
npm run build
npm test
```

[FEATURES.md](FEATURES.md) lists the supported behaviour, [TESTS.md](TESTS.md) maps it to tests, and [ARCHITECTURE.md](ARCHITECTURE.md) describes the image and publication workflow. `npm run build:doc` renders the architecture diagrams with PlantUML.

### Publishing on Docker Hub

Every image repository of the family builds and publishes its images with the reusable GitHub Actions workflow [`.github/workflows/docker-image.yml`](.github/workflows/docker-image.yml) of this repository. On every push to the default branch, on a manual start, and in an hourly scheduled run when a source of the images changed (see [Source check](#source-check)), it:

1. builds every service of `docker-compose.yml` that has both `build` and `image` once, with `docker compose build`, on the parent images the check recorded and labelled with the sources they are built from (see [Source check](#source-check)); a service whose build context lies in a git submodule is left to the submodule's own repository
2. does this on a native runner per architecture, `linux/amd64` on `ubuntu-24.04` and `linux/arm64` on `ubuntu-24.04-arm`, without emulation
3. runs `npm ci` where a `package-lock.json` exists, then `npm test`, which tests the images of that build; a test that builds an image once more gets a warning, and the run pushes the image of the build all the same
4. runs `npm run deploy` with a compose override that names the architecture images `mwaeckerlin/x:latest-run<run-id>-amd64` and `mwaeckerlin/x:latest-run<run-id>-arm64`; each run has its own staging tags, so a cancelled run cannot overwrite the next run's images
5. joins those images into the published tags after every requested architecture passes; Docker pulls the variant for the host, and the staging tags remain on Docker Hub

#### Tags

Every image is published under its tag, the date of the build (UTC) and, where `package.json` carries a version, the version with and without the date, so a rebuild of the same version stays addressable:

| Compose image | Published tags |
| --- | --- |
| `mwaeckerlin/x` | `latest`, `20260926`, `1.3.2`, `1.3.2-20260926` |
| `mwaeckerlin/x:inotify` | `inotify`, `inotify-20260926`, `inotify-1.3.2`, `inotify-1.3.2-20260926` |

Before the new image takes a tag, the image that carried it gets the same tag with the day it was built, `20180304` for `latest` and `inotify-20180304` for `inotify`, unless such a tag already exists. An image published before the date tags existed stays reachable for a revert.

A repository that builds several versions from branches names its branches in `branch-tags`: the first rule whose `branch` (a Python regular expression, matched in full) fits the branch name appends its `suffix` to every tag. With the rules `[{"branch": "new-([0-9]+)", "suffix": "-\\1"}, {"branch": "new", "suffix": ""}]`, branch `new-33` publishes `nginx-33`, `nginx-33-20260926`, `nginx-33-1.1.2` and `nginx-33-1.1.2-20260926`. GitHub starts scheduled runs on the default branch only, so there the job `branches` starts the workflow `docker.yml` on every other branch a rule names; the hourly check thereby reaches every version.

Every step must succeed: a failed build, test or push stops the run, and the plain tag keeps the last version that passed on every architecture. A repository that builds nothing of its own fails the run with an error.

Every image repository therefore carries the npm scripts `test` and `deploy`. `deploy` is `docker compose push`, or `docker compose push <service> …` with the own services where the compose file also starts foreign images; run on its own, it pushes the image of the machine it runs on.

#### Caller configuration

Each repository carries this file as `.github/workflows/docker.yml`:

```yaml
name: docker

on:
  push:
    branches: [master]
  schedule:
    - cron: "17 * * * *"
  workflow_dispatch:

# Branch runs share a group; each run started by a person has its own group.
# A push cancels an earlier running pipeline in its branch group.
concurrency:
  group: docker-${{ github.ref_name }}${{ github.event_name == 'workflow_dispatch' && github.actor != 'github-actions[bot]' && format('-manual-{0}', github.run_id) || '' }}
  cancel-in-progress: ${{ github.event_name == 'push' }}

jobs:
  docker:
    uses: mwaeckerlin/scratch/.github/workflows/docker-image.yml@master
    permissions:
      actions: write
      contents: read
    secrets: inherit
```

Pushes cancel an earlier running pipeline in the same branch group. Scheduled runs and builds dispatched by `github-actions[bot]` share that group and leave its running pipeline active. Each run started by a person through `workflow_dispatch` has a separate group containing its run ID, so a push cannot cancel it. GitHub keeps one running and one pending run per group; a new pending run replaces the previous pending run.

`actions: write` lets the scheduled run enable the workflow `docker.yml` of the repository through the GitHub API (see [Keep-alive](#keep-alive)); without it the run leaves a warning and builds as before.

The job `build` runs `npm ci` and the test of the repository, which execute third-party code, and so does the job `test` with `test-jobs`. Whatever the caller grants, those jobs get a token that only reads the repository, and their checkout leaves no token in `.git/config`, so no development dependency can push to the repository.

Every job `test` ends after 20 minutes (`timeout-minutes: 20`) and fails the run, so a pull that Docker Hub keeps limiting, or a test that hangs, stops there. A test job is meant to finish in 15 minutes; a repository whose test command takes longer splits it into several commands of `test-jobs`. The job `build` has no such limit yet.

The step that runs `test`, and with `test-jobs` the step that runs each command, gets this read-only token in the environment variable `GITHUB_TOKEN`. A test that reads the GitHub API, such as the newest release of a project at `https://api.github.com/repos/<owner>/<repo>/releases/latest`, sends it as `Authorization: Bearer $GITHUB_TOKEN`, and GitHub then allows 1000 requests per hour per repository instead of 60 per hour per runner address, above which it answers 403 or 429 and the test fails. The token expires when the job ends; no other step, `npm ci` included, gets it.

Every repository uses the same hourly schedule. The scheduled run builds only when a source changed, so no repository needs a clock time after the images it is built on: a child sees a new parent image within the hour after the parent's run published it, and a chain of seven levels is through in about seven to eight hours.

A repository that deviates adds a `with:` block:

```yaml
    with:
      test: npm test
      architectures: '["amd64"]'
      free-disk: true
```

- `test`: command that tests the built images; the run stops before the push when it fails; default: `npm test`, empty for none
- `test-jobs`: JSON list of test commands for a repository whose tests make one job too long, such as `'["npm run test:contracts", "npm run test:e2e:image"]'`; default: `[]`, and an empty value means the same. A value that is no JSON list of commands fails the job `check`. With a list, the job `build` builds the images and pushes them under the architecture tag without running `test`, and the job `test` runs every command in a job of its own per architecture: it pulls the pushed images under the names of the compose file, runs `npm ci` where a `package-lock.json` exists, then the command. The job `deploy` publishes only after every leg of `build` and every test job succeeded. The architecture tags of a failed run stay on Docker Hub, as every run's do. A test job frees no disk space; it builds nothing but what its command builds
- `test-evidence`: path or glob, relative to the root of the checkout, of the files a failed test leaves for its diagnosis, such as `test-output/**/screenshots/`; default: empty, and nothing is uploaded. When a step of a job `build` that runs `test`, or of a job `test`, fails, the step after the test uploads these files with `actions/upload-artifact` as the artifact `test-evidence-<architecture>-<job index>-<attempt>` of the run, where the run page lists it for download for 14 days. A path that matches no file fails nothing. Files below a directory whose name starts with a dot are included, so the path names test output only: everyone who can read the run can download the artifact
- `compose-profiles`: compose profiles, separated by commas, such as `appapi`, whose services are selected, built, tested and published like the services without a profile; the jobs `check`, `build` and `test` set it as `COMPOSE_PROFILES`, so `npm run deploy` and every test command see the profiles too; default: empty, and a service with a profile is not published
- `architectures`: JSON list of the architectures; default: `["amd64", "arm64"]`
- `branch-tags`: JSON list of `{"branch": <regex>, "suffix": <template>}` for repositories with version branches; default: `[]`. Such a caller also runs on those branches and grants the job `branches` `actions: write`:

  ```yaml
  on:
    push:
      branches: [master, new, "new-*"]
    schedule:
      - cron: "17 * * * *"
    workflow_dispatch:

  concurrency:
    group: docker-${{ github.ref_name }}${{ github.event_name == 'workflow_dispatch' && github.actor != 'github-actions[bot]' && format('-manual-{0}', github.run_id) || '' }}
    cancel-in-progress: ${{ github.event_name == 'push' }}

  jobs:
    docker:
      uses: mwaeckerlin/scratch/.github/workflows/docker-image.yml@master
      permissions:
        actions: write
        contents: read
      with:
        branch-tags: '[{"branch": "new-([0-9]+)", "suffix": "-\\1"}, {"branch": "new", "suffix": ""}]'
      secrets: inherit
  ```

  The same file stands on every one of those branches, and the scheduled run of the default branch starts the others.

  A rule may carry `"aliases"`, a list of further suffixes under which the same image is published, for the names a branch published before its suffix changed: branch `new-33` with `{"branch": "new-([0-9]+)", "suffix": "-nc\\1", "aliases": ["-\\1"]}` publishes `nginx-nc33` and `nginx-33`, each with the date and the version, from one build.

  A rule may carry `"version": "v"`, which puts `v` before the version: branch `2.x` with `{"branch": "([0-9]+)\\.x", "suffix": "-\\1", "version": "v"}` publishes `app-2-v2.1.0`. A rule with `tag` in place of `branch` names git tags of released versions: with `{"tag": "([0-9]+-v[0-9.]+)", "suffix": "-\\1"}`, the input `ref: 2-v2.0.5` builds that git tag and publishes `app-2-v2.0.5` and `app-2-v2.0.5-20261021`, without the version of `package.json`, because the git tag is the version. The scheduled run starts `docker.yml` of the default branch with `ref` for every git tag such a rule names, so the caller passes its own dispatch input `ref` on. A git tag older than the `deploy` script is pushed with `docker compose push` of its services.
- `ref`: git tag to build in place of the branch that started the run; default: empty
- `free-disk`: removes the preinstalled SDKs of the runner (.NET, Android, Haskell, the tool cache) and the preloaded Docker images before the build; measured on 2026-09-26, the runners have a 145GB root with 87GB (amd64) and 108GB (arm64) free, and the clean-up raises that to 114GB and 123GB; default: `false`
- `rebuild-days`: a scheduled run builds an image whose sources are unchanged once it is this many days old; default: `7`
- `pre-build`: a command of the repository, run with `bash -e -c` in the root of the checkout, that runs after the checkout and before the images are selected and built, in the job `check`, in every job `build` and in every job `test`; it may append lines `NAME=value` to the file `$GITHUB_ENV`, which every later step of that job reads, so a compose file can take a build argument from the environment with `args: [NAME]`. A failing command fails the job. It runs before the login to Docker Hub, and a value that a later step sets in its own `env`, such as `ARCH`, wins over the exported one. Use it for a build argument that follows from something known only when the build runs, such as the newest base image a download accepts; default: empty, and no step runs
- `version-base` and `version-branches`: a push of the branch `version-base` also rebuilds every version branch from the pushed commit, so each major version publishes the version just pushed; default: empty for both. Once the deploy of the push is green, the job `versions` checks out the pushed commit with its history and runs the command `version-branches` with the environment variable `BASE_COMMIT`, the pushed commit. The command creates every version branch from it (`git checkout -B new-33 "$BASE_COMMIT"`), changes what differs per version and force-pushes the branch. A push with the token of the workflow starts no workflow, so the job then starts `docker.yml` on every branch the command moved and a rule of `branch-tags` names, with the input `build=true`, which builds without the source check. The caller declares that input and grants `contents: write` for the push:

  ```yaml
  on:
    workflow_dispatch:
      inputs:
        build:
          description: build without the source check
          type: boolean
          default: false

  jobs:
    docker:
      uses: mwaeckerlin/scratch/.github/workflows/docker-image.yml@master
      permissions:
        actions: write
        contents: write
      with:
        version-base: new
        version-branches: ./create-branches.sh
  ```

#### Source check

A push, a manual start, a start with `build=true` and a git tag release always build. A scheduled run, and a run the scheduled run starts on a version branch or for a git tag, first runs the job `check`, which compares the sources of the images with what the published images were built from, prints every difference, and starts the build only where one exists:

| Source | What the check compares |
| --- | --- |
| Parent image | the digest of every image a Dockerfile of the compose file names in `FROM` or `COPY --from`, with the defaults of a global `ARG` and the `args` of the compose file filled in; stage names, `scratch` and the images the compose file builds itself are no parents |
| Download | every literal address in `ADD` and in a `RUN` that calls `wget` or `curl`: an address below `/releases/latest`, the form of GitHub, by the release the redirect names; a git repository, `<address>.git#<reference>:<directory>` as `ADD` takes it, by the commit `git ls-remote` names for the reference, because the page of a repository on GitHub answers with another `ETag` on every request; any other address by the `ETag` or `Last-Modified` of a HEAD request |
| Age | the published image is rebuilt once it is `rebuild-days` old |
| Published image | an image that is not published yet, or was published without a record of its sources, is built |
| Version | an image whose tag of the version in `package.json`, such as `nginx-nc33-v1.1.3`, is not published yet is built, so every commit with a new version is published, also where GitHub replaced its waiting start with `build=true` by a later start of the scheduled run |

Packages that `apk`, `apt`, `npm`, `pip` or `composer` install are not compared one by one: the final images carry no package database, the `docker compose build` of the workflow writes no SBOM attestation, and the build stages that do carry the database are not reachable from the workflow. The build after `rebuild-days` covers them, and so it covers an address that a `RUN` assembles in shell code, which the check names in its output.

Each build records its sources as the image labels `org.mwaeckerlin.parents` and `org.mwaeckerlin.downloads`, JSON objects from parent to digest and from address to version. The workflow sets them in its one build of the images, with the labels in a compose file of its own, so the ONBUILD instructions of a base image stay in it, and writes the time of the build as `org.mwaeckerlin.built`, because a build from the cache keeps the creation time of the layers it already held. Before that build it pulls every parent image the check recorded, by the digest it recorded, and tags it under the name the Dockerfile gives it. Docker takes a parent from the local images before it asks the registry, so every build of the job uses that parent, also a build by the test, and a parent published while the job runs neither misses the cache nor makes the labels name another parent than the one the image is built on. Right after the build, the workflow tags every image with its architecture tag, which the deploy pushes: a test that builds an image once more, with `npm run build` or through a compose file of its own such as `tests/e2e/docker-compose.yml`, replaces the image name, gets a warning, and the deploy pushes the image of the build. After the push, the workflow reads every pushed image back from the registry and fails the run when it lacks these labels, which happens when a deploy script builds the images once more. The check reads the labels from the image configuration of the first platform of the published image, takes the age from `org.mwaeckerlin.built` and, on an image without it, from the creation time, and prints the label names it finds there. Annotations of the published index cannot carry them: `docker buildx imagetools create` joins images that `docker compose push` pushed in the Docker media types into a Docker manifest list, which has no annotations, and drops them without an error.

The `check` job uses `docker buildx imagetools inspect` for registry metadata and authenticates with `DOCKERHUB_TOKEN`. It inspects each distinct parent once. Scheduled source checks also inspect each published image twice to read its manifest and first platform's configuration, then inspect each version tag once. Pushes and other unconditional builds inspect only the parents in this job. The later `build` and `deploy` jobs make additional inspections. These are command counts; the number of registry requests depends on Buildx and the manifest type. Docker Hub counts a manifest GET towards the pull rate limit; a HEAD request does not count ([pull usage and limits](https://docs.docker.com/docker-hub/usage/pulls/)). An authenticated Personal account has 200 pulls per six hours. Authenticated Pro, Team and Business accounts have no pull rate limit; fair use and the separate abuse rate limit still apply ([Docker Hub usage and limits](https://docs.docker.com/docker-hub/usage/)). Every job that asks the registry logs in first, and the check prints the number of lookups it made. A lookup answered with `429 Too Many Requests` is repeated after 15 and 45 seconds. A scheduled check that stays limited decides nothing: it builds nothing and does not fail, and the next scheduled run decides. A check that always builds (push, manual start) goes on and leaves the parent it could not look up out of the record of the sources, so the next scheduled check builds once more. The pull of the recorded parents, the read-back of the pushed images and the lookup before the dated tag are repeated after 15, 45 and 120 seconds and then fail the run, because an answer that never came proves nothing.

#### Keep-alive

GitHub disables the scheduled workflows of a public repository after 60 days without repository activity ([Disabling and enabling a workflow](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/disable-and-enable-workflows)). A push counts as activity. Each scheduled run enables its own calling workflow with `gh api -X PUT repos/<owner>/<repository>/actions/workflows/docker.yml/enable`, which needs the `actions: write` the caller grants. GitHub does not document whether this call resets the inactivity period. A workflow that has already been disabled can be enabled with `gh workflow enable docker.yml --repo <owner>/<repository>`.

#### Setup

Docker Hub and GitHub need one access token, stored in every image repository:

1. In [Docker Home](https://app.docker.com), open the avatar menu, then «Account settings», «Personal access tokens» and «Generate new token». Select repository permission «Repo Read & Write» and generate the token ([token instructions](https://docs.docker.com/security/access-tokens/personal-access-tokens/), [permissions](https://docs.docker.com/security/access-tokens/reference/)).
2. Store it as the secret `DOCKERHUB_TOKEN` in every repository. With the GitHub CLI, the token is read once, without echo, and never appears on a command line:

   ```bash
   read -rs DOCKERHUB_TOKEN
   for repo in scratch very-base build; do printf %s "$DOCKERHUB_TOKEN" | gh secret set DOCKERHUB_TOKEN --repo mwaeckerlin/$repo; done
   ```

   In the web interface: repository → «Settings» → «Secrets and variables» → «Actions» → «New repository secret».
3. The Docker Hub user is the GitHub owner of the repository. Where it differs, set the repository variable `DOCKERHUB_USERNAME`.

The [standard GitHub-hosted runners](https://docs.github.com/en/actions/reference/runners/github-hosted-runners), including arm64, are free for public repositories.
