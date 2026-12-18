#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Exercise the Mac updater in a disposable home with file-only Git and no GUI."""

import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import unittest

ORIGIN = 'https://github.com/makrelbka/vorssaint-utils.git'
SSH = 'git@github.com:makrelbka/vorssaint-utils.git'
BINARY = 'Contents/MacOS/PiIsland'


class Update(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix='pi update ')
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name).resolve()
        self.repo = self.home / 'Mac'
        self.remote = self.home / 'Orange Pi'
        self.app = self.home / 'Applications/Pi Island.app'
        self.backup = self.app.parent / '.pi-update.noindex/Pi Island.app'
        self.running = self.home / 'running'
        self.input = self.home / 'input'
        self.bin = self.home / 'bin'
        self.bin.mkdir()
        self.env = dict(HOME=str(self.home), XDG_CONFIG_HOME=str(self.home),
                        PATH=f'{self.bin}:{os.environ["PATH"]}', GIT_CONFIG_NOSYSTEM='1',
                        GIT_ALLOW_PROTOCOL='file', REAL_GIT=shutil.which('git'),
                        GIT_AUTHOR_NAME='Fixture', GIT_COMMITTER_NAME='Fixture',
                        GIT_AUTHOR_EMAIL='user@example.invalid', GIT_COMMITTER_EMAIL='user@example.invalid')
        self.remote.mkdir()
        self.git(self.remote, 'init', '-b', 'orange-pi')
        tools = self.remote / 'Tools'
        tools.mkdir()
        shutil.copy(Path(__file__).with_name('pi-update'), tools)
        (self.remote / '.gitignore').write_text('/build/\n')
        self.script(self.remote / 'build.sh', '''
            test "$*" = --dev
            echo build >> "$HOME/builds"
            mkdir -p build/stage.noindex
            out="build/stage.noindex/Pi Island.app"
            rm -rf "$out"
            cp -R "$HOME/input" "$out"
            cp version "$out/Contents/MacOS/PiIsland"
            chmod +x "$out/Contents/MacOS/PiIsland"
        ''')
        self.commit(self.remote, 'one')
        self.git(self.home, 'clone', str(self.remote), str(self.repo))
        self.git(self.repo, 'remote', 'set-url', 'origin', ORIGIN)
        self.commit(self.remote, 'two')
        self.git(self.remote, 'branch', 'unrelated')
        self.git(self.remote, 'tag', 'unrelated')
        # Keep the real remote validation and refspecs. Only fetch sees the local transport.
        self.script(self.bin / 'git', '''
            if test "$1" = fetch; then
                echo fetch >> "$HOME/fetches"
                exec "$REAL_GIT" -c "url.$HOME/Orange Pi.insteadOf=$($REAL_GIT remote get-url origin)" "$@"
            fi
            exec "$REAL_GIT" "$@"
        ''')
        self.script(self.bin / 'uname', 'echo Darwin')
        self.script(self.bin / 'ditto', 'cp -R "$3" "$4"')
        self.script(self.bin / 'codesign', '''
            test "$1 $2 $3" = '--verify --deep --strict'
            test -f "$4/Contents/signed"
            if test -n "${REMOVE_CANDIDATE:-}"; then mv "$4" "$HOME/removed"; fi
        ''')
        self.script(self.bin / 'osascript', '''
            if ! test -f "$HOME/running"; then echo stopped
            elif test "$(cat "$HOME/running")" != "$6"; then echo elsewhere
            elif test "$7" = quit; then rm "$HOME/running"; echo stopped
            else echo ready; fi
        ''')
        self.script(self.bin / 'open', '''
            test "$1" = -n
            test "$2" = "$HOME/Applications/Pi Island.app"
            exe="$2/Contents/MacOS/PiIsland"
            test -x "$exe"
            test "$(cat "$exe")" != "${FAIL_VERSION:-}"
            echo "${LAUNCHED_PATH:-$exe}" > "$HOME/running"
        ''')
        self.bundle(self.input, 'input')

    def script(self, path, body):
        path.write_text('#!/bin/sh\nset -eu\n' + body + '\n')
        path.chmod(0o755)

    def bundle(self, path, value, identifier='local.piisland.utils'):
        exe = path / BINARY
        exe.parent.mkdir(parents=True)
        exe.write_text(value)
        exe.chmod(0o755)
        (path / 'Contents/Info.plist').write_bytes(plistlib.dumps({
            'CFBundleIdentifier': identifier, 'CFBundleExecutable': 'PiIsland'}))
        (path / 'Contents/signed').touch()
        for name in ('orangePi', 'vpn'):
            folder = path / 'Contents/Resources/IslandWidgets' / name
            folder.mkdir(parents=True)
            (folder / 'widget.json').write_text(json.dumps({'id': name}))

    def git(self, path, *args):
        return subprocess.check_output(['git', *args], cwd=path, env=self.env, text=True,
                                       stderr=subprocess.STDOUT).strip()

    def commit(self, path, version):
        (path / 'version').write_text(version)
        self.git(path, 'add', '.')
        self.git(path, 'commit', '-m', version)

    def tool(self, *args, success=False):
        result = subprocess.run(['Tools/pi-update', *args], cwd=self.repo, env=self.env,
                                text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=10)
        self.assertEqual(result.returncode == 0, success, result.stdout)
        return result.stdout

    def test_fast_forward_then_cached_launch_and_missing_install(self):
        self.bundle(self.app, 'old')
        self.running.write_text(str(self.app / BINARY))
        self.tool(success=True)
        self.assertEqual((self.app / BINARY).read_text(), 'two')
        self.assertEqual((self.backup / BINARY).read_text(), 'old')
        self.assertEqual(self.running.read_text().strip(), str(self.app / BINARY))
        self.assertNotIn('unrelated', self.git(self.repo, 'show-ref'))
        self.running.unlink()
        self.tool(success=True)
        self.assertEqual(self.running.read_text().strip(), str(self.app / BINARY))
        self.assertEqual((self.home / 'builds').read_text(), 'build\n')
        self.assertEqual((self.backup / BINARY).read_text(), 'old')
        self.running.unlink()
        shutil.rmtree(self.app)
        self.tool(success=True)
        self.assertEqual((self.app / BINARY).read_text(), 'two')
        self.assertEqual(self.running.read_text().strip(), str(self.app / BINARY))

    def test_reject_ref_origin_branch_and_untracked_before_fetch(self):
        self.tool('main')
        self.git(self.repo, 'remote', 'set-url', 'origin', ORIGIN + '.elsewhere')
        self.assertIn('Expected origin', self.tool())
        self.git(self.repo, 'remote', 'set-url', 'origin', SSH)
        self.git(self.repo, 'switch', '-c', 'other')
        self.assertIn('orange-pi checkout', self.tool())
        self.git(self.repo, 'switch', 'orange-pi')
        (self.repo / 'local').touch()
        self.assertIn('local changes', self.tool())
        self.assertFalse((self.home / 'fetches').exists())
        self.assertFalse(self.app.exists())

    def test_no_build_of_local_commits(self):
        self.commit(self.repo, 'local')
        self.assertIn('ahead or divergent', self.tool())
        self.assertEqual((self.repo / 'version').read_text(), 'local')
        self.assertFalse((self.home / 'builds').exists())

    def test_refuse_unrelated_app_and_link(self):
        self.bundle(self.app, 'unrelated', 'com.vorssaint.utils')
        self.assertIn('identity', self.tool())
        original = self.app.with_name('Vorssaint.app')
        self.app.rename(original)
        self.app.symlink_to(original)
        self.assertIn('linked', self.tool())
        self.assertEqual((original / BINARY).read_text(), 'unrelated')

    def test_bad_signature_and_missing_widget_leave_app_running(self):
        self.bundle(self.app, 'old')
        self.running.write_text(str(self.app / BINARY))
        signed = self.input / 'Contents/signed'
        signed.unlink()
        self.assertIn('codesign', self.tool())
        signed.touch()
        (self.input / 'Contents/Resources/IslandWidgets/vpn/widget.json').unlink()
        self.assertIn('vpn', self.tool())
        self.assertEqual((self.app / BINARY).read_text(), 'old')
        self.assertEqual(self.running.read_text(), str(self.app / BINARY))
        self.assertFalse(self.backup.exists())

    def test_launch_failure_restores_running_app_and_previous_backup(self):
        self.git(self.repo, 'remote', 'set-url', 'origin', SSH)
        self.bundle(self.app, 'old')
        self.bundle(self.backup, 'older')
        self.running.write_text(str(self.app / BINARY))
        self.env['FAIL_VERSION'] = 'two'
        self.assertIn('open', self.tool())
        self.assertEqual((self.app / BINARY).read_text(), 'old')
        self.assertEqual((self.backup / BINARY).read_text(), 'older')
        self.assertEqual(self.running.read_text().strip(), str(self.app / BINARY))
        self.assertEqual((self.repo / 'version').read_text(), 'two')
        del self.env['FAIL_VERSION']
        self.tool(success=True)
        self.assertEqual((self.app / BINARY).read_text(), 'two')
        self.assertEqual((self.backup / BINARY).read_text(), 'old')

    def test_failed_install_renames_original_back(self):
        self.bundle(self.app, 'old')
        self.env['REMOVE_CANDIDATE'] = 'yes'
        self.tool()
        self.assertEqual((self.home / 'removed' / BINARY).read_text(), 'two')
        self.assertEqual((self.app / BINARY).read_text(), 'old')
        self.assertFalse(self.backup.exists())

    def test_successful_open_of_wrong_path_is_not_a_successful_install(self):
        self.env['LAUNCHED_PATH'] = str(self.home / 'Other/Pi Island.app' / BINARY)
        self.assertIn('different path', self.tool())
        self.assertFalse(self.app.exists())
        self.assertEqual(self.running.read_text().strip(), self.env['LAUNCHED_PATH'])

    def test_running_copy_elsewhere_is_never_quit(self):
        other = self.home / 'Other/Pi Island.app/Contents/MacOS/PiIsland'
        self.running.write_text(str(other))
        self.assertIn('other copy', self.tool())
        self.assertEqual(self.running.read_text(), str(other))
        self.assertFalse(self.app.exists())


if __name__ == '__main__':
    unittest.main()
