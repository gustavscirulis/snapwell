#!/usr/bin/env python3
"""Choose the smallest set of GitHub jobs that covers a pull request's changes."""
import argparse
import json
from pathlib import Path
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from scripts import native_validation  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
# Changes to how native tests are launched need both platforms to prove the runner still works.
RUNNER = {'dev.sh', 'scripts/automation.py', 'scripts/ci_scope.py', 'scripts/ci_validation_summary.py',
          'scripts/native_validation.py', '.github/workflows/tests.yml'}


def choose(files, changed_inputs, full='none'):
    if full == 'ios':
        return {'native': '["ios"]', 'suite': 'all', 'tooling': 'false', 'release-client': 'false'}
    full = full == 'all'
    tooling = full or any(name.startswith(('scripts/', 'tools/', '.github/')) or name == 'dev.sh' for name in files)
    # The Swift release client and core suite share the Mac job, because hosted Macs are scarce.
    release_client = full or any(name.startswith('tools/') or name == 'scripts/test_core.py' for name in files)
    if full or RUNNER & set(files):
        platforms = ['macos', 'ios']
    else:
        platforms = [platform for platform in ('macos', 'ios') if changed_inputs(platform)]
        if release_client and 'macos' not in platforms:
            platforms.insert(0, 'macos')
    return {'native': json.dumps(platforms), 'suite': 'all' if full else 'logic', 'tooling': str(tooling).lower(), 'release-client': str(release_client).lower()}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('base')
    parser.add_argument('--full', choices=('none', 'all', 'ios'), default='none', help='Complete suites to run')
    args = parser.parse_args()
    files = subprocess.check_output(['git', 'diff', '--name-only', '-z', args.base, 'HEAD'], cwd=ROOT).decode().split('\0')

    def changed_inputs(platform):
        # Version and build numbers are ignored, so a version bump tests nothing again.
        return (native_validation.fingerprint(ROOT, platform, args.base)
                != native_validation.fingerprint(ROOT, platform, 'HEAD'))
    for name, value in choose([name for name in files if name], changed_inputs, args.full).items():
        print(f'{name}={value}')


if __name__ == '__main__':
    main()
