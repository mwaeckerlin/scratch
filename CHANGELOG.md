- 2026-12-16 **1.1.31**
    - The new input `test-evidence` keeps the files a failed test leaves for its diagnosis, such as screenshots: the job whose test failed uploads them as an artifact of the run, kept 14 days; until now they were lost with the runner

- 2026-12-14 **1.1.30**
    - The new input `compose-profiles` publishes the services of the named compose profiles too: they are built, pushed under the architecture tag of the run, tested and joined for every architecture like the other images; until now a service with a profile was not selected, and a deploy script that pushed it anyway published one architecture under a plain tag, the last one to push

- 2026-12-13 **1.1.29**
    - A test job of `test-jobs` that hangs, such as a pull that Docker Hub keeps answering with `429 Too Many Requests`, ends after 20 minutes and fails the run, instead of running until the runner stops it

- 2026-12-13 **1.1.28**
    - The test of a repository gets the read-only token of the run as `GITHUB_TOKEN`, so a test that reads the GitHub API, such as the newest release of a project, is no longer stopped by the limit of 60 anonymous requests per hour per runner address

- 2026-12-12 **1.1.27**
    - The new input `test-jobs` lists test commands that run in jobs of their own per architecture: the job `build` builds and pushes the images under the architecture tag without testing, the job `test` pulls them under their names and runs one command each, and the deploy publishes only after every test job succeeded; each test job shows the free disk space before and after its test; without the input a repository tests in the job `build` as before, and the job `versions` still runs after the deploy

- 2026-12-08 **1.1.26**
    - The matrix of the job `build` sets `fail-fast: false`: a failed amd64 leg no longer cancels the arm64 leg, so a red pipeline shows the result of every architecture, and `deploy` still runs only after every leg succeeded

- 2026-12-08 **1.1.25**
    - Docker Hub answers with `429 Too Many Requests` once an account has used its pulls of six hours: the job `build` logs in before it pulls the parents, every registry lookup of the check, the pull of the recorded parents, the read-back of the pushed images and the lookup before the dated tag repeat a 429 after a backoff, a scheduled check that stays limited decides nothing and fails nothing, and the check prints its number of lookups

- 2026-12-03 **1.1.24**
    - New optional input `pre-build` of the shared workflow: a command of the calling repository that runs before the images are selected and built, in the job `check` and in every job `build`, and exports build arguments through `$GITHUB_ENV`

- 2026-12-01 **1.1.23**
    - The shared workflow builds every image once per architecture and pushes that build: it no longer builds the images a second time after the test to label them, and it pulls the parent images the check recorded before the build, so a parent published during a long build no longer makes a later build of the run start from scratch and run into the job limit of six hours
    - A test that builds an image once more gets a warning in the run; the run still pushes the image of its build
    - `npm test` tests the image of the build and no longer builds it once more

- 2026-12-01 **1.1.22**
    - The version-branch caller example declares `build` only as a dispatch input; the shared workflow reads that input directly. It accepts no `with.build` argument.
    - Publication wording covers every requested architecture, and caller comments distinguish branch groups from runs started by a person.

- 2026-12-01 **1.1.21**
    - The source-check contract uses a checkout-specific Compose project and verifies every container's owner before cleanup; a failed listing or a missing or foreign owner preserves the stack. A checkout lock prevents concurrent mutations.
    - The contract allocates registry and web ports by default, retains explicit port overrides and reports failed cleanup through its exit status.
    - Each workflow run stages its architecture images under its run ID, so a cancelled run cannot overwrite the images another run verifies and publishes. Retry attempts retain the same staging names.
    - A push cancels an earlier pipeline in the same branch group; runs started by a person have their own group. Both caller examples use this configuration.
    - The README retains the production restriction for build images and counts source-check inspection commands separately from registry pull usage.

- 2026-12-01 **1.1.20**
    - Documentation separates runtime image usage, inherited variables and development of the shared publication workflow

- 2026-11-30 **1.1.19**
    - The architecture of the image and of the publishing workflow is documented, with diagrams
    - The job `build`, which runs `npm ci` and the tests of the calling repository, gets a token that only reads the repository, and its checkout leaves no token in `.git/config`: a development dependency could push to the repository with the `contents: write` a caller grants for the job `versions`

- 2026-11-01 **1.1.18**
    - A scheduled run builds an image whose tag of the version in `package.json`, such as `nginx-nc33-v1.1.3`, is not published yet, so every commit with a new version is published within the hour: GitHub replaced the waiting starts with `build=true` of `new-31` to `new-35`, which the job `versions` sent after a push of `new`, by the next start of the scheduled run, and that run compared only the sources and built nothing until a parent changed or the image was `rebuild-days` old

