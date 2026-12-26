#!/usr/bin/env python3
"""Export only allowlisted validation facts; raw logs and xcresults stay on the runner."""
import argparse
import json
from pathlib import Path
import re
import subprocess

HEADLESS = {'tooling-python', 'tooling-swift', 'core'}
COUNTS = ('totalTestCount', 'passedTests', 'failedTests', 'skippedTests')


def diagnostics(report):
    """Keep failure triage useful without publishing test output or machine details."""
    statuses = {'passed', 'failed', 'timed_out', 'unavailable'}
    result = {'suites': {item['name']: item['status'] for item in report.get('results', [])
                         if item.get('name') in HEADLESS | {'macos', 'ios'}
                         and item.get('status') in statuses}}
    # Error locations only: never echo source lines, compiler messages or absolute paths.
    locations = set()
    for item in report.get('results', []):
        if item.get('name') not in ('macos', 'ios') or item.get('status') != 'failed':
            continue
        path = Path(item.get('log', ''))
        if not path.is_file():
            continue
        for match in re.finditer(r'/(ios|macos|Shared|Tests)/([A-Za-z0-9_+./-]+\.swift):(\d+)(?::(\d+))?: error:',
                                 path.read_text(errors='replace')):
            locations.add((match[1] + '/' + match[2], int(match[3]), int(match[4] or 0)))
    if locations:
        result['compiler_error_locations'] = [dict(file=file, line=line, column=column)
                                              for file, line, column in sorted(locations)]
    result['native_counts'] = {item['name']: {key: item['native_counts'][key] for key in COUNTS}
                               for item in report.get('results', []) if item.get('name') in ('macos', 'ios')
                               and isinstance(item.get('native_counts'), dict)
                               and all(type(item['native_counts'].get(key)) is int for key in COUNTS)}
    return result


def failures(report):
    """Test names, assertions and compiler errors from synthetic fixtures; this log is public."""
    lines = []
    for item in report.get('results', []):
        path = Path(item.get('log', ''))
        if item.get('status') == 'passed' or not path.is_file():
            continue
        lines.append(f'{item["name"]}: {item["status"]}')
        text = path.read_text(errors='replace')
        failed = set(re.findall(r"Test Case '(.+?)' failed", text))
        # Include every try of a failed test, so the log shows whether a second try passed.
        found = [line.replace(str(Path.cwd()) + '/', '') for line in text.splitlines()
                 if re.search(r"error: |✘|BUILD FAILED|TEST FAILED", line)
                 or any(line.startswith(f"Test Case '{name}'") for name in failed)]
        lines += list(dict.fromkeys(found))[:80]
    return lines


def sanitized(report, native, commit):
    if not re.fullmatch(r'[a-f0-9]{40,64}', commit):
        raise RuntimeError('Invalid source commit')
    if not report.get('results') or report.get('suite') != 'all':
        raise RuntimeError('Expected complete validation evidence')
    result = {'source_commit': commit, 'headless': {}, 'native': {}, 'native_fingerprints': {}}
    for item in report['results']:
        name = item['name']
        if name not in HEADLESS | {'macos', 'ios'} or item['status'] != 'passed':
            raise RuntimeError('Validation contains a failed, unavailable or unknown suite')
        if name in HEADLESS:
            result['headless'][name] = 'passed'
        else:
            if item.get('complete_native_suite') is not True:
                raise RuntimeError('Partial native selection cannot certify the complete suite')
            counts = {key: native[name].get(key) for key in COUNTS}
            if (any(type(value) is not int for value in counts.values()) or counts['totalTestCount'] <= 0
                    or counts['failedTests'] != 0 or counts['skippedTests'] != 0
                    or counts['passedTests'] != counts['totalTestCount']):
                raise RuntimeError('Native result bundle did not pass all tests without skips')
            result['native'][name] = counts
            inputs = item.get('input_fingerprint', '')
            if not re.fullmatch(r'[a-f0-9]{64}', inputs):
                raise RuntimeError('Native evidence is missing its input fingerprint')
            result['native_fingerprints'][name] = inputs
    # A native-only job leaves tooling and core checks to other jobs in the same workflow run.
    expected = set() if report.get('native_only') is True else HEADLESS
    if set(result['headless']) != expected or set(result['native']) != set(report.get('platforms', [])):
        raise RuntimeError('Validation evidence is incomplete')
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', default='.context/public-validation.json')
    parser.add_argument('--diagnostics', action='store_true', help='Print only allowlisted suite states, including failures')
    parser.add_argument('--failures', action='store_true', help='Print failing tests and compiler errors')
    parser.add_argument('--github-output', help='Append the tested input fingerprint for the artifact name')
    args = parser.parse_args()
    reports = list(Path('.context/testing').glob('*/summary.json'))
    if not reports:
        raise RuntimeError('No native validation report')
    path = max(reports, key=lambda path: path.stat().st_mtime_ns)
    report = json.loads(path.read_text())
    if args.diagnostics:
        print(json.dumps(diagnostics(report), sort_keys=True))
        return
    if args.failures:
        print('\n'.join(failures(report)))
        return
    native = {}
    for platform in report.get('platforms', []):
        if platform not in ('macos', 'ios'):
            raise RuntimeError('Unexpected platform')
        raw = subprocess.check_output(['xcrun', 'xcresulttool', 'get', 'test-results', 'summary',
                                       '--path', str(path.parent / (platform + '.xcresult'))])
        native[platform] = json.loads(raw)
    commit = subprocess.check_output(['git', 'rev-parse', 'HEAD']).decode().strip()
    result = sanitized(report, native, commit)
    output = Path(args.output)
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(result, indent=2, sort_keys=True) + '\n')
    print(json.dumps(result, sort_keys=True))
    if args.github_output:
        fingerprint, = result['native_fingerprints'].values()
        with open(args.github_output, 'a') as outputs:
            outputs.write(f'fingerprint={fingerprint}\n')


if __name__ == '__main__':
    main()
