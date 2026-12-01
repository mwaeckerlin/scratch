#!/usr/bin/env bash
# Port contract of the stack of tests/check-contract.sh: without REGISTRY_PORT the
# registry is published on a host port that docker chooses, so
# - two stacks of two checkouts that start at the same time get two different
#   ports, and neither takes the port that another program holds
# - a port that is named explicitly and is held by another program fails the
#   start instead of taking another port
# The stacks are projects of this test under this checkout's owner label and are
# removed through tests/check-stack.sh, which removes only stacks of this checkout.
#
# Usage: tests/check-ports.sh

set -uo pipefail

cd "$(dirname "$0")/.."
source tests/check-stack.sh
stack_use scratch-ports

python3 - <<'EOF'
import os, socket, subprocess, sys

COMPOSE = ['docker', 'compose', '-f', 'tests/check/docker-compose.yml']
owner = os.environ['CHECK_OWNER']
passed = failed = 0


def check(name, ok, detail=''):
    global passed, failed
    if ok:
        passed += 1
        print(f'  PASS  {name}')
    else:
        failed += 1
        print(f'  FAIL  {name}: {detail}')


def environment(project, port=None):
    env = {**os.environ, 'COMPOSE_PROJECT_NAME': project, 'CHECK_OWNER': owner}
    env.pop('REGISTRY_PORT', None)
    if port:
        env['REGISTRY_PORT'] = str(port)
    return env


def start(project, port=None):
    return subprocess.Popen([*COMPOSE, 'up', '--detach', '--wait'], env=environment(project, port),
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)


def published(project):
    run = subprocess.run([*COMPOSE, 'port', 'registry', '5000'], env=environment(project), capture_output=True, text=True)
    return run.stdout.strip().rsplit(':', 1)[-1] if run.returncode == 0 else None


def remove(project):
    run = subprocess.run(['bash', '-c', 'source tests/check-stack.sh; export COMPOSE_PROJECT_NAME="$1"; '
                          'COMPOSE=(docker compose -f tests/check/docker-compose.yml); stack_down', '_', project],
                         env=environment(project), capture_output=True, text=True)
    if run.returncode:
        print(f'  FAIL  the stack {project} stays: {run.stdout}{run.stderr}')
        return False
    return True


holder = socket.socket()
holder.bind(('127.0.0.1', 0))
holder.listen()
held = holder.getsockname()[1]
projects = [f'scratch-ports-{owner}-{name}' for name in 'abc']
removed = []
try:
    first, second = start(projects[0]), start(projects[1])
    outputs = [first.communicate()[0], second.communicate()[0]]
    check('two_stacks_start_at_the_same_time', first.returncode == 0 and second.returncode == 0, outputs)
    ports = [published(projects[0]), published(projects[1])]
    check('two_stacks_get_two_ports', all(ports) and ports[0] != ports[1], ports)
    check('no_stack_takes_the_port_of_another_program', str(held) not in ports, f'{held} in {ports}')
    explicit = start(projects[2], held)
    output = explicit.communicate()[0]
    check('an_explicit_port_held_by_another_program_fails_the_start', explicit.returncode != 0, output)
finally:
    holder.close()
    removed = [remove(project) for project in projects]
check('the_stacks_of_the_test_are_removed', all(removed))

print(f'\n==> Port contract results: {passed} passed, {failed} failed')
sys.exit(1 if failed else 0)
EOF
