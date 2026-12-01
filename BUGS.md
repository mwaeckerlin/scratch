# Bugs

## B1: Concurrent workflow runs overwrite architecture staging tags

Fixed in 1.1.21. Architecture jobs previously pushed shared tags such as `latest-amd64`. A cancelled job could finish its push after a newer job, replacing the image that the newer run verified and joined. The affected run could fail its source-label check.

Staging tags now contain the GitHub run ID and architecture. Selection, Compose deployment, label read-back and the final join use that same name. Retry attempts retain the run ID so a successful architecture remains available. Published version and date tags keep their existing names.

Regression: `tests/workflow-contract.sh`, `staging_tag_carries_the_run_id`, compares selection and resolved Compose images for two different run IDs.

## B2: Source-check fixtures share a Compose project and fixed ports

Fixed in 1.1.21. The contract used `scratch-check` and fixed registry/web ports. Concurrent checkouts could collide or remove another run's fixture during cleanup.

The fixture now uses a checkout-specific project under a lock. Cleanup requires a successful listing and this checkout's owner label on every container, including mixed listings. Docker and the HTTP server allocate free loopback ports by default; explicit port overrides remain supported. Cleanup failures fail the run while retaining an earlier check failure's exit status.

Regressions: `tests/check-stack-ownership.sh` exercises the real helper with a fake Docker command; `tests/check-ports.sh` starts two real owned registry stacks and checks allocation, occupied-port refusal and cleanup. Both run through `npm test`.
