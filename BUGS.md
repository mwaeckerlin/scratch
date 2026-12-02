# Bugs

## B1: Concurrent workflow runs overwrite architecture staging tags

Fixed in 1.1.21. Architecture jobs previously pushed shared tags such as `latest-amd64`. A cancelled job could finish its push after a newer job, replacing the image that the newer run verified and joined. The affected run could fail its source-label check.

Staging tags now contain the GitHub run ID and architecture. Selection, Compose deployment, label read-back and the final join use that same name. Retry attempts retain the run ID so a successful architecture remains available. Published version and date tags keep their existing names.

Regression: `tests/workflow-contract.sh`, `staging_tag_carries_the_run_id`, compares selection and resolved Compose images for two different run IDs.

## B2: Source-check fixtures share a Compose project and fixed ports

Fixed in 1.1.21. The contract used `scratch-check` and fixed registry/web ports. Concurrent checkouts could collide or remove another run's fixture during cleanup.

The fixture now uses a checkout-specific project under a lock. Cleanup requires a successful listing and this checkout's owner label on every container, including mixed listings. Docker and the HTTP server allocate free loopback ports by default; explicit port overrides remain supported. Cleanup failures fail the run while retaining an earlier check failure's exit status.

Regressions: `tests/check-stack-ownership.sh` exercises the real helper with a fake Docker command; `tests/check-ports.sh` starts two real owned registry stacks and checks allocation, occupied-port refusal and cleanup. Both run through `npm test`.

## B3: The build job builds the images again after the test

Fixed in 1.1.23. The step «label the images with the sources they are built from» ran after `npm test` and built every image once more with the labels of the record. That build, and every build a test of the calling repository made, resolved the parent images in the registry again: on a fresh runner no parent stands under its name in the local images. When a parent was published during the first build, every later build used the new parent, missed the cache and built the whole image again. `mwaeckerlin/nodejs-build` built for 3h 51min, its test step resolved the newer `mwaeckerlin/build` and compiled Node.js again until the 6h job limit cancelled both architecture jobs (GitHub Actions run 46554193943). The labels could also name another parent than the one the pushed image was built on. Besides, `test:image` of this repository ran `npm run build` before the image contract.

The job now pulls every parent the check recorded by its digest before the build and tags it under its name, so every build of the job takes that parent from the local images and every later build comes from the cache. The one build carries the labels, the images get their architecture tag right after it, and the deploy pushes that tag; a test that builds an image once more replaces only the image name and gets a warning. `test:image` no longer builds.

Regressions: `tests/workflow-contract.sh`, `pull_step_takes_the_recorded_parents`, `parents_are_pulled_before_the_build`, `build_step_builds_once_with_the_labels`, `no_step_after_the_build_builds`, `test_that_built_an_image_once_more_is_named`; `tests/check-contract.sh`, `parent_published_during_the_run_reaches_no_build`, publishes a new parent between the build and the test against a real registry; `tests/pipeline-contract.sh`, `test_reads_built_image`.
