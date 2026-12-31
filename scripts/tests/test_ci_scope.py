import json
import unittest
from scripts import ci_scope


class ScopeTests(unittest.TestCase):
    def choose(self, files, changed=(), full='none'):
        result = ci_scope.choose(files, lambda platform: platform in changed, full)
        return json.loads(result['native']), result['suite'], result['tooling']

    def test_app_change_tests_only_its_platform(self):
        self.assertEqual(self.choose(['macos/Snapwell/A.swift'], ['macos']), (['macos'], 'logic', 'false'))

    def test_site_docs_and_version_changes_test_nothing_native(self):
        self.assertEqual(self.choose(['site/src/page.tsx', 'docs/testing.md', 'macos/project.yml']), ([], 'logic', 'false'))

    def test_test_runner_changes_check_both_platforms(self):
        self.assertEqual(self.choose(['scripts/automation.py']), (['macos', 'ios'], 'logic', 'true'))

    def test_other_tooling_changes_skip_native_tests(self):
        self.assertEqual(self.choose(['scripts/release_state.py']), ([], 'logic', 'true'))

    def test_full_iphone_run_needs_no_mac_job(self):
        self.assertEqual(self.choose(['scripts/automation.py'], full='ios'), (['ios'], 'all', 'false'))

    def test_full_run_covers_everything_even_without_native_changes(self):
        self.assertEqual(self.choose(['releases/README.md'], full='all'), (['macos', 'ios'], 'all', 'true'))

    def test_release_client_change_uses_the_mac_job(self):
        self.assertEqual(self.choose(['tools/ReleaseTools/Package.swift']), (['macos'], 'logic', 'true'))
        result = ci_scope.choose(['tools/ReleaseTools/Package.swift'], lambda platform: False)
        self.assertEqual(result['release-client'], 'true')