- 2026-11-01 **1.1.17**
    - A rule of `branch-tags` may name `aliases`, further suffixes under which the same image of a branch is published, so the tags a branch published before its suffix changed keep receiving every rebuild

- 2026-10-27 **1.1.16**
    - A published base image keeps its ONBUILD instructions: since 1.1.13 the labels were added with a build of `FROM <image>`, which ran those instructions and left them out of the result, so `mwaeckerlin/ubuntu-base` lost the installation of `PACKAGES` for the images built on it and `mwaeckerlin/scratch`, `very-base`, `ubuntu-scratch` and `ubuntu-very-base` lost the build argument `lang`; the labels now come with a build of the Dockerfile from the cache of the tested build

- 2026-10-26 **1.1.15**
    - A push of the branch `version-base` rebuilds every version branch from the pushed commit: once its deploy is green, the job `versions` runs the command `version-branches` and starts the workflow with `build=true` on every branch it moved, so each major version publishes the version just pushed
    - A start with `build=true` builds without the source check

- 2026-10-24 **1.1.14**
    - A git repository that `ADD` takes, such as `https://github.com/mwaeckerlin/ai-agent-skills.git#master:skills`, is compared by the commit of its reference; the hourly check compared the `ETag` of its page on GitHub, which changes on every request, and so built hermes and openclaw every hour

- 2026-10-24 **1.1.13**
    - The published image carries the record of its sources also where a test builds the image once more through a compose file of its own, as the end to end tests of nginx do; until now the hourly check of such a repository found no record of the parents and built every hour
    - The age of the published image comes from its label `org.mwaeckerlin.built`, written at the build
    - A run whose pushed image lacks the record of its sources fails, so the error shows in the run that causes it

- 2026-10-23 **1.1.12**
    - The published image carries the record of its sources also where the tests build the image once more, so the hourly check no longer builds every time; the check names the labels it finds on the published image

- 2026-10-22 **1.1.11**
    - A scheduled run builds only when a parent image or a download of an image changed, or when the published image is a week old, and prints why; every image records the sources it was built from, so the run can check every hour without building in vain
    - Every scheduled run enables its own workflow through the GitHub API against the disabling of scheduled workflows after 60 days without activity; whether that resets the 60 days, GitHub does not document; callers grant `actions: write` for it

- 2026-10-21 **1.1.10**
    - Before a build overwrites a tag, the image it replaces gets the tag with the day it was built, so an earlier version stays reachable for a revert also where it was published without a date

- 2026-10-21 **1.1.9**
    - The workflow, its documentation and its contract name no repository that builds on this one; every caller names its own rules

- 2026-10-21 **1.1.8**
    - The examples of the documentation and of the workflow contract name no image of another repository

- 2026-10-21 **1.1.7**
    - A rule of `branch-tags` may put a prefix before the version, so branch `2.x` publishes `app-2-v2.1.0`, the form of its git tags

- 2026-10-21 **1.1.6**
    - The input `ref` builds a git tag of a released version, a `tag` rule of `branch-tags` gives its suffix, and the weekly run rebuilds every such git tag, so a released version gets the security fixes of its base images

- 2026-09-26 **1.1.5**
    - The documentation of `free-disk` gives the measured disk space of the runners in place of an outdated size

- 2026-09-26 **1.1.4**
    - The shared workflow checks out the submodules too, so a test that builds an image from a submodule runs in the pipeline as it does locally

- 2026-09-26 **1.1.3**
    - The shared workflow starts in every repository again: a repository whose workflow token may only read ended every run at start, because the weekly job asked for rights of its own even where it never runs; the rights now come from the caller only

- 2026-09-26 **1.1.2**
    - The image is published for amd64 and arm64 under one tag, built and published automatically on every change and every week
    - Every image is published under its tag, the date of the build, and the version with and without the date, so every rebuild stays addressable; repositories with version branches build and publish every version, also in the weekly rebuild
    - One shared build, test and deploy workflow for every image of the family, documented in the README: an image reaches Docker Hub only when its build, its tests and its deploy succeeded on every architecture
    - The documentation names mwaeckerlin/ubuntu-scratch as the final stage for software built on Ubuntu

- 2026-07-17 **1.1.1**
    - Documentation now states the image's role explicitly: runtime base for the final stage of multi-stage builds, in contrast to the build-only images that must never run in production
    - Image build no longer emits warnings (modernized instruction format)

- 2026-07-14 **1.1.0**
    - The shipped image is now automatically verified to contain no shell and no scripting language — an attacker who reaches code execution in the container finds no tool to pivot with
