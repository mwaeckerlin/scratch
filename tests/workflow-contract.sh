#!/usr/bin/env bash
# Workflow contract: the reusable workflow .github/workflows/docker-image.yml
# selects exactly the images a repository publishes, under exactly its tags.
#
# The selection step is taken out of the workflow file and run against small
# compose projects, so the test measures the code that GitHub runs:
# - a service with `build` and `image` is published, an untagged image as
#   `latest`, a tagged one under its tag
# - every image also gets the date of the build, and with a version in
#   package.json the version and the version with the date
# - a branch named by a rule of `branch-tags` appends its suffix to every tag
# - two services with the same image publish it once
# - a service without `build` (a foreign image) is not published
# - a service without `image` cannot be pushed and is skipped
# - a service built in a git submodule is left to the submodule's repository
# - a service with a compose profile is published only where `compose-profiles`
#   names its profile
# - a repository that builds nothing of its own fails the run
# - a push of the base branch regenerates the version branches from the
#   pushed commit and builds every branch that moved
# - a start by the scheduled run builds while the tag of the version of the
#   commit is not published, with unchanged sources
# - the override it writes makes `docker compose push` of the selected
#   services (the family's `npm run deploy`) use the architecture tags
# - the job build pulls the parents the check recorded, builds the images once
#   with the labels of their sources, and no step after the build builds; a
#   test that builds an image once more is named in a warning
# - with `test-jobs`, the job build pushes without testing, and the job test
#   runs every command per architecture on the pushed images, pulled under
#   their names; the deploy waits for every test job
# - every test job ends after 20 minutes; the job build has no limit yet
# - the test step of the job build and of the job test get the read-only token
#   of the run as GITHUB_TOKEN in their env, and no other step does
# It also checks that the caller of this repository uses the local workflow,
# and that this caller and the caller templates of the README cancel the running
# run of their branch on a push (concurrency with cancel-in-progress).
#
# Usage: tests/workflow-contract.sh

set -uo pipefail

cd "$(dirname "$0")/.."

python3 - <<'EOF'
import datetime, hashlib, json, os, re, subprocess, sys, tempfile, yaml

workflow = yaml.safe_load(open('.github/workflows/docker-image.yml'))
# PyYAML reads the key `on` as the boolean True
assert 'workflow_call' in workflow[True], 'docker-image.yml is not reusable'
select = next(s for s in workflow['jobs']['build']['steps'] if s.get('id') == 'select')['run']

caller = yaml.safe_load(open('.github/workflows/docker.yml'))
assert caller['jobs']['docker']['uses'] == './.github/workflows/docker-image.yml', 'scratch must call its own workflow'

# A push cancels the running run of its branch; hourly runs and runs started
# by hand leave running workflows active. A run that a person starts by hand has a group of
# its own, so no push cancels it (the hourly check dispatches builds as
# github-actions[bot], which stay in the group of the branch). The caller of
# this repository and both caller templates of the README carry exactly this block.
CANCEL = "${{ github.event_name == 'push' }}"
GROUP = ("docker-${{ github.ref_name }}${{ github.event_name == 'workflow_dispatch' && github.actor != 'github-actions[bot]'"
         " && format('-manual-{0}', github.run_id) || '' }}")
group = caller['concurrency']
assert isinstance(group, dict) and group.get('group') == GROUP and group.get('cancel-in-progress') == CANCEL, \
    f"docker.yml needs concurrency group {GROUP} with cancel-in-progress: {CANCEL}, found {group!r}"
readme = open('README.md').read()
templates = [b for b in readme.split('```yaml')[1:] if 'concurrency' in b.split('```')[0]]
assert len(templates) == 2, f'README shows {len(templates)} caller templates with concurrency, expected 2'
for block in templates:
    template = yaml.safe_load(block.split('```')[0])
    assert template['concurrency'] == group, f"README caller template has {template['concurrency']!r}, docker.yml has {group!r}"

passed = failed = 0
RUN_ID = '4711'


def check(name, compose, services, publish, pushed=None, gitmodules=None, version=None, branch='master', rules=None,
          release='', profiles=''):
    """Runs the selection step on a compose project and compares the services
    it builds, what it publishes under which tags, and the names compose
    resolves through the override, which are the names `docker compose push`
    uses. `publish` is None where the run must fail."""
    global passed, failed
    with tempfile.TemporaryDirectory() as d:
        open(os.path.join(d, 'docker-compose.yml'), 'w').write(compose)
        for sub in ('sub', 'other'):
            os.makedirs(os.path.join(d, sub))
        if gitmodules:
            open(os.path.join(d, '.gitmodules'), 'w').write(gitmodules)
        if version:
            json.dump({'name': 'x', 'version': version}, open(os.path.join(d, 'package.json'), 'w'))
        output = os.path.join(d, 'github-output')
        env = {**os.environ, 'GITHUB_OUTPUT': output, 'ARCH': 'amd64', 'RUNNER_TEMP': d,
               'REF_NAME': release or branch, 'RELEASE': release, 'BRANCH_TAGS': json.dumps(rules or []),
               'BUILD_DATE': '20260926', 'GITHUB_RUN_ID': RUN_ID, 'COMPOSE_PROFILES': profiles}
        run = subprocess.run([sys.executable, '-c', select], cwd=d, capture_output=True, text=True, env=env)
        if run.returncode:
            got = None
        else:
            out = dict(l.split('=', 1) for l in open(output).read().splitlines())
            # the table below names the tags without the part that makes them
            # unique per run; staging_tag_carries_the_run_id checks that part
            publish_got = json.loads(out['publish'])
            for entry in publish_got:
                entry['source'] = entry['source'].replace(f'-run{RUN_ID}', '')
            got = {'services': out['services'], 'publish': publish_got}
            if pushed is not None:
                resolved = subprocess.run(['docker', 'compose', 'config', '--images', *out['services'].split()], cwd=d,
                                          capture_output=True, text=True,
                                          env={**env, 'COMPOSE_FILE': out['compose-files'], 'COMPOSE_PATH_SEPARATOR': ':'})
                got['pushed'] = sorted(set(i.replace(f'-run{RUN_ID}', '') for i in resolved.stdout.split()))
    expected = None if publish is None else {'services': services, 'publish': publish}
    if expected is not None and pushed is not None:
        expected['pushed'] = pushed
    if got == expected:
        passed += 1
        print(f'  PASS  {name}')
    else:
        failed += 1
        print(f'  FAIL  {name}: expected {expected}, got {got}\n{run.stdout}{run.stderr}')


check('tags_without_version', '''
services:
  plain: {build: ., image: mwaeckerlin/x}
  tagged: {build: {context: ., dockerfile: Dockerfile.inotify}, image: mwaeckerlin/x:inotify}
  foreign: {image: postgres}
''', 'plain tagged', [
    {'source': 'mwaeckerlin/x:latest', 'tags': ['mwaeckerlin/x:latest', 'mwaeckerlin/x:20260926']},
    {'source': 'mwaeckerlin/x:inotify', 'tags': ['mwaeckerlin/x:inotify', 'mwaeckerlin/x:inotify-20260926']},
], pushed=['mwaeckerlin/x:inotify-amd64', 'mwaeckerlin/x:latest-amd64'])

check('tags_with_version', '''
services:
  plain: {build: ., image: mwaeckerlin/x}
  tagged: {build: {context: ., dockerfile: Dockerfile.inotify}, image: mwaeckerlin/x:inotify}
''', 'plain tagged', [
    {'source': 'mwaeckerlin/x:latest', 'tags': ['mwaeckerlin/x:latest', 'mwaeckerlin/x:20260926',
                                               'mwaeckerlin/x:1.3.2', 'mwaeckerlin/x:1.3.2-20260926']},
    {'source': 'mwaeckerlin/x:inotify', 'tags': ['mwaeckerlin/x:inotify', 'mwaeckerlin/x:inotify-20260926',
                                                'mwaeckerlin/x:inotify-1.3.2', 'mwaeckerlin/x:inotify-1.3.2-20260926']},
], version='1.3.2')

