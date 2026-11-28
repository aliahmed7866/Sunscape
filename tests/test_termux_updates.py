"""Exercise updates against real Git repositories with phone-side changes."""
import os
from pathlib import Path
import shlex
import shutil
import subprocess

import pytest

ROOT = Path(__file__).resolve().parents[1]
BASH = shutil.which('bash')


def git(root, *args):
    return subprocess.check_output(['git', '-C', str(root), *args], text=True).strip()


def commit(root, message):
    git(root, 'add', '.')
    git(root, '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid', 'commit', '-m', message)


@pytest.fixture
def checkout(tmp_path):
    origin = tmp_path / 'origin'
    origin.mkdir()
    git(origin, 'init', '-b', 'main')
    shutil.copytree(ROOT / 'termux', origin / 'termux')
    # Keep installer side effects observable without invoking Termux or pip.
    (origin / 'termux/install-service.sh').write_text('touch "$HOME/install-called"\n')
    (origin / 'termux/install-boot.sh').write_text('touch "$HOME/boot-called"\n')
    (origin / 'app.py').write_text('# original application\n')
    commit(origin, 'initial')
    phone = tmp_path / 'phone'
    subprocess.run(['git', 'clone', str(origin), str(phone)], check=True, capture_output=True)
    git(phone, 'config', 'core.fileMode', 'true')
    # Upstream modifies the same script that the installer chmods locally.
    script = origin / 'termux/auto-deploy.sh'
    script.write_text(script.read_text() + '\n# new upstream revision\n')
    commit(origin, 'upstream update')
    prefix = tmp_path / 'prefix'
    service = prefix / 'var/service/sunscape'
    service.mkdir(parents=True)
    (service / 'down').touch()
    bin_dir = tmp_path / 'bin'
    bin_dir.mkdir()
    # Stop only the watcher's final re-exec so the real deploy_once runs once.
    (bin_dir / 'bash').write_text('#!/bin/sh\ncase "$1" in */auto-deploy.sh) exit 0;; esac\nexec ' + shlex.quote(BASH) + ' "$@"\n')
    (bin_dir / 'sleep').write_text('#!/bin/sh\nexit 0\n')
    for name in ('sv', 'sv-enable'):
        (bin_dir / name).write_text('#!/bin/sh\nprintf "%s\\n" "$*" >> "$HOME/supervisor-calls"\nexit 0\n')
    for file in bin_dir.iterdir():
        file.chmod(0o700)
    env = {**os.environ, 'HOME': str(tmp_path), 'SUNSCAPE_APP_DIR': str(phone), 'SUNSCAPE_BRANCH': 'main',
           'PREFIX': str(prefix), 'SVDIR': str(prefix / 'var/service'),
           'SUNSCAPE_DEPLOY_STATE_DIR': str(tmp_path / 'deploy-state'),
           'PATH': str(bin_dir) + ':' + os.environ['PATH']}
    def run(name, *args):
        return subprocess.run([BASH, str(phone / 'termux' / name), *args], env=env,
                              capture_output=True, text=True, timeout=10)
    return origin, phone, run, tmp_path


@pytest.mark.parametrize('script', ['update-service.sh', 'auto-deploy.sh'])
def test_mode_only_change_does_not_block_fast_forward(checkout, script):
    origin, phone, run, home = checkout
    (phone / 'termux/auto-deploy.sh').chmod(0o755)
    assert git(phone, 'status', '--porcelain')
    result = run(script)
    assert result.returncode == 0, result.stdout + result.stderr
    assert git(phone, 'rev-parse', 'HEAD') == git(origin, 'rev-parse', 'HEAD')
    assert not git(phone, '-c', 'core.fileMode=false', 'status', '--porcelain')
    assert not git(phone, 'stash', 'list')
    if script == 'update-service.sh':
        assert (home / 'install-called').exists()
    else:
        assert 'Sunscape remains off' in result.stdout
        assert (home / 'prefix/var/service/sunscape/down').exists()


@pytest.mark.parametrize('script', ['update-service.sh', 'auto-deploy.sh'])
@pytest.mark.parametrize('change', ['content', 'staged-content', 'staged-mode'])
def test_real_local_edits_still_block_update(checkout, script, change):
    origin, phone, run, home = checkout
    app = phone / 'app.py'
    if change == 'staged-mode':
        git(phone, 'update-index', '--chmod=+x', 'app.py')
    else:
        app.write_text('# my phone edits\n')
        if change == 'staged-content':
            git(phone, 'add', 'app.py')
    before = git(phone, 'rev-parse', 'HEAD')
    original = app.read_bytes()
    diff = git(phone, 'diff', '--cached')
    result = run(script)
    assert 'app.py' in result.stdout + result.stderr
    assert git(phone, 'rev-parse', 'HEAD') == before
    assert app.read_bytes() == original
    assert git(phone, 'diff', '--cached') == diff
    assert not git(phone, 'stash', 'list')
    assert not (home / 'install-called').exists()


def test_watcher_install_does_not_modify_checkout_permissions(checkout):
    origin, phone, run, home = checkout
    script = phone / 'termux/auto-deploy.sh'
    assert not (script.stat().st_mode & 0o111)
    result = run('install-auto-deploy.sh')
    assert result.returncode == 0, result.stdout + result.stderr
    assert not git(phone, 'status', '--porcelain')
    runner = home / 'prefix/var/service/sunscape-deploy/run'
    assert 'exec bash ' in runner.read_text()
    assert runner.stat().st_mode & 0o111


def test_refresh_migrates_old_watcher_without_turning_it_on(checkout):
    origin, phone, run, home = checkout
    service = home / 'prefix/var/service/sunscape-deploy'
    service.mkdir(parents=True)
    (service / 'down').touch()
    runner = service / 'run'
    runner.write_text('#!/bin/sh\nexec "' + str(phone / 'termux/auto-deploy.sh') + '"\n')
    result = run('install-auto-deploy.sh', '--refresh')
    assert result.returncode == 0, result.stdout + result.stderr
    assert 'exec bash ' in runner.read_text()
    assert (service / 'down').exists()
    assert not (home / 'supervisor-calls').exists()
    assert not git(phone, 'status', '--porcelain')
