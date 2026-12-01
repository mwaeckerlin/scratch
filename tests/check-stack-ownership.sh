#!/usr/bin/env bash
# Ownership contract of tests/check-stack.sh and of tests/check-contract.sh, with
# a fake `docker` first in PATH: the stack of the check contract is changed only
# when its containers were listed and every one carries this checkout's owner
# label, and only while the lock of the stack is free. The fake docker records
# its calls; no stack is started.
#
# Usage: tests/check-stack-ownership.sh

set -uo pipefail
ROOT="$(dirname "$(dirname "$(realpath "$0")")")"
OWNER="$(printf '%s' "${ROOT}" | sha256sum | cut -c1-8)"
STACK=scratch-check
RUNNERS=(check-contract.sh)

PASS=0
FAIL=0
declare -a FAILED_NAMES

_pass() { PASS=$((PASS + 1)); echo "  PASS  $1"; }
_fail() { FAIL=$((FAIL + 1)); FAILED_NAMES+=("$1"); echo "  FAIL  $1: $2"; }

WORK=$(mktemp -d)
trap 'rm -rf "${WORK}"' EXIT
mkdir "${WORK}/bin"
# the listing has one line per container: its id and its owner label
cat > "${WORK}/bin/docker" << 'FAKE'
#!/usr/bin/env bash
echo "$* [project=${COMPOSE_PROJECT_NAME:-}]" >> "${FAKE_DOCKER_LOG}"
if [[ "${FAKE_DOWN:-}" == fail && " $* " == *" down "* ]]; then
    echo "the removal failed" >&2
    exit 1
fi
if [[ "$1" == ps ]]; then
    case "${FAKE_PS}" in
        fail) exit 1 ;;
        none) ;;
        own) echo "c1 ${FAKE_OWNER}" ;;
        foreign) echo "c1 ffffffff" ;;
        unlabelled) echo "c1 " ;;
        own_then_unlabelled) printf 'c1 %s\nc2 \n' "${FAKE_OWNER}" ;;
        unlabelled_then_own) printf 'c1 \nc2 %s\n' "${FAKE_OWNER}" ;;
    esac
fi
exit 0
FAKE
chmod +x "${WORK}/bin/docker"
export PATH="${WORK}/bin:${PATH}"
export FAKE_DOCKER_LOG="${WORK}/docker.log"
export FAKE_OWNER="${OWNER}"
export CHECK_LOCK_DIR="${WORK}/locks"

# a command of the fake log that changes a stack
_changed() { grep -q -E '^compose .* (down|up|run|build|rm|kill|start|restart|exec)' "${FAKE_DOCKER_LOG}"; }

# _runner <listing> <runner>: runs a runner of tests/ with the fake listing
_runner() {
    : > "${FAKE_DOCKER_LOG}"
    OUTPUT=$(FAKE_PS="$1" bash "${ROOT}/tests/$2" 2>&1)
    STATUS=$?
}

echo "==> Ownership contract: tests/check-stack.sh"

# the helper itself: a stack of this checkout, with containers or none, is
# removed under the project of the checkout
for listing in own none; do
    : > "${FAKE_DOCKER_LOG}"
    OUTPUT=$(FAKE_PS="${listing}" bash -c 'source "$1/tests/check-stack.sh"; stack_use "$2"; COMPOSE=(docker compose -f x.yml); stack_down' _ "${ROOT}" "${STACK}" 2>&1)
    if [[ $? -eq 0 ]] && grep -q "^compose -f x.yml down --volumes --remove-orphans \[project=${STACK}-${OWNER}\]" "${FAKE_DOCKER_LOG}"; then
        _pass "stack_with_${listing}_containers_is_removed_under_the_project_of_the_checkout"
    else
        _fail "stack_with_${listing}_containers_is_removed_under_the_project_of_the_checkout" "${OUTPUT}; $(cat "${FAKE_DOCKER_LOG}")"
    fi
done

# a removal that fails fails stack_down, and its status reaches the caller
: > "${FAKE_DOCKER_LOG}"
OUTPUT=$(FAKE_PS=own FAKE_DOWN=fail bash -c 'source "$1/tests/check-stack.sh"; stack_use "$2"; COMPOSE=(docker compose -f x.yml); stack_down' _ "${ROOT}" "${STACK}" 2>&1)
if [[ $? -ne 0 ]] && grep -q " down " "${FAKE_DOCKER_LOG}" && [[ "${OUTPUT}" == *"the removal failed"* ]]; then
    _pass "failed_removal_fails_stack_down"