BRANCH_RULES = [{'branch': 'new-([0-9]+)', 'suffix': '-\\1'}, {'branch': 'new', 'suffix': ''}]
BRANCHES = '''
services:
  nginx: {build: ., image: mwaeckerlin/x:nginx}
'''
check('version_branch_gets_its_suffix', BRANCHES, 'nginx', [
    {'source': 'mwaeckerlin/x:nginx-33', 'tags': [
        'mwaeckerlin/x:nginx-33', 'mwaeckerlin/x:nginx-33-20260926',
        'mwaeckerlin/x:nginx-33-1.1.2', 'mwaeckerlin/x:nginx-33-1.1.2-20260926']},
], pushed=['mwaeckerlin/x:nginx-33-amd64'], version='1.1.2', branch='new-33', rules=BRANCH_RULES)

check('alias_publishes_the_same_image_under_a_second_suffix', BRANCHES, 'nginx', [
    {'source': 'mwaeckerlin/x:nginx-nc33', 'tags': [
        'mwaeckerlin/x:nginx-nc33', 'mwaeckerlin/x:nginx-nc33-20260926',
        'mwaeckerlin/x:nginx-nc33-v1.1.2', 'mwaeckerlin/x:nginx-nc33-v1.1.2-20260926',
        'mwaeckerlin/x:nginx-33', 'mwaeckerlin/x:nginx-33-20260926',
        'mwaeckerlin/x:nginx-33-v1.1.2', 'mwaeckerlin/x:nginx-33-v1.1.2-20260926']},
], pushed=['mwaeckerlin/x:nginx-nc33-amd64'], version='1.1.2', branch='new-33',
    rules=[{'branch': 'new-([0-9]+)', 'suffix': '-nc\\1', 'aliases': ['-\\1'], 'version': 'v'}])

check('main_version_branch_without_suffix', BRANCHES, 'nginx', [
    {'source': 'mwaeckerlin/x:nginx', 'tags': ['mwaeckerlin/x:nginx', 'mwaeckerlin/x:nginx-20260926']},
], branch='new', rules=BRANCH_RULES)

check('unnamed_branch_without_suffix', BRANCHES, 'nginx', [
    {'source': 'mwaeckerlin/x:nginx', 'tags': ['mwaeckerlin/x:nginx', 'mwaeckerlin/x:nginx-20260926']},
], branch='feature-x', rules=BRANCH_RULES)

check('latest_on_a_branch_becomes_the_suffix', '''
services:
  app: {build: ., image: mwaeckerlin/x}
''', 'app', [
    {'source': 'mwaeckerlin/x:33', 'tags': ['mwaeckerlin/x:33', 'mwaeckerlin/x:33-20260926']},
], branch='33', rules=[{'branch': '([0-9]+)', 'suffix': '-\\1'}])

LINE_RULES = [{'branch': '([0-9]+)\\.x', 'suffix': '-\\1', 'version': 'v'},
              {'tag': '([0-9]+-v[0-9.]+)', 'suffix': '-\\1'}]
LINE = '''
services:
  app: {build: ., image: mwaeckerlin/x:app}
'''
check('git_tag_is_the_version', LINE, 'app', [
    {'source': 'mwaeckerlin/x:app-2-v2.0.5', 'tags': ['mwaeckerlin/x:app-2-v2.0.5', 'mwaeckerlin/x:app-2-v2.0.5-20260926']},
], pushed=['mwaeckerlin/x:app-2-v2.0.5-amd64'], version='1.0.0', release='2-v2.0.5', rules=LINE_RULES)

check('branch_rule_prefixes_its_version', LINE, 'app', [
    {'source': 'mwaeckerlin/x:app-2', 'tags': ['mwaeckerlin/x:app-2', 'mwaeckerlin/x:app-2-20260926',
                                          'mwaeckerlin/x:app-2-v2.1.0', 'mwaeckerlin/x:app-2-v2.1.0-20260926']},
], version='2.1.0', branch='2.x', rules=LINE_RULES)

check('git_tag_without_rule_fails', LINE, None, None, release='v2.0.5', rules=LINE_RULES)

# A service with a compose profile is published only where `compose-profiles`
# names its profile; the jobs check, build and test set the input as
# COMPOSE_PROFILES, which the selection and `docker compose push` read.
PROFILES = '''
services:
  plain: {build: ., image: mwaeckerlin/x}
  harp: {build: ., image: mwaeckerlin/x:harp, profiles: [extra]}
'''
check('profile_service_skipped_without_its_profile', PROFILES, 'plain', [
    {'source': 'mwaeckerlin/x:latest', 'tags': ['mwaeckerlin/x:latest', 'mwaeckerlin/x:20260926']},
], pushed=['mwaeckerlin/x:latest-amd64'])

check('profile_service_published_with_its_profile', PROFILES, 'harp plain', [
    {'source': 'mwaeckerlin/x:harp', 'tags': ['mwaeckerlin/x:harp', 'mwaeckerlin/x:harp-20260926']},
    {'source': 'mwaeckerlin/x:latest', 'tags': ['mwaeckerlin/x:latest', 'mwaeckerlin/x:20260926']},
], pushed=['mwaeckerlin/x:harp-amd64', 'mwaeckerlin/x:latest-amd64'], profiles='extra')

check('same_image_once', '''
services:
  one: {build: ., image: mwaeckerlin/y}
  two: {build: ., image: mwaeckerlin/y}
''', 'one two', [
    {'source': 'mwaeckerlin/y:latest', 'tags': ['mwaeckerlin/y:latest', 'mwaeckerlin/y:20260926']},
])

check('no_image_name_skipped', '''
services:
  test-client: {build: other}
  app: {build: ., image: mwaeckerlin/z}
''', 'app', [
    {'source': 'mwaeckerlin/z:latest', 'tags': ['mwaeckerlin/z:latest', 'mwaeckerlin/z:20260926']},
])

SUBMODULE = '[submodule "sub"]\n\tpath = sub\n\turl = git@github.com:mwaeckerlin/child.git\n'
check('submodule_skipped', '''
services:
  own: {build: ., image: mwaeckerlin/own}
  child: {build: sub, image: mwaeckerlin/child}
''', 'own', [
    {'source': 'mwaeckerlin/own:latest', 'tags': ['mwaeckerlin/own:latest', 'mwaeckerlin/own:20260926']},
], gitmodules=SUBMODULE)

check('nothing_own_fails', '''
services:
  child: {build: sub, image: mwaeckerlin/child}
''', None, None, gitmodules=SUBMODULE)

# The two shell steps run with stand-ins for docker and npm that only record
# their arguments, so the test measures which tags they create and push.
def shell_step(job, name, env, package=None):
    step = next((s for s in workflow['jobs'][job]['steps'] if s.get('name') == name), None)
    if step is None:
        return [f'the job {job} has no step «{name}»']
    with tempfile.TemporaryDirectory() as d, tempfile.TemporaryDirectory() as checkout:
        log = os.path.join(d, 'calls')
        for tool in ('docker', 'npm'):
            path = os.path.join(d, tool)
            open(path, 'w').write(f'#!/bin/sh\necho "{tool} $*" >> {log}\n')
            os.chmod(path, 0o755)
        if package is not None:
            json.dump(package, open(os.path.join(checkout, 'package.json'), 'w'))
        subprocess.run(['bash', '-e', '-c', step['run']], check=True, capture_output=True, text=True,
                       cwd=checkout if package is not None else None,
                       env={**os.environ, 'PATH': d + ':' + os.environ['PATH'], **env})
        return open(log).read().splitlines()


def check_calls(name, got, expected):
    global passed, failed
    if got == expected:
        passed += 1
        print(f'  PASS  {name}')
    else:
        failed += 1
        print(f'  FAIL  {name}: expected {expected}, got {got}')


STAGE = json.dumps([['mwaeckerlin/x:nginx', 'mwaeckerlin/x:nginx-33'],
                    ['mwaeckerlin/x:latest', 'mwaeckerlin/x:latest']])
check_calls('built_images_keep_the_architecture_tag', shell_step('build', 'keep the built images under the architecture tag',
                                                                 {'STAGE': STAGE, 'ARCH': 'arm64'}), [
    'docker tag mwaeckerlin/x:nginx mwaeckerlin/x:nginx-33-arm64',
    'docker tag mwaeckerlin/x:latest mwaeckerlin/x:latest-arm64',
])
check_calls('arch_step_runs_deploy', shell_step('build', 'deploy under the architecture tag', {'SERVICES': 'nginx'}),
            ['npm run deploy'])
