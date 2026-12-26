import argparse
import contextlib
import io
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest
from unittest.mock import patch
from scripts import automation, test_app
from scripts.tests.git_environment import git_fixture_environment


def make_app(path, marker, identifier=test_app.BUNDLE_ID):
    (path / 'Contents').mkdir(parents=True)
    (path / 'Contents/Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier': identifier}))
    (path / 'marker').write_text(marker)
    return path


class TestAppTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.destination = self.root / 'Applications/Snapwell Test.app'

    def test_second_build_replaces_the_app_at_the_same_path(self):
        test_app.install(make_app(self.root / 'one.app', 'one'), self.destination)
        test_app.install(make_app(self.root / 'two.app', 'two'), self.destination)
        self.assertEqual((self.destination / 'marker').read_text(), 'two')
        self.assertEqual([item.name for item in self.destination.parent.iterdir()], [self.destination.name])

    def test_another_app_at_the_path_is_left_alone(self):
        make_app(self.destination, 'theirs', identifier='com.example.other')
        with self.assertRaisesRegex(RuntimeError, 'left alone'):
            test_app.install(make_app(self.root / 'one.app', 'one'), self.destination)
        self.assertEqual((self.destination / 'marker').read_text(), 'theirs')

    def test_failed_swap_restores_the_working_app(self):
        test_app.install(make_app(self.root / 'one.app', 'one'), self.destination)
        built = make_app(self.root / 'two.app', 'two')
        rename = test_app.os.rename

        def fail_incoming(source, target):
            if 'incoming' in Path(source).name:
                raise OSError('disk full')
            rename(source, target)
        with patch.object(test_app.os, 'rename', side_effect=fail_incoming), self.assertRaises(OSError):
            test_app.install(built, self.destination)
        self.assertEqual((self.destination / 'marker').read_text(), 'one')

    def test_pull_request_from_a_fork_is_not_built(self):
        self.enterContext(git_fixture_environment())

        def git(*args, cwd):
            return subprocess.run(['git', *args], cwd=cwd, check=True,
                                  capture_output=True, text=True).stdout.strip()
        origin = self.root / 'origin'
        origin.mkdir()
        git('init', '-q', '-b', 'main', cwd=origin)
        identity = ('-c', 'user.name=T', '-c', 'user.email=t@users.noreply.github.com')
        git(*identity, 'commit', '-q', '--allow-empty', '-m', 'own', cwd=origin)
        own = git('rev-parse', 'HEAD', cwd=origin)
        git('update-ref', 'refs/pull/1/head', own, cwd=origin)
        git('checkout', '-q', '--detach', cwd=origin)
        git(*identity, 'commit', '-q', '--allow-empty', '-m', 'fork', cwd=origin)
        git('update-ref', 'refs/pull/2/head', 'HEAD', cwd=origin)
        clone = self.root / 'clone'
        git('clone', '-q', str(origin), str(clone), cwd=self.root)
        with patch.object(test_app, 'cache_root', return_value=self.root / 'cache'):
            checkout = test_app.source_checkout(clone, 1, automation.run)
            self.assertEqual(git('rev-parse', 'HEAD', cwd=checkout), own)
            with self.assertRaisesRegex(RuntimeError, 'not built'):
                test_app.source_checkout(clone, 2, automation.run)
            self.assertEqual(git('rev-parse', 'HEAD', cwd=checkout), own)

    def test_dry_run_changes_nothing(self):
        args = argparse.Namespace(pr=7, dry_run=True, no_open=False)
        with patch.object(test_app, 'app_path', return_value=self.destination), \
             contextlib.redirect_stdout(io.StringIO()) as output:
            test_app.build_and_install(self.root, args, None, None)
        self.assertIn('PR 7', output.getvalue())
        self.assertFalse(self.destination.parent.exists())

    def test_the_delete_command_does_not_count_as_using_the_folder(self):
        listing = ('    1     0 /sbin/launchd\n   20     1 /bin/zsh -c du /old/; ./dev.sh test-app --delete-build /old\n'
                   '   30    20 python3 scripts/automation.py test-app --delete-build /old/\n'
                   '   40     1 /old/Build/Products/Snapwell.app/Contents/MacOS/Snapwell\n')
        self.assertEqual(test_app.other_commands(listing, 30),
                         '/old/Build/Products/Snapwell.app/Contents/MacOS/Snapwell')

    def test_builds_in_use_or_not_listed_are_never_deleted(self):
        home = self.root.resolve() / 'home'
        checkouts = home / 'Claude'
        names = ('old', 'connected', 'running', 'recent')
        folder = {name: checkouts / name / '.context/debug-derived' for name in names}
        for name in names:
            (checkouts / name / 'macos').mkdir(parents=True)
            (checkouts / name / 'macos/project.yml').write_text('')
            (folder[name] / 'Build').mkdir(parents=True)
            if name != 'recent':
                for path in (folder[name] / 'Build', folder[name]):
                    test_app.os.utime(path, (1, 1))
        root = checkouts / 'old'
        usage = (f'{folder["connected"]}/Build/x', f'{folder["running"]}/Build/app')
        with patch.object(test_app.Path, 'home', return_value=home), \
             patch.object(test_app, 'usage_text', return_value=usage), \
             contextlib.redirect_stdout(io.StringIO()):
            for name in ('connected', 'running', 'recent'):
                with self.assertRaisesRegex(RuntimeError, 'was kept'):
                    test_app.delete_builds(root, [str(folder['old']), str(folder[name])])
            with self.assertRaisesRegex(RuntimeError, 'not one of'):
                test_app.delete_builds(root, [str(folder['old']), str(checkouts)])
            self.assertTrue(folder['old'].exists())
            test_app.delete_builds(root, [str(folder['old'])])
        self.assertEqual([name for name in names if folder[name].exists()], ['connected', 'running', 'recent'])