else
    _fail "failed_removal_fails_stack_down" "${OUTPUT}; $(cat "${FAKE_DOCKER_LOG}")"
fi

# the final removal of a runner: it keeps the status of the check, says so when
# the removal fails, and fails a successful check whose stack stays
for runner in "${RUNNERS[@]}"; do
    if grep -q '^trap stack_cleanup_on_exit EXIT' "${ROOT}/tests/${runner}"; then
        _pass "${runner%.sh}_removes_its_stack_through_stack_cleanup_on_exit"
    else
        _fail "${runner%.sh}_removes_its_stack_through_stack_cleanup_on_exit" "the runner has no trap on stack_cleanup_on_exit"
    fi
done
# _final <status of the check> <removal>: a runner that ends with the status
_final() {
    : > "${FAKE_DOCKER_LOG}"
    OUTPUT=$(FAKE_PS=own FAKE_DOWN="$2" bash -c 'source "$1/tests/check-stack.sh"; stack_use "$2"; COMPOSE=(docker compose -f x.yml); trap stack_cleanup_on_exit EXIT; exit "$3"' _ "${ROOT}" "${STACK}" "$1" 2>&1)
    STATUS=$?
}
_final 0 ok
if [[ ${STATUS} -eq 0 ]]; then _pass "successful_check_and_removal_end_with_zero"; else _fail "successful_check_and_removal_end_with_zero" "exit ${STATUS}: ${OUTPUT}"; fi
_final 3 ok
if [[ ${STATUS} -eq 3 ]]; then _pass "failed_check_keeps_its_status_after_the_removal"; else _fail "failed_check_keeps_its_status_after_the_removal" "exit ${STATUS}: ${OUTPUT}"; fi
_final 0 fail
if [[ ${STATUS} -ne 0 ]] && [[ "${OUTPUT}" == *"could not be removed and stays"* ]]; then
    _pass "failed_removal_after_a_successful_check_fails_the_run_visibly"
else
    _fail "failed_removal_after_a_successful_check_fails_the_run_visibly" "exit ${STATUS}: ${OUTPUT}"
fi
_final 3 fail
if [[ ${STATUS} -eq 3 ]] && [[ "${OUTPUT}" == *"could not be removed and stays"* ]]; then
    _pass "failed_removal_after_a_failed_check_keeps_the_status_of_the_check"
else
    _fail "failed_removal_after_a_failed_check_keeps_the_status_of_the_check" "exit ${STATUS}: ${OUTPUT}"
fi

# every runner keeps a stack it cannot list, or one with a container of another
# owner, a container without an owner label, or such a container among its own
for runner in "${RUNNERS[@]}"; do
    for listing in fail foreign unlabelled own_then_unlabelled unlabelled_then_own; do
        _runner "${listing}" "${runner}"
        if [[ ${STATUS} -ne 0 ]] && ! _changed && [[ "${OUTPUT}" == *"could not be listed"* || "${OUTPUT}" == *"of another owner or without an owner"* ]]; then
            _pass "${runner%.sh}_keeps_the_stack_on_a_${listing}_listing"
        else
            _fail "${runner%.sh}_keeps_the_stack_on_a_${listing}_listing" "exit ${STATUS}: ${OUTPUT: -300}; $(cat "${FAKE_DOCKER_LOG}")"
        fi
    done
done

# the lock of a stack is held: no runner of that stack touches it
mkdir -p "${CHECK_LOCK_DIR}"
exec 8> "${CHECK_LOCK_DIR}/scratch-${STACK}-${OWNER}.lock"
flock -n 8
for runner in "${RUNNERS[@]}"; do
    _runner own "${runner}"
    if [[ ${STATUS} -ne 0 ]] && [[ ! -s "${FAKE_DOCKER_LOG}" ]] && [[ "${OUTPUT}" == *"another command of the stack ${STACK}"* ]]; then
        _pass "${runner%.sh}_changes_nothing_while_the_lock_is_held"
    else
        _fail "${runner%.sh}_changes_nothing_while_the_lock_is_held" "exit ${STATUS}: ${OUTPUT: -300}; $(cat "${FAKE_DOCKER_LOG}")"
    fi
done
exec 8>&-

echo ""
echo "==> Ownership contract results: ${PASS} passed, ${FAIL} failed"
if [[ ${FAIL} -gt 0 ]]; then
    echo "==> Failed contracts: ${FAILED_NAMES[*]}"
    exit 1
fi