check_calls('arch_step_pushes_without_deploy_script', shell_step('build', 'deploy under the architecture tag',
                                                                 {'SERVICES': 'nginx php-fpm'},
                                                                 package={'scripts': {'build': 'docker compose build'}}), [
    'docker compose push nginx php-fpm',
])

# The build job builds the images once. The step build pulls nothing; the
# parents the check recorded are pulled before it and tagged under the name the
# Dockerfile gives them, so every later build of the job, a build by the test
# included, takes the same parent from the local images and its layers from the
# cache. Every step after the build runs with a stand-in for docker that records
# its calls; none of them builds (regression: the step that labelled the images
# built them once more after the test and resolved the parents again).
RECORD = {'org.mwaeckerlin.parents': json.dumps({'mwaeckerlin/parent:latest': 'sha256:' + 'a' * 64,
                                                 'mwaeckerlin/other@sha256:' + 'b' * 64: 'sha256:' + 'b' * 64}),
          'org.mwaeckerlin.downloads': json.dumps({'https://example.com/file': '"e$tag"'})}


def recorded_step(name, env, inspect='sha256:same'):
    """Runs a step of the job build with a stand-in for docker that records its calls and answers an inspection
    with `inspect`; returns the calls and the output of the step, whatever its status."""
    step = next((s for s in workflow['jobs']['build']['steps'] if s.get('name') == name), None)
    if step is None:
        return [f'the job build has no step «{name}»'], '', None
    with tempfile.TemporaryDirectory() as d:
        log = os.path.join(d, 'calls')
        open(os.path.join(d, 'docker'), 'w').write(
            f'#!/bin/sh\necho "docker $*" >> {log}\ncase "$1 $2" in "image inspect") echo "{inspect}" ;; esac\n')
        os.chmod(os.path.join(d, 'docker'), 0o755)
        open(os.path.join(d, 'docker-compose.yml'), 'w').write('services: {}\n')
        command = [sys.executable, '-c'] if step.get('shell', '').startswith('python3') else ['bash', '-e', '-c']
        run = subprocess.run([*command, step['run']], cwd=d, capture_output=True, text=True,
                             env={**os.environ, 'PATH': d + ':' + os.environ['PATH'], 'RUNNER_TEMP': d, **env})
        calls = open(log).read().replace(d, '<temp>').splitlines() if os.path.exists(log) else []
        labels = os.path.join(d, 'docker-compose.labels.yml')
        written = json.load(open(labels)) if os.path.exists(labels) else None
        return calls, run.stdout + run.stderr, written


calls, _, _ = recorded_step('pull the parent images the check recorded', {'RECORD': json.dumps(RECORD)})
check_calls('pull_step_takes_the_recorded_parents', calls, [
    'docker pull --quiet mwaeckerlin/parent@sha256:' + 'a' * 64,
    'docker tag mwaeckerlin/parent@sha256:' + 'a' * 64 + ' mwaeckerlin/parent:latest',
    'docker pull --quiet mwaeckerlin/other@sha256:' + 'b' * 64,
])
build_steps = [s.get('name') for s in workflow['jobs']['build']['steps']]
check_calls('parents_are_pulled_before_the_build', 'pull the parent images the check recorded' in build_steps
            and build_steps.index('pull the parent images the check recorded') + 1 == build_steps.index('build'), True)

calls, _, written = recorded_step('build', {'RECORD': json.dumps(RECORD), 'SERVICES': 'nginx php-fpm',
                                            'COMPOSE_FILES': 'docker-compose.yml:<temp>/docker-compose.deploy.yml'})
labels = (written or {}).get('services', {}).get('nginx', {}).get('build', {}).get('labels', {})
check_calls('build_step_builds_once_with_the_labels',
            (calls, sorted(written['services']) if written else None,
             {k: v for k, v in labels.items() if k != 'org.mwaeckerlin.built'}, 'org.mwaeckerlin.built' in labels),
            (['docker compose -f docker-compose.yml -f <temp>/docker-compose.labels.yml build nginx php-fpm'],
             ['nginx', 'php-fpm'],
             {k: v.replace('$', '$$') for k, v in RECORD.items()}, True))

after_build = [s for s in workflow['jobs']['build']['steps'][build_steps.index('build') + 1:] if s.get('name')]
built_again = []
for step in after_build:
    name = step['name']
    if name in ('test', 'install the development dependencies') or 'run' not in step:
        continue
    calls, _, _ = recorded_step(name, {'RECORD': json.dumps(RECORD), 'SERVICES': 'nginx', 'STAGE': STAGE, 'ARCH': 'amd64',
                                       'COMPOSE_FILES': 'docker-compose.yml:<temp>/docker-compose.deploy.yml'})
    built_again += [f'{name}: {c}' for c in calls if ' build' in f' {c} '.replace(' buildx ', ' ')]
check_calls('no_step_after_the_build_builds', built_again, [])

# A test that builds an image once more replaces its name; the run names it,
# and the deploy pushes the image of the step build all the same.
_, out, _ = recorded_step('name a test that built an image once more', {'STAGE': STAGE, 'ARCH': 'amd64'})
check_calls('test_that_kept_the_images_is_not_named', '::warning::' in out, False)
step = next((s for s in workflow['jobs']['build']['steps'] if s.get('name') == 'name a test that built an image once more'),
            {'run': 'echo the job build has no step that names the test; exit 1'})
with tempfile.TemporaryDirectory() as d:
    open(os.path.join(d, 'docker'), 'w').write(
        '#!/bin/sh\ncase "$5" in *-amd64) echo sha256:built ;; *) echo sha256:rebuilt ;; esac\n')
    os.chmod(os.path.join(d, 'docker'), 0o755)
    run = subprocess.run(['bash', '-e', '-c', step['run']], capture_output=True, text=True,
                         env={**os.environ, 'PATH': d + ':' + os.environ['PATH'], 'STAGE': STAGE, 'ARCH': 'amd64'})
    check_calls('test_that_built_an_image_once_more_is_named', (run.returncode, run.stdout.splitlines()), (0, [
        '::warning::the test built mwaeckerlin/x:nginx once more; the deploy pushes the image of the step build, '
        'mwaeckerlin/x:nginx-33-amd64',
        '::warning::the test built mwaeckerlin/x:latest once more; the deploy pushes the image of the step build, '
        'mwaeckerlin/x:latest-amd64',
    ]))
PUBLISH = json.dumps([{'source': 'mwaeckerlin/x:latest',
                       'tags': ['mwaeckerlin/x:latest', 'mwaeckerlin/x:20260926', 'mwaeckerlin/x:1.3.2']}])
check_calls('deploy_step_joins_into_every_tag', shell_step('deploy', 'join the architectures into all tags',
                                                            {'PUBLISH': PUBLISH, 'ARCHITECTURES': 'amd64 arm64'}), [
    'docker buildx imagetools create -t mwaeckerlin/x:latest -t mwaeckerlin/x:20260926 -t mwaeckerlin/x:1.3.2 '
    'mwaeckerlin/x:latest-amd64 mwaeckerlin/x:latest-arm64',
])

# The architecture images are pushed under a staging tag, and the run joins them
# into the published tags afterwards. A run that a push cancelled can still push
# its staging tag while the next run reads it back, so every run stages under a
# tag of its own, named with its run id: the step that selects the images, the
# push of the architecture images, the read back and the join all take the name
# from that one selection.
def staged(run_id):
    with tempfile.TemporaryDirectory() as d:
        open(os.path.join(d, 'docker-compose.yml'), 'w').write('services:\n  plain: {build: ., image: mwaeckerlin/x}\n')
        output = os.path.join(d, 'github-output')
        env = {**os.environ, 'GITHUB_OUTPUT': output, 'ARCH': 'amd64', 'RUNNER_TEMP': d, 'REF_NAME': 'master',
               'RELEASE': '', 'BRANCH_TAGS': '[]', 'BUILD_DATE': '20260926', 'GITHUB_RUN_ID': run_id}
        subprocess.run([sys.executable, '-c', select], cwd=d, check=True, capture_output=True, text=True, env=env)
        out = dict(l.split('=', 1) for l in open(output).read().splitlines())
        resolved = subprocess.run(['docker', 'compose', 'config', '--images', 'plain'], cwd=d, capture_output=True, text=True,
                                  env={**env, 'COMPOSE_FILE': out['compose-files'], 'COMPOSE_PATH_SEPARATOR': ':'})
        return json.loads(out['stage']), json.loads(out['publish'])[0]['source'], resolved.stdout.split()


