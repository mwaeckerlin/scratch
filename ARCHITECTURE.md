# Architecture of mwaeckerlin/scratch

- **Reader:** maintainers of this repository, authors of images built on it and of repositories that publish with its workflow
- **Content:** the runtime base image and the reusable publishing workflow, as built

## 1. Introduction and Goals

### 1.1 Requirements Overview

A service image author compiles the application in a build stage and copies its executable and required libraries into a final stage on `mwaeckerlin/scratch`. That base supplies the unprivileged user `somebody` and the family's environment variables. The repository's `.github/workflows/docker.yml` calls the reusable workflow, which builds, tests and publishes amd64 and arm64 images on the [image registry](#image-registry). [FEATURES.md](FEATURES.md) lists the supported behaviour.

### 1.2 Quality Goals

1. **Headless:** the base contains no shell, interpreter or package manager; a derived image supplies its runtime files.
2. **Unprivileged:** every derived image starts as `somebody` without a line of its own.
3. **One publishing path:** every image repository of the family builds, tests, tags and publishes by the same rules.

### 1.3 Stakeholders

- **Image author:** writes the final stage on this image and calls the workflow.
- **Operator:** pulls the images for amd64 or arm64 and addresses a build by date or version.

## 2. Architecture Constraints

### 2.1 Technical Constraints

- The final stage is the empty image `scratch`; the users are created in a stage on the [base distribution](#base-distribution), which is the only foreign image of the build.
- Base images stay unpinned (`latest`); a new parent reaches every child through the hourly source check.
- The workflow runs on the [CI service](#ci-service) with one native runner per architecture, without emulation.

### 2.2 Organisational Constraints

- An authenticated Personal account of the [image registry](#image-registry) has 200 pulls per six hours. Manifest GET requests count towards that rate limit; HEAD requests do not ([Docker Hub pull usage and limits](https://docs.docker.com/docker-hub/usage/pulls/)). The source check reads registry metadata on the runners of the [CI service](#ci-service), authenticated with the Docker Hub token.

## 3. Context and Scope

### 3.1 Business Context

Derived images select this base with `FROM`. Their repositories call `uses: mwaeckerlin/scratch/.github/workflows/docker-image.yml@master`; the workflow reads each caller's Compose file, version and inputs to select and publish its images.

### 3.2 Technical Context

The build reads the root file system of the [base distribution](#base-distribution) image. The workflow reads the compose file and `package.json` of the calling repository, logs in to the [image registry](#image-registry) with the secret `DOCKERHUB_TOKEN`, and writes the image tags there.

## 4. Solution Strategy

- The users and groups are created with the tools of the [base distribution](#base-distribution) in a stage that is thrown away; the final image receives only `/etc/passwd`, `/etc/group` and the two home directories.
- Package commands and user names are variables, such as `PKG_INSTALL`, `RUN_USER` and `ALLOW_USER` (complete list in [FEATURES.md](FEATURES.md) F3), so a child image never writes them out.
- The workflow derives everything it publishes from the compose file of the caller: every service with `build` and `image` is one image.

## 5. Building Block View

### 5.1 Whitebox Overall System

![Building blocks](building-blocks.svg)

<details>
<summary>PlantUML source</summary>

```plantuml
@startuml building-blocks
left to right direction
package "mwaeckerlin" {
  package "Image mwaeckerlin/scratch" {
    [environment] as env
    [user] as user
    [production] as prod
  }
  package "Workflow docker-image.yml" {
    [check] as check
    [build] as build
    [test] as test
    [deploy] as deploy
  }
}
package "Base distribution" [[#base-distribution]] {
  [distribution image] as alpine
}
package "Image registry" [[#image-registry]] {
  [image tags] as tags
}
alpine --> user : root file system
env --> user
env --> prod
user --> prod : passwd, group, homes
check --> build : sources changed
build --> deploy : architecture tags
build --> test : architecture tags, with test-jobs
test --> deploy : tests passed
deploy --> tags : all tags
@enduml
```

</details>

### 5.2 Image Stages

| Stage | Content |
| --- | --- |
| `environment` | `FROM scratch`, the build argument `lang` and every variable of the family |
| `user` | `environment` with the root file system of the [base distribution](#base-distribution); creates the group `shared-access` (500), the users `somebody` and `coder` with their groups |
| `production` | `environment` with `/etc/passwd`, `/etc/group`, `/home/somebody`, `/home/coder`; `USER somebody`; `ONBUILD ARG lang` and `ONBUILD ENV LANG` |

### 5.3 Workflow Jobs

| Job | Task |
| --- | --- |
| `check` | selects the images and tags, enables the scheduled workflow, decides whether a source changed |
| `build` | per architecture: pulls the recorded parents, one `docker compose build` with the labels of the sources, `npm test` unless `test-jobs` names the tests, `npm run deploy` under an architecture tag, reads the labels back |
| `test` | only with `test-jobs`, per architecture and command: pulls the images under the architecture tag, tags them under their names and runs the command |
| `deploy` | after every leg of `build` and of `test`: keeps the replaced image under its build day, joins the architecture tags into every tag |
| `versions` | after a push of `version-base`, regenerates the version branches and starts their builds |
| `branches` | in the scheduled run, starts the workflow on every version branch and git tag a rule names |

## 6. Runtime View

### 6.1 Build of a Derived Image

1. `FROM mwaeckerlin/scratch` runs the `ONBUILD` instructions: `ARG lang`, then `ENV LANG=${lang:-${LANG}}`.
2. The derived Dockerfile copies its artefacts from its build stage, using `${RUN_USER}` and `${RUN_HOME}`.
3. The container starts as `somebody`; it has no shell, so `docker exec <container> sh` fails.

### 6.2 Publishing Run

1. A push, a manual start or a git tag release builds at once; a scheduled run first lets `check` compare the parent digests, the downloads and the age with the labels of the published image; `check` also starts the build while the tag of the version in `package.json` is not published.
2. `build` runs on both runners, tests, and pushes `<tag>-run<run-id>-amd64` and `<tag>-run<run-id>-arm64`. The same run ID is used across retry attempts, so a retry can reuse an architecture that already passed. A different run cannot replace these staging images.
3. Only when every architecture is green, `deploy` writes `latest`, `YYYYMMDD`, `<version>` and `<version>-YYYYMMDD`.

## 7. Deployment View

### 7.1 Publishing Infrastructure

![Deployment](deployment.svg)

<details>
<summary>PlantUML source</summary>

```plantuml
@startuml deployment
left to right direction
node "CI service" [[#ci-service]] {
  node "runner ubuntu-24.04" as amd
  node "runner ubuntu-24.04-arm" as arm
  node "runner deploy" as join
}
node "Image registry" [[#image-registry]] {
  artifact "<tag>-run<run-id>-amd64" as ta
  artifact "<tag>-run<run-id>-arm64" as tr
  artifact "latest, YYYYMMDD, version" as all
}
amd --> ta : push
arm --> tr : push
join --> all : join architectures
@enduml
```

</details>

The image itself has no deployment of its own: it is pulled as the parent of every final stage.

## 8. Cross-cutting Concepts

### 8.1 Users and Ids

`somebody` has uid 100 and gid 1000, `coder` uid 101 and gid 1001; a build image that uses the same ids hands its files to the final stage with their owner. The group `shared-access` has the fixed id 500 for volumes shared between containers.

### 8.2 Source Labels

Every published image carries `org.mwaeckerlin.parents`, `org.mwaeckerlin.downloads` and `org.mwaeckerlin.built`; the next scheduled check reads them from the [image registry](#image-registry).

### 8.3 Tags

The tag scheme of [FEATURES.md](FEATURES.md) F8 to F11 holds for every caller; a caller with version branches adds a suffix with `branch-tags`.

## 9. Architecture Decisions

### 9.1 Users from a Throwaway Stage

The final image takes only the account files of the `user` stage, so no binary of the [base distribution](#base-distribution) reaches it.

### 9.2 Shared Workflow

The build and publishing rules live once, in `docker-image.yml`; a caller is a short file and carries its own deviations in `with:`.

### 9.3 Labels on the Image Configuration

The labels come with the one build of the images, from a compose file of the step, because a later build `FROM <image>` would run the `ONBUILD` instructions and leave them out of the result.

### 9.4 One Build per Job

The job `build` builds the images once and pushes the result of that build. Before it, the job pulls the parents the check recorded and tags them under their names, because Docker takes a parent from the local images before it asks the registry: every later build of the job, such as a build by the test of a repository, then uses the same parent and the cache of the first build. Without it, a parent published during a build of several hours made the next build of the job resolve the new parent, miss the cache and build everything again, until the job limit of six hours ended the run.

## 10. Quality Requirements

### 10.1 Quality Scenarios

| Scenario | Measure |
| --- | --- |
| An interpreter is started in the base image | `tests/image-contract.sh`: no `sh`, `bash`, `busybox`, `perl` |
| A child image is built without a `USER` line | `tests/config-contract.sh`: the image runs as `somebody` |
| A parent image changes | `tests/check-contract.sh`: the scheduled check builds and names the source |
| An architecture fails | `tests/workflow-contract.sh`: no published tag changes |

## 11. Risks and Technical Debt

### 11.1 Risks

- The [CI service](#ci-service) disables scheduled workflows after 60 days without activity; whether the keep-alive call resets that period is not documented by the provider.
- Installed packages are not compared one by one; the rebuild after `rebuild-days` (default 7) covers them.

## 12. Glossary

### 12.1 Terms

| Term | Definition |
| --- | --- |
| <a id="final-stage"></a>Final stage | the last `FROM` of a multi-stage Dockerfile, the image that is published |
| <a id="architecture-tag"></a>Architecture tag | `<tag>-run<run-id>-amd64` or `<tag>-run<run-id>-arm64`, pushed by one runner before the join; retained after publication |

### 12.2 External Functions

| Logical designation | Description | Company in the UK | Company in Switzerland |
| --- | --- | --- | --- |
| <a id="image-registry"></a>Image registry | stores and serves the published images, Docker Hub | Docker, Inc. (USA) | Docker, Inc. (USA) |
| <a id="ci-service"></a>CI service | runs the workflow on native amd64 and arm64 runners, GitHub Actions | GitHub, Inc. (USA) | GitHub, Inc. (USA) |
| <a id="base-distribution"></a>Base distribution | Linux distribution on musl whose image provides the tools to create the users, Alpine Linux | Alpine Linux project (community) | Alpine Linux project (community) |
