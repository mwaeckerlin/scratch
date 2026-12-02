# Checkout-specific Compose identity and verified cleanup.
# A checkout lock serialises stack commands.
# Containers carry scratch.check-owner and the machine queue's creator label.
# Registry and web ports are allocated by default; explicit REGISTRY_PORT and
# WEB_PORT values override allocation. Fixture image names include the port.

STACK_ROOT="$(dirname "$(dirname "$(realpath "${BASH_SOURCE[0]}")")")"
CHECK_OWNER="$(printf '%s' "${STACK_ROOT}" | sha256sum | cut -c1-8)"
export CHECK_OWNER
CHECK_LABEL="scratch.check-owner"

# stack_use <name>: the project of the stack <name> of this checkout, under its lock
stack_use() {
    export COMPOSE_PROJECT_NAME="$1-${CHECK_OWNER}"
    local lock="${CHECK_LOCK_DIR:-${TMPDIR:-/tmp}}/scratch-$1-${CHECK_OWNER}.lock"
    mkdir -p "$(dirname "${lock}")"
    exec 9> "${lock}"
    if ! flock -n 9; then
        echo "FAIL  another command of the stack $1 of this checkout runs"
        exit 1
    fi
}

# stack_owned: every container of the stack carries this checkout's owner label.
# Each line of the listing holds the id and the label, so a container without
# the label is a line with an empty owner and never an empty listing; no
# container at all counts as owned only when the listing itself succeeded.
stack_owned() {
    local listing id owner
    if ! listing=$(docker ps -a --filter "label=com.docker.compose.project=${COMPOSE_PROJECT_NAME}" --format "{{.ID}} {{.Label \"${CHECK_LABEL}\"}}"); then
        echo "the containers of the stack ${COMPOSE_PROJECT_NAME} could not be listed, so the stack stays" >&2
        return 1
    fi
    while read -r id owner; do
        [[ -z "${id}" ]] && continue
        if [[ "${owner}" != "${CHECK_OWNER}" ]]; then
            echo "the stack ${COMPOSE_PROJECT_NAME} holds the container ${id} of another owner or without an owner and stays" >&2
            return 1
        fi
    done <<< "${listing}"
    local kind filter name
    for kind in volume network; do
        for filter in "label=com.docker.compose.project=${COMPOSE_PROJECT_NAME}" "name=${COMPOSE_PROJECT_NAME}_"; do
            if ! listing=$(docker "${kind}" ls --filter "${filter}" --format "{{.Name}} {{.Label \"${CHECK_LABEL}\"}}"); then
                echo "the ${kind}s of the stack ${COMPOSE_PROJECT_NAME} could not be listed, so the stack stays" >&2
                return 1
            fi
            while read -r name owner; do
                [[ -z "${name}" ]] && continue
                # the name filter matches inside a name; only the prefix belongs to this project
                [[ "${filter}" == name=* && "${name}" != "${COMPOSE_PROJECT_NAME}_"* ]] && continue
                if [[ "${owner}" != "${CHECK_OWNER}" ]]; then
                    echo "the stack ${COMPOSE_PROJECT_NAME} holds the ${kind} ${name} of another owner, or of none, and stays" >&2
                    return 1
                fi
            done <<< "${listing}"
        done
    done
}

# stack_down: removes the stack of COMPOSE with its volumes, when it is this
# checkout's; it fails when the stack stays and when the removal fails
stack_down() {
    stack_owned || return 1
    "${COMPOSE[@]}" down --volumes --remove-orphans
}

# stack_cleanup_on_exit: the EXIT trap of a runner. It removes the stack, keeps the
# status of the runner, and says so when the removal fails; a removal that fails
# after a successful run makes the run fail, a failed run keeps its own status.
stack_cleanup_on_exit() {
    local result=$?
    trap - EXIT
    if ! stack_down >&2; then
        echo "FAIL  the stack ${COMPOSE_PROJECT_NAME} could not be removed and stays" >&2
        [[ ${result} -eq 0 ]] && result=1
    fi
    exit "${result}"
}

# stack_port <service> <port>: the host port docker published for the port of the service
stack_port() {
    local address
    address=$("${COMPOSE[@]}" port "$1" "$2") || return 1
    printf '%s\n' "${address##*:}"
}