check_calls('staging_tag_carries_the_run_id', (staged('4711'), staged('4712')), (
    ([['mwaeckerlin/x:latest', 'mwaeckerlin/x:latest-run4711']], 'mwaeckerlin/x:latest-run4711',
     ['mwaeckerlin/x:latest-run4711-amd64']),
    ([['mwaeckerlin/x:latest', 'mwaeckerlin/x:latest-run4712']], 'mwaeckerlin/x:latest-run4712',
     ['mwaeckerlin/x:latest-run4712-amd64']),
))

keep_step = next(s for s in workflow['jobs']['deploy']['steps'] if s.get('name', '').startswith('keep the image'))
KEEP_PUBLISH = json.dumps([
    {'source': 'mwaeckerlin/x:latest', 'tags': ['mwaeckerlin/x:latest', 'mwaeckerlin/x:20261021']},
    {'source': 'mwaeckerlin/x:app', 'tags': ['mwaeckerlin/x:app', 'mwaeckerlin/x:app-20261021']},
    {'source': 'mwaeckerlin/x:kept', 'tags': ['mwaeckerlin/x:kept', 'mwaeckerlin/x:kept-20261021']},
    {'source': 'mwaeckerlin/x:new', 'tags': ['mwaeckerlin/x:new', 'mwaeckerlin/x:new-20261021']},
])
with tempfile.TemporaryDirectory() as d:
    log = os.path.join(d, 'calls')
    open(os.path.join(d, 'docker'), 'w').write(f'''#!/bin/sh
case "$3 $4" in
  "inspect mwaeckerlin/x:latest") echo '{{"created": "2018-03-04T10:00:00Z"}}' ;;
  "inspect mwaeckerlin/x:app") echo '{{"linux/amd64": {{"created": "2026-09-23T12:00:00Z"}}, "linux/arm64": {{"created": "2026-09-23T12:00:01Z"}}}}' ;;
  "inspect mwaeckerlin/x:kept") echo '{{"created": "2026-09-01T00:00:00Z"}}' ;;
  "inspect mwaeckerlin/x:kept-20260901") echo '{{"created": "2026-09-01T00:00:00Z"}}' ;;
  "inspect "*) exit 1 ;;
  *) echo "docker $*" >> {log} ;;
esac
''')
    os.chmod(os.path.join(d, 'docker'), 0o755)
    subprocess.run([sys.executable, '-c', keep_step['run']], check=True, capture_output=True, text=True,
                   env={**os.environ, 'PATH': d + ':' + os.environ['PATH'], 'PUBLISH': KEEP_PUBLISH})
    check_calls('replaced_image_keeps_its_build_day', open(log).read().splitlines(), [
        'docker buildx imagetools create -t mwaeckerlin/x:20180304 mwaeckerlin/x:latest',
        'docker buildx imagetools create -t mwaeckerlin/x:app-20260923 mwaeckerlin/x:app',
    ])

# The scheduled run starts the workflow on every version branch a rule names,
# and on no other; git answers with a fixed list of branches.
branch_step = next(s for s in workflow['jobs']['branches']['steps'] if s.get('name', '').startswith('start the scheduled'))
with tempfile.TemporaryDirectory() as d:
    log = os.path.join(d, 'calls')
    heads = ''.join(f'0000 refs/heads/{b}\\n' for b in ('master', 'new', 'new-32', 'new-33', 'feature-x', '33'))
    open(os.path.join(d, 'git'), 'w').write(f'#!/bin/sh\nprintf "{heads}"\n')
    open(os.path.join(d, 'gh'), 'w').write(f'#!/bin/sh\necho "gh $*" >> {log}\n')
    for tool in ('git', 'gh'):
        os.chmod(os.path.join(d, tool), 0o755)
    subprocess.run([sys.executable, '-c', branch_step['run']], check=True, capture_output=True, text=True,
                   env={**os.environ, 'PATH': d + ':' + os.environ['PATH'], 'REF_NAME': 'new',
                        'BRANCH_TAGS': json.dumps(BRANCH_RULES)})
    check_calls('scheduled_run_starts_every_version_branch', open(log).read().splitlines(), [
        'gh workflow run docker.yml --ref new-32',
        'gh workflow run docker.yml --ref new-33',
    ])

with tempfile.TemporaryDirectory() as d:
    log = os.path.join(d, 'calls')
    heads = ''.join(f'0000 refs/heads/{b}\\n' for b in ('master', '1.x', '2.x'))
    tags = ''.join(f'0000 refs/tags/{t}\\n0000 refs/tags/{t}^{{}}\\n' for t in ('2-v2.0.5', 'v2.0.5', '1-v1.4.2'))
    open(os.path.join(d, 'git'), 'w').write(
        f'#!/bin/sh\nif [ "$2" = "--tags" ]; then printf "{tags}"; else printf "{heads}"; fi\n')
    open(os.path.join(d, 'gh'), 'w').write(f'#!/bin/sh\necho "gh $*" >> {log}\n')
    for tool in ('git', 'gh'):
        os.chmod(os.path.join(d, tool), 0o755)
    subprocess.run([sys.executable, '-c', branch_step['run']], check=True, capture_output=True, text=True,
                   env={**os.environ, 'PATH': d + ':' + os.environ['PATH'], 'REF_NAME': 'master',
                        'BRANCH_TAGS': json.dumps(LINE_RULES)})
    check_calls('scheduled_run_starts_every_release_tag', open(log).read().splitlines(), [
        'gh workflow run docker.yml --ref 1.x',
        'gh workflow run docker.yml --ref 2.x',
        'gh workflow run docker.yml --ref master -f ref=1-v1.4.2',
        'gh workflow run docker.yml --ref master -f ref=2-v2.0.5',
    ])

# A push of the base branch regenerates the version branches from the pushed
# commit and builds every branch the command moved, with build=true; git
# answers before and after the command with the heads it would have, and the
# command records the commit it was given.
versions = workflow['jobs']['versions']
check_calls('versions_runs_after_the_deploy_of_a_push_of_the_base',
            (versions.get('needs'), versions.get('if')),
            ('deploy', "${{ !cancelled() && needs.deploy.result == 'success' && github.event_name == 'push' && "
                       "inputs.version-branches != '' && github.ref_name == inputs.version-base }}"))


def job_results(conditions, needs, outcomes, context):
    """Which jobs run, as GitHub decides it: a condition without a status
    function means `success() && <condition>`, and success() holds only where
    every job before it in the chain of `needs` succeeded, so a skipped job
    skips every job after it whose condition reads no status. `outcomes` names
    the result of a job that runs, success where it names none."""
    import re
    results = {}

    def ancestors(job):
        found = set()
        for need in needs.get(job, []):
            found |= {need} | ancestors(need)
        return found

    for job in conditions:
        def value(path, job=job):
            parts = path.split('.')
            if parts[0] == 'needs' and parts[2] == 'result':
                return results[parts[1]]
            return context[path]
        condition = conditions[job] or ''
        condition = condition.strip().removeprefix('${{').removesuffix('}}').strip() or 'true'
        if not re.search(r'\b(success|failure|always|cancelled)\(', condition):
            condition = f'success() && ({condition})'
        expression = re.sub(r"\b(?:github|inputs|needs)(?:\.[A-Za-z0-9_-]+)+", lambda m: f'value({m.group(0)!r})', condition)
        expression = expression.replace('&&', ' and ').replace('||', ' or ')
        expression = re.sub(r'!(?!=)', ' not ', expression)
        runs = eval(expression, {'value': value, 'true': True, 'cancelled': lambda: False, 'always': lambda: True,
                                 'success': lambda job=job: all(results[a] == 'success' for a in ancestors(job)),
                                 'failure': lambda job=job: any(results[a] == 'failure' for a in ancestors(job))})
        results[job] = outcomes.get(job, 'success') if runs else 'skipped'
    return results


