#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Exercise pi-upstream with a shallow local clone, no network or Swift tools."""

import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import unittest


class SourceUpdate(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix='pi update ')
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        self.remote = root / 'original'
        self.repo = root / 'fork'
        self.work = root / 'fork-upstream-v3.4.6'
        self.env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
        self.env.update(HOME=str(root), XDG_CONFIG_HOME=str(root), GIT_CONFIG_NOSYSTEM='1',
                        GIT_ALLOW_PROTOCOL='file', GIT_AUTHOR_NAME='Fixture', GIT_COMMITTER_NAME='Fixture',
                        GIT_AUTHOR_EMAIL='fixture@example.invalid', GIT_COMMITTER_EMAIL='fixture@example.invalid')
        self.remote.mkdir()
        self.git(self.remote, 'init')
        (self.remote / 'title').write_text('base\n')
        (self.remote / 'Resources').mkdir()
        version = self.remote / 'Resources/Info.plist'
        version.write_bytes(plistlib.dumps({'CFBundleShortVersionString': '3.4.4'}))
        self.commit(self.remote, 'base')
        self.git(self.remote, 'tag', '-a', 'v3.4.4', '-m', 'base')
        self.git(root, 'clone', '--depth=1', '--single-branch', '--branch=v3.4.4',
                 '--origin=upstream', self.remote.as_uri(), str(self.repo))
        self.git(self.repo, 'checkout', '-b', 'orange-pi')
        tools = self.repo / 'Tools'
        tools.mkdir()
        shutil.copy(Path(__file__).with_name('pi-upstream'), tools)
        (self.repo / 'title').write_text('custom\n')
        (self.repo / '.gitignore').write_text('/build/\n')
        build = self.repo / 'build.sh'
        build.write_text('''#!/bin/sh
set -eu
if [ "$*" = '--test-suite=notch --test-suite=settings --test-suite=updates --test-suite=repository' ]; then
    test -f build/tests-pass
else
    test "$*" = '--dev'
    cp -R build/input build/stage.noindex
fi
''')
        build.chmod(0o755)
        self.commit(self.repo, 'customize')
        self.before = self.git(self.repo, 'rev-parse', 'HEAD')
        (self.remote / 'feature').write_text('new\n')
        version.write_bytes(plistlib.dumps({'CFBundleShortVersionString': '3.4.5'}))
        self.commit(self.remote, 'feature')
        self.git(self.remote, 'tag', 'v3.4.5')
        (self.remote / 'title').write_text('upstream\n')
        version.write_bytes(plistlib.dumps({'CFBundleShortVersionString': '3.4.6'}))
        self.commit(self.remote, 'rename')
        self.git(self.remote, 'tag', '-a', 'v3.4.6', '-m', 'release')
        self.git(self.remote, 'tag', 'v4.0.0-beta')

    def git(self, path, *args):
        return subprocess.check_output(['git', *args], cwd=path, text=True, env=self.env,
                                       stderr=subprocess.STDOUT).strip()

    def commit(self, path, message):
        self.git(path, 'add', '.')
        self.git(path, 'commit', '-m', message)

    def tool(self, *args, success=True):
        result = subprocess.run(['Tools/pi-upstream', *args], cwd=self.repo, env=self.env,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        self.assertEqual(result.returncode == 0, success, result.stdout)
        if not success:
            self.assertNotIn('git merge --ff-only', result.stdout)
        return result.stdout

    def test_conflict_verify_and_rollback(self):
        self.assertIn('Merged source: v3.4.4\nLatest stable: v3.4.6', self.tool('check'))
        (self.repo / 'dirty').touch()
        self.tool('prepare', success=False)
        self.assertFalse(self.work.exists())
        (self.repo / 'dirty').unlink()
        self.assertIn('merge --abort', self.tool('prepare', success=False))
        self.assertIn('UU title', self.git(self.work, 'status', '--porcelain'))
        self.assertEqual(self.git(self.repo, 'status', '--porcelain'), '')
        self.assertEqual(self.git(self.repo, 'rev-parse', 'HEAD'), self.before)
        self.assertEqual(self.git(self.repo, 'branch', '--show-current'), 'orange-pi')
        (self.work / 'title').write_text('custom\n')
        self.commit(self.work, 'resolve')
        self.tool('verify', 'v3.4.6', success=False)
        app = self.work / 'build/input/Pi Island.app/Contents'
        app.mkdir(parents=True)
        (self.work / 'build/tests-pass').touch()
        info = app / 'Info.plist'
        info.write_bytes(plistlib.dumps({'CFBundleIdentifier': 'upstream'}))
        self.assertIn('identity', self.tool('verify', 'v3.4.6', success=False))
        info.write_bytes(plistlib.dumps({'CFBundleIdentifier': 'local.piisland.utils', 'CFBundleExecutable': 'PiIsland'}))
        for widget in ('orangePi', 'vpn'):
            shutil.rmtree(self.work / 'build/stage.noindex')
            self.assertIn(widget, self.tool('verify', 'v3.4.6', success=False))
            directory = app / 'Resources/IslandWidgets' / widget
            directory.mkdir(parents=True)
            (directory / 'widget.json').write_text('{}')
        shutil.rmtree(self.work / 'build/stage.noindex')
        output = self.tool('verify', 'v3.4.6')
        candidate = self.git(self.work, 'rev-parse', 'HEAD')
        self.assertIn('git merge --ff-only ' + candidate, output)
        self.assertIn('git revert -m 1 ' + candidate, output)
        self.git(self.repo, 'merge', '--ff-only', candidate)
        self.assertEqual((self.repo / 'feature').read_text(), 'new\n')
        self.assertIn('Merged source: v3.4.6', self.tool('check'))
        self.git(self.repo, 'revert', '--no-edit', '-m', '1', candidate)
        self.assertEqual(self.git(self.repo, 'diff', self.before), '')

    def test_clean_merge_stops_before_commit(self):
        self.git(self.repo, 'tag', '-d', 'v3.4.4')
        self.tool('prepare', 'v3.4.5')
        path = self.repo.with_name('fork-upstream-v3.4.5')
        self.assertEqual(self.git(path, 'rev-parse', 'HEAD'), self.before)
        self.assertEqual(self.git(path, 'rev-parse', 'MERGE_HEAD'), self.git(self.remote, 'rev-parse', 'v3.4.5'))
        self.git(path, 'merge', '--abort')
        self.assertEqual(self.git(path, 'status', '--porcelain'), '')


if __name__ == '__main__':
    unittest.main()