# The conditions of check, build, test, deploy and versions, evaluated: a push of
# the base branch of a caller without test-jobs skips the job test, and versions
# still runs after the deploy (review of scratch 1.1.27: with a condition
# without a status function, versions was skipped after every such push).
chain = ('check', 'build', 'test', 'deploy', 'versions')
conditions = {job: workflow['jobs'][job].get('if') for job in chain}
needs = {job: ([n] if isinstance(n, str) else list(n or [])) for job in chain for n in [workflow['jobs'][job].get('needs')]}
push = {'github.event_name': 'push', 'github.ref_name': 'master', 'inputs.version-branches': 'make branches',
        'inputs.version-base': 'master', 'needs.check.outputs.build': 'true', 'needs.check.outputs.test-jobs': '[]'}
for name, context, outcomes, ran in (
        ('versions_runs_after_a_push_without_test_jobs', push, {}, True),
        ('versions_runs_after_a_push_with_passed_test_jobs', {**push, 'needs.check.outputs.test-jobs': '["npm test"]'}, {}, True),
        ('versions_skips_after_a_failed_test_job', {**push, 'needs.check.outputs.test-jobs': '["npm test"]'},
         {'test': 'failure'}, False),
        ('versions_skips_after_a_failed_build', push, {'build': 'failure'}, False),
        ('versions_skips_a_scheduled_run', {**push, 'github.event_name': 'schedule'}, {}, False),
        ('versions_skips_another_branch', {**push, 'github.ref_name': 'feature'}, {}, False)):
    check_calls(name, job_results(conditions, needs, outcomes, context)['versions'] != 'skipped', ran)
# the evaluation reproduces the regression: the former condition skips versions after a push without test-jobs
former = {**conditions, 'versions': "github.event_name == 'push' && inputs.version-branches != '' && github.ref_name == inputs.version-base"}
check_calls('former_versions_condition_skipped_after_a_push_without_test_jobs',
            job_results(former, needs, {}, push)['versions'], 'skipped')
versions_checkout = next(s for s in versions['steps'] if s.get('uses', '').startswith('actions/checkout'))
check_calls('versions_checkout_reads_the_history', (versions_checkout.get('with') or {}).get('fetch-depth'), 0)
versions_step = next(s for s in versions['steps'] if s.get('name', '').startswith('regenerate the version branches'))
check_calls('versions_gets_the_pushed_commit', versions_step['env'].get('BASE_COMMIT'), '${{ github.sha }}')
with tempfile.TemporaryDirectory() as d:
    log = os.path.join(d, 'calls')
    moved = os.path.join(d, 'moved')
    before = ''.join(f'{c} refs/heads/{b}\\n' for b, c in (('new', 'a1'), ('new-33', 'b1'), ('new-34', 'c1'), ('33', 'd1')))
    after = ''.join(f'{c} refs/heads/{b}\\n' for b, c in (('new', 'a1'), ('new-33', 'b2'), ('new-34', 'c2'), ('new-35', 'e2'),
                                                          ('33', 'd1'), ('feature-x', 'f2')))
    open(os.path.join(d, 'git'), 'w').write(f'''#!/bin/sh
case "$1" in
  ls-remote) if [ -e {moved} ]; then printf "{after}"; else printf "{before}"; fi ;;
  *) echo "git $*" >> {log} ;;
esac
''')
    open(os.path.join(d, 'gh'), 'w').write(f'#!/bin/sh\necho "gh $*" >> {log}\n')
    for tool in ('git', 'gh'):
        os.chmod(os.path.join(d, tool), 0o755)
    subprocess.run([sys.executable, '-c', versions_step['run']], check=True, capture_output=True, text=True,
                   env={**os.environ, 'PATH': d + ':' + os.environ['PATH'], 'REF_NAME': 'new', 'BASE_COMMIT': 'a1',
                        'SCRIPT': f'echo "script from $BASE_COMMIT" >> {log}; touch {moved}',
                        'BRANCH_TAGS': json.dumps(BRANCH_RULES + [{'branch': '([0-9]+)', 'suffix': '-\\1'}])})
    check_calls('versions_builds_every_branch_the_command_moved', open(log).read().splitlines(), [
        'git config user.name github-actions[bot]',
        'git config user.email 41898282+github-actions[bot]@users.noreply.github.com',
        'script from a1',
        'gh workflow run docker.yml --ref new-33 -f build=true',
        'gh workflow run docker.yml --ref new-34 -f build=true',
        'gh workflow run docker.yml --ref new-35 -f build=true',
    ])

# A called workflow gets at most the rights of the caller's token, and GitHub
# checks the `permissions` of every job at start, also of a job whose `if` is
# false: a job asking for more ends every run of a read-only repository in
# startup_failure. The rights come from the caller, which grants them only
# where it needs them (a caller with `branch-tags` grants `actions: write`).
# Lowering is the one exception: every caller grants `contents: read`, without
# which its checkout fails, so a job may restrict itself to that.
check_calls('no_job_asks_for_more_than_reading',
            [job for job, body in workflow['jobs'].items()
             if 'permissions' in body and body['permissions'] != {'contents': 'read'}], [])

# The job `build` runs `npm ci` and the test, third-party code: its token reads
# the repository and nothing else, and the checkout leaves no token behind in
# .git/config that such code could push with (review of parlwin 1.10.0).
check_calls('build_reads_the_repository_only', workflow['jobs']['build'].get('permissions'), {'contents': 'read'})
build_checkout = next(s for s in workflow['jobs']['build']['steps'] if s.get('uses', '').startswith('actions/checkout'))
check_calls('build_checkout_keeps_no_token', (build_checkout.get('with') or {}).get('persist-credentials'), False)

# A failed architecture must not cancel the other legs, so a red pipeline shows
# the result of every architecture. Publication still needs every leg: `deploy`
# runs only after all legs of `build` succeeded, and with `test-jobs` all test
# jobs; without `test-jobs` the job test is skipped, which `deploy` accepts.
check_calls('every_matrix_strategy_sets_fail_fast_false',
            [job for job, body in workflow['jobs'].items()
             if 'matrix' in (body.get('strategy') or {}) and (body['strategy'].get('fail-fast') is not False)], [])
# A test job is meant to take 15 minutes: every test job ends after 20, so a pull
# that Docker Hub keeps limiting or a hung test fails the run there. The job build
# has no limit yet: several callers build for longer than 20 minutes.
check_calls('test_job_ends_after_20_minutes',
            {job: workflow['jobs'][job].get('timeout-minutes') for job in ('build', 'test')}, {'build': None, 'test': 20})
check_calls('deploy_needs_every_leg_of_build_and_of_test',
            (workflow['jobs']['deploy'].get('needs'), workflow['jobs']['deploy'].get('if')),
            (['build', 'test'], "${{ !cancelled() && needs.build.result == 'success' && "
                                "(needs.test.result == 'success' || needs.test.result == 'skipped') }}"))

# Every scheduled run enables the calling workflow through the API; a token
# without `actions: write` leaves a warning and fails nothing.
keep_alive = next(s for s in workflow['jobs']['check']['steps'] if s.get('name') == 'keep the scheduled workflow enabled')
check_calls('keep_alive_runs_on_schedule', keep_alive.get('if'), "github.event_name == 'schedule'")
for name, answer, expected in (('keep_alive_enables_the_calling_workflow', 0, 0),
                               ('keep_alive_without_rights_warns', 1, 0)):
    with tempfile.TemporaryDirectory() as d:
        log = os.path.join(d, 'calls')
        open(os.path.join(d, 'gh'), 'w').write(f'#!/bin/sh\necho "gh $*" >> {log}\nexit {answer}\n')
        os.chmod(os.path.join(d, 'gh'), 0o755)
        run = subprocess.run(['bash', '-e', '-c', keep_alive['run']], capture_output=True, text=True,
                             env={**os.environ, 'PATH': d + ':' + os.environ['PATH'], 'REPOSITORY': 'mwaeckerlin/x',
                                  'WORKFLOW_REF': 'mwaeckerlin/x/.github/workflows/docker.yml@refs/heads/master'})
        check_calls(name, (open(log).read().splitlines(), run.returncode, '::warning::' in run.stdout),
                    (['gh api -X PUT repos/mwaeckerlin/x/actions/workflows/docker.yml/enable'], expected, bool(answer)))

# A test may build an image from a submodule; without the submodules the
# checkout has no Dockerfile there and the test fails before it starts.
checkout = next(s for s in workflow['jobs']['build']['steps'] if s.get('uses', '').startswith('actions/checkout'))
check_calls('build_checkout_includes_submodules', (checkout.get('with') or {}).get('submodules'), 'recursive')

# A start by the scheduled run checks the sources, and the tag of the version
# of the commit: the start with build=true that the job versions sends after a
# push of the base branch is replaced by a later start of the scheduled run
# while it waits, so without that tag a new commit would wait for a changed
# parent or for `rebuild-days`. A stand-in for docker answers `compose config`,
# the manifests and the labels of the published image, whose record of its
# sources is the current one.
decide = next(s for s in workflow['jobs']['check']['steps'] if s.get('id') == 'decide')
check_calls('decide_gets_the_tag_of_the_version', decide['env'].get('VERSIONED'), '${{ steps.select.outputs.versioned }}')
with tempfile.TemporaryDirectory() as d, tempfile.TemporaryDirectory() as project:
    open(os.path.join(project, 'docker-compose.yml'), 'w').write(BRANCHES)
    open(os.path.join(project, 'Dockerfile'), 'w').write('FROM mwaeckerlin/parent\n')
    json.dump({'name': 'x', 'version': '1.1.3'}, open(os.path.join(project, 'package.json'), 'w'))
    output = os.path.join(d, 'select-output')
    subprocess.run([sys.executable, '-c', select], cwd=project, check=True, capture_output=True, text=True,
                   env={**os.environ, 'GITHUB_OUTPUT': output, 'ARCH': 'amd64', 'RUNNER_TEMP': d, 'REF_NAME': 'new-33',
                        'GITHUB_RUN_ID': RUN_ID, 'RELEASE': '', 'BUILD_DATE': '20261101', 'BRANCH_TAGS': json.dumps(
                            [{'branch': 'new-([0-9]+)', 'suffix': '-nc\\1', 'aliases': ['-\\1'], 'version': 'v'}])})
    selected = dict(l.split('=', 1) for l in open(output).read().splitlines())
    check_calls('select_names_the_tag_of_the_version', json.loads(selected['versioned']), ['mwaeckerlin/x:nginx-nc33-v1.1.3'])
    parent_raw = '{"parent": 1}'
    record = {'org.mwaeckerlin.parents': json.dumps(
                  {'mwaeckerlin/parent:latest': 'sha256:' + hashlib.sha256(parent_raw.encode()).hexdigest()},
                  separators=(',', ':')),
              'org.mwaeckerlin.downloads': '{}',
              'org.mwaeckerlin.built': datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')}
    published = os.path.join(d, 'published')
    limited = os.path.join(d, 'limited')
    counted = os.path.join(d, 'counted')
    open(limited, 'w').close()
    open(os.path.join(d, 'docker'), 'w').write(f'''#!{sys.executable}
import json, os, sys
args = sys.argv[1:]
if args[:2] == ['compose', 'config']:
    print(json.dumps({{'services': {{'nginx': {{'build': {{'context': '.'}}, 'image': 'mwaeckerlin/x:nginx'}}}}}}))
elif args[:3] == ['buildx', 'imagetools', 'inspect']:
    reference = args[3]
    if reference in open({limited!r}).read().split():
        open({counted!r}, 'a').write('x')
        sys.exit('ERROR: ' + reference + ': 429 Too Many Requests')
    if reference == 'mwaeckerlin/parent:latest':
        sys.stdout.write({parent_raw!r})
    elif reference not in open({published!r}).read().split():
        sys.exit('ERROR: ' + reference + ': not found')
    elif '--raw' in args:
        print(json.dumps({{'manifests': []}}))
    else:
        print(json.dumps({{'created': '2026-11-01T00:00:00Z', 'config': {{'Labels': {record!r}}}}}))
''')
    os.chmod(os.path.join(d, 'docker'), 0o755)

    def decided(tags, event='workflow_dispatch', actor='github-actions[bot]', limit=()):
        open(published, 'w').write(' '.join(tags))
        open(limited, 'w').write(' '.join(limit))
        open(counted, 'w').close()
        result = os.path.join(d, 'decide-output')
        open(result, 'w').close()
        run = subprocess.run([sys.executable, '-c', decide['run']], cwd=project, capture_output=True, text=True,
                             env={**os.environ, 'PATH': d + ':' + os.environ['PATH'], 'GITHUB_OUTPUT': result,
                                  'SERVICES': selected['services'], 'PUBLISH': selected['publish'],
                                  'VERSIONED': selected['versioned'], 'EVENT': event,
                                  'ACTOR': actor, 'FORCE': '', 'REBUILD_DAYS': '7', 'NOW': '',
                                  'LOOKUP_BACKOFF': '0,0'})
        found = dict(l.split('=', 1) for l in open(result).read().splitlines() if '=' in l)
        return found.get('build'), run.returncode, run.stdout + run.stderr

    build, code, out = decided(['mwaeckerlin/x:nginx-nc33', 'mwaeckerlin/x:nginx-nc33-v1.1.3'])
    check_calls('scheduled_start_of_a_published_version_does_not_build', (build, code), ('false', 0))
    build, code, out = decided(['mwaeckerlin/x:nginx-nc33'])
    check_calls('scheduled_start_of_a_new_version_builds',
                (build, code, 'mwaeckerlin/x:nginx-nc33-v1.1.3, the version of this commit, is not published yet' in out),
                ('true', 0, True))

    # Docker Hub counts every manifest GET as a pull and answers 429 above the
    # limit of the account. The lookups run logged in, a 429 is repeated after the
    # backoff, and a scheduled run that stays limited decides nothing: it builds
    # nothing and does not fail. A run that always builds goes on.
    names = [s.get('name') or s.get('uses') for s in workflow['jobs']['check']['steps']]
    check_calls('login_precedes_the_lookups',
                (names.index('docker/login-action@v4') < names.index('decide whether a source of the images changed')), True)
    for limit in (['mwaeckerlin/parent:latest'], ['mwaeckerlin/x:nginx-nc33']):
        build, code, out = decided(['mwaeckerlin/x:nginx-nc33', 'mwaeckerlin/x:nginx-nc33-v1.1.3'], limit=limit)
        check_calls(f'scheduled_run_limited_on_{limit[0]}_decides_nothing',
                    (build, code, open(counted).read(), '::warning::' in out, '::error::' in out),
                    ('false', 0, 'xxx', True, False))
    build, code, out = decided(['mwaeckerlin/x:nginx-nc33'], event='push', actor='marc', limit=['mwaeckerlin/parent:latest'])
    check_calls('push_run_limited_on_a_parent_still_builds', (build, code, 'it is not recorded' in out), ('true', 0, True))

    # The steps that pull the recorded parents, read the pushed images back and
    # keep the replaced image repeat a 429 and then fail; an answer that never
    # came proves nothing. A stand-in for docker answers 429 a given number of
    # times, then the image with the labels of the record.
    state = os.path.join(d, 'answers')
    open(os.path.join(d, 'docker'), 'w').write(f'''#!{sys.executable}
import json, sys
args = sys.argv[1:]
if args[:1] == ['tag']:
    sys.exit(0)
left = int(open({state!r}).read() or 0)
open({state!r} + '.calls', 'a').write('x')
if left > 0:
    open({state!r}, 'w').write(str(left - 1))
    sys.exit('Error response from daemon: 429 Too Many Requests')
if args[:1] == ['pull']:
    sys.exit(0)
print(json.dumps({{'created': '2026-11-01T00:00:00Z', 'config': {{'Labels': {{'a': '1', 'org.mwaeckerlin.built': 'now'}}}}}}))
''')
    os.chmod(os.path.join(d, 'docker'), 0o755)
    steps = {s.get('name'): s for job in ('build', 'deploy') for s in workflow['jobs'][job]['steps']}
    pull_step = steps['pull the parent images the check recorded']
    prove_step = steps['prove that the pushed images carry the labels of their sources']
    keep_step = steps['keep the image that is replaced under the day it was built']

    def limited_step(step, answers, **env):
        open(state, 'w').write(str(answers))
        open(state + '.calls', 'w').close()
        run = subprocess.run([sys.executable, '-c', step['run']], cwd=project, capture_output=True, text=True,
                             env={**os.environ, 'PATH': d + ':' + os.environ['PATH'], 'LOOKUP_BACKOFF': '0,0,0', **env})
        return run.returncode, len(open(state + '.calls').read()), run.stdout + run.stderr

    pull_env = {'RECORD': json.dumps({'org.mwaeckerlin.parents': json.dumps({'mwaeckerlin/parent:latest': 'sha256:00'})})}
    record_env = {'RECORD': json.dumps({'a': '1', 'org.mwaeckerlin.built': 'now'}),
                  'STAGE': json.dumps([['mwaeckerlin/x:nginx', 'mwaeckerlin/x:nginx-run1']]), 'ARCH': 'amd64'}
    for name, step, env in (('pull', pull_step, pull_env), ('read_back', prove_step, record_env),
                            ('keep_replaced', keep_step, {'PUBLISH': json.dumps([{'tags': ['mwaeckerlin/x:nginx']}])})):
        code, calls, out = limited_step(step, 99, **env)
        check_calls(f'{name}_fails_after_the_repeated_429', (code, calls, '::error::' in out), (1, 4, True))
    code, calls, out = limited_step(pull_step, 2, **pull_env)
    check_calls('pull_repeats_a_429_and_succeeds', (code, calls), (0, 3))
    code, calls, out = limited_step(prove_step, 2, **record_env)
    check_calls('read_back_repeats_a_429_and_succeeds', (code, calls, 'carries the labels' in out), (0, 3, True))

# The optional input `pre-build` names a command of the repository that runs before the
# images are selected and built, in the job check and in every job build, and
# exports build arguments through $GITHUB_ENV. Absent, the step does not run
# and the workflow behaves as before; present, its exports reach the later
# steps and its failure fails the job. The workflow names no child project.
pre_build = workflow[True]['workflow_call']['inputs'].get('pre-build', {})
check_calls('pre_build_input_defaults_to_none', (pre_build.get('type'), pre_build.get('default')), ('string', ''))
for job in ('check', 'build'):
    names = [s.get('name') for s in workflow['jobs'][job]['steps']]
    position = names.index('run the command before the build') if 'run the command before the build' in names else -1
    check_calls(f'pre_build_runs_in_{job}_between_checkout_and_select',
                (position, names[position + 1] if position >= 0 else None,
                 workflow['jobs'][job]['steps'][0].get('uses', '').startswith('actions/checkout')),
                (1, 'select the images and tags of this repository', True))
    step = workflow['jobs'][job]['steps'][position]
    check_calls(f'pre_build_absent_skips_the_step_in_{job}', (step.get('if'), step['env']), ("inputs.pre-build != ''",
                                                                                         {'PRE_BUILD': '${{ inputs.pre-build }}'}))


def pre_build_run(command):
    """Runs the step with `command` as the input, with a file standing in for $GITHUB_ENV."""
    step = next(s for s in workflow['jobs']['check']['steps'] if s.get('name') == 'run the command before the build')
    with tempfile.TemporaryDirectory() as d:
        open(os.path.join(d, 'prepare.sh'), 'w').write('echo "FIRST=one" >> "$GITHUB_ENV"\necho "SECOND=two words" >> "$GITHUB_ENV"\n')
        run = subprocess.run(['bash', '-e', '-c', step['run']], cwd=d, capture_output=True, text=True,
                             env={**os.environ, 'PRE_BUILD': command, 'GITHUB_ENV': os.path.join(d, 'env')})
        exported = open(os.path.join(d, 'env')).read().splitlines() if os.path.exists(os.path.join(d, 'env')) else []
        return run.returncode, exported


check_calls('pre_build_present_exports_through_github_env', pre_build_run('bash prepare.sh'),
            (0, ['FIRST=one', 'SECOND=two words']))
check_calls('pre_build_failure_fails_the_step', pre_build_run('false; echo REACHED=1 >> "$GITHUB_ENV"'), (1, []))
check_calls('pre_build_names_no_child_project',
            [word for word in ('nextcloud', 'php') if word in json.dumps(pre_build).lower() + json.dumps(workflow['jobs']['check']['steps'][1]).lower()],
            [])

# The optional input `compose-profiles` reaches every compose call of the jobs
# check, build and test as COMPOSE_PROFILES, so the three select the same images
# and `npm run deploy` pushes the services of the named profiles too.
compose_profiles = workflow[True]['workflow_call']['inputs'].get('compose-profiles', {})
check_calls('compose_profiles_input_defaults_to_none', (compose_profiles.get('type'), compose_profiles.get('default')),
            ('string', ''))
check_calls('compose_profiles_reach_check_build_and_test',
            {job: (workflow['jobs'][job].get('env') or {}).get('COMPOSE_PROFILES') for job in ('check', 'build', 'test')},
            {job: '${{ inputs.compose-profiles }}' for job in ('check', 'build', 'test')})

# The optional input `test-jobs` lists test commands for a repository whose
# tests make one job too long. Absent (`[]`), the job build tests before its
# push as before and the job test does not run. Present, the job build skips
# its test and pushes, and the job test runs every command per architecture on
# the pushed images, pulled under the names of the compose file.
test_jobs = workflow[True]['workflow_call']['inputs'].get('test-jobs', {})
check_calls('test_jobs_input_defaults_to_none', (test_jobs.get('type'), test_jobs.get('default')), ('string', '[]'))
read_test_jobs = next((s for s in workflow['jobs']['check']['steps'] if s.get('id') == 'test-jobs'), {})
check_calls('check_reads_the_test_jobs_into_its_output',
            (read_test_jobs.get('env'), workflow['jobs']['check']['outputs'].get('test-jobs')),
            ({'TEST_JOBS': '${{ inputs.test-jobs }}'}, '${{ steps.test-jobs.outputs.commands }}'))


def read_test_jobs_run(value):
    """Runs the step that reads `test-jobs` with `value` as the input; returns its status and the output it wrote."""
    if 'run' not in read_test_jobs:
        return None, 'the job check has no step test-jobs'
    with tempfile.TemporaryDirectory() as d:
        output = os.path.join(d, 'output')
        run = subprocess.run([sys.executable, '-c', read_test_jobs['run']], capture_output=True, text=True,
                             env={**os.environ, 'TEST_JOBS': value, 'GITHUB_OUTPUT': output})
        return run.returncode, open(output).read() if os.path.exists(output) else ''


for name, value in (('default', '[]'), ('empty', ''), ('blank_list', '[ ]')):
    check_calls(f'test_jobs_{name}_means_none', read_test_jobs_run(value), (0, 'commands=[]\n'))
check_calls('test_jobs_list_passes_unchanged', read_test_jobs_run('["npm run a", "npm run b"]'),
            (0, 'commands=["npm run a", "npm run b"]\n'))
for name, value in (('no_json', 'npm test'), ('no_list', '"npm test"'), ('empty_command', '["npm test", " "]'),
                    ('no_string', '[1]')):
    check_calls(f'test_jobs_{name}_fails_the_check', read_test_jobs_run(value), (1, ''))
build_by_name = {s.get('name'): s for s in workflow['jobs']['build']['steps'] if s.get('name')}
check_calls('build_tests_only_without_test_jobs',
            [build_by_name.get(name, {}).get('if') for name in
             ('install the development dependencies', 'test', 'name a test that built an image once more')],
            ["inputs.test != '' && needs.check.outputs.test-jobs == '[]' && hashFiles('package-lock.json') != ''",
             "inputs.test != '' && needs.check.outputs.test-jobs == '[]'",
             "inputs.test != '' && needs.check.outputs.test-jobs == '[]'"])
check_calls('build_pushes_in_both_ways', 'if' in build_by_name.get('deploy under the architecture tag', {'if': 'missing'}), False)
test_job = workflow['jobs'].get('test', {})
test_checkout = next((s for s in test_job.get('steps', []) if s.get('uses', '').startswith('actions/checkout')), {})
check_calls('test_job_runs_only_with_test_jobs',
            (test_job.get('needs'), test_job.get('if'), test_job.get('permissions'),
             (test_checkout.get('with') or {}).get('persist-credentials'), (test_job.get('strategy') or {}).get('matrix')),
            (['check', 'build'], "needs.check.outputs.test-jobs != '[]'", {'contents': 'read'}, False,
             {'arch': '${{ fromJSON(inputs.architectures) }}', 'command': '${{ fromJSON(needs.check.outputs.test-jobs) }}'}))
test_by_name = {s.get('name'): s for s in test_job.get('steps', []) if s.get('name')}
check_calls('test_job_selects_the_images_it_pulls',
            ([s.get('id') for s in test_job.get('steps', []) if s.get('id')],
             test_by_name.get('pull the images the job build pushed under their own names', {}).get('env')),
            (['select'], {'STAGE': '${{ steps.select.outputs.stage }}', 'ARCH': '${{ matrix.arch }}'}))
check_calls('test_job_installs_only_with_a_lock_file',
            (test_by_name.get('install the development dependencies', {}).get('if'),
             test_by_name.get('install the development dependencies', {}).get('run')),
            ("hashFiles('package-lock.json') != ''", 'npm ci'))
check_calls('test_job_runs_its_command', (test_by_name.get('test', {}).get('env'), test_by_name.get('test', {}).get('run')),
            ({'TEST': '${{ matrix.command }}', 'GITHUB_TOKEN': '${{ github.token }}'}, 'bash -c "$TEST"'))

# The token reaches only the two test steps, through their env, never through a script.
carriers = [('workflow', None)] if 'GITHUB_TOKEN' in (workflow.get('env') or {}) else []
for job, body in workflow['jobs'].items():
    if 'GITHUB_TOKEN' in (body.get('env') or {}):
        carriers.append((job, None))
    carriers += [(job, s.get('name'), s['env']['GITHUB_TOKEN']) for s in body.get('steps', [])
                 if 'GITHUB_TOKEN' in (s.get('env') or {})]
check_calls('only_the_test_steps_get_the_github_token', carriers,
            [('build', 'test', '${{ github.token }}'), ('test', 'test', '${{ github.token }}')])
# under another name or as an input of an action, the token reaches no other
# step of the jobs that run third-party code
check_calls('no_other_step_of_build_or_test_gets_the_token',
            [(job, s.get('name') or s.get('uses'), key) for job in ('build', 'test') for s in workflow['jobs'][job]['steps']
             for key, value in {**(s.get('env') or {}), **(s.get('with') or {})}.items()
             if re.search(r'github\.token|secrets\.GITHUB_TOKEN', str(value))],
            [('build', 'test', 'GITHUB_TOKEN'), ('test', 'test', 'GITHUB_TOKEN')])
check_calls('no_script_expands_a_token',
            [(job, s.get('name')) for job, body in workflow['jobs'].items() for s in body.get('steps', [])
             if re.search(r'\$\{\{[^}]*token', s.get('run', ''), re.IGNORECASE)], [])
pull_names = [s.get('name') for s in test_job.get('steps', [])]
check_calls('test_job_pulls_before_it_tests',
            'pull the images the job build pushed under their own names' in pull_names and 'test' in pull_names
            and pull_names.index('pull the images the job build pushed under their own names') < pull_names.index('test'), True)
# the job keeps the free space of the runner and shows it before and after the test
check_calls('test_job_shows_the_free_disk_space',
            [(s.get('name'), s.get('if'), s.get('run')) for s in test_job.get('steps', []) if 'df -h' in (s.get('run') or '')],
            [('show the free disk space', None, 'df -h /'), ('show the free disk space after the test', 'always()', 'df -h /')])


def test_job_pull(answer):
    """Runs the pull step of the job test with a stand-in for docker that answers every pull with `answer`
    (a status and a message); returns the status of the step and the calls."""
    step = test_by_name.get('pull the images the job build pushed under their own names')
    if step is None:
        return None, ['the job test has no pull step']
    with tempfile.TemporaryDirectory() as d:
        log = os.path.join(d, 'calls')
        status, message = answer
        open(os.path.join(d, 'docker'), 'w').write(
            f'#!/bin/sh\necho "docker $*" >> {log}\n'
            f'case "$1" in pull) echo "{message}" >&2; exit {status} ;; esac\n')
        os.chmod(os.path.join(d, 'docker'), 0o755)
        run = subprocess.run([sys.executable, '-c', step['run']], capture_output=True, text=True,
                             env={**os.environ, 'PATH': d + ':' + os.environ['PATH'], 'STAGE': STAGE, 'ARCH': 'arm64',
                                  'LOOKUP_BACKOFF': '0,0'})
        return run.returncode, open(log).read().splitlines() if os.path.exists(log) else []


check_calls('test_job_pulls_the_pushed_images_under_their_names', test_job_pull((0, '')), (0, [
    'docker pull --quiet mwaeckerlin/x:nginx-33-arm64',
    'docker tag mwaeckerlin/x:nginx-33-arm64 mwaeckerlin/x:nginx',
    'docker pull --quiet mwaeckerlin/x:latest-arm64',
    'docker tag mwaeckerlin/x:latest-arm64 mwaeckerlin/x:latest',
]))
check_calls('test_job_fails_where_an_image_is_missing', test_job_pull((1, 'manifest unknown')),
            (1, ['docker pull --quiet mwaeckerlin/x:nginx-33-arm64']))
check_calls('test_job_repeats_a_429_then_fails', test_job_pull((1, 'toomanyrequests: 429 Too Many Requests')),
            (1, ['docker pull --quiet mwaeckerlin/x:nginx-33-arm64'] * 3))

# The optional input `test-evidence` names the files a failed test leaves for
# its diagnosis. Right after the step `test` of the job build and of the job
# test, a step uploads them as an artifact, only when a step of the job failed
# and the input is set; in the job build only where that job runs the test. The
# name is unique per matrix job and attempt, a path without files fails nothing,
# files below a directory whose name starts with a dot are included, and the
# artifact is kept 14 days. The workflow names no project that uses it.
test_evidence = workflow[True]['workflow_call']['inputs'].get('test-evidence', {})
check_calls('test_evidence_input_defaults_to_none', (test_evidence.get('type'), test_evidence.get('default')), ('string', ''))
EVIDENCE = {'name': 'test-evidence-${{ matrix.arch }}-${{ strategy.job-index }}-${{ github.run_attempt }}',
            'path': '${{ inputs.test-evidence }}', 'if-no-files-found': 'ignore', 'include-hidden-files': True,
            'retention-days': 14}
for job, condition in (('build', "failure() && inputs.test-evidence != '' && inputs.test != '' "
                                 "&& needs.check.outputs.test-jobs == '[]'"),
                       ('test', "failure() && inputs.test-evidence != ''")):
    steps = workflow['jobs'][job]['steps']
    names = [s.get('name') for s in steps]
    after = steps[names.index('test') + 1] if 'test' in names and names.index('test') + 1 < len(steps) else {}
    check_calls(f'test_evidence_uploads_after_the_failed_test_in_{job}',
                (after.get('name'), after.get('if'), after.get('uses'), after.get('with')),
                ('keep the evidence of the failed test', condition, 'actions/upload-artifact@v7', EVIDENCE))
check_calls('test_evidence_names_no_child_project',
            [word for word in ('nextcloud', 'test-results', 'talk') if word in
             (json.dumps(test_evidence) + json.dumps([s for job in ('build', 'test') for s in workflow['jobs'][job]['steps']
                                                      if s.get('name') == 'keep the evidence of the failed test'])).lower()],
            [])

print(f'\n==> Workflow contract results: {passed} passed, {failed} failed')
sys.exit(1 if failed else 0)
EOF
