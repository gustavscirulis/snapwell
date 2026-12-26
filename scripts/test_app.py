"""Build one signed Debug app and keep it at one path, so connected AI apps keep working."""
from __future__ import annotations
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import time

BUNDLE_ID = 'co.snapwell'
MINIMUM_FREE_GB = 5


def app_path():
    return Path.home() / 'Applications' / 'Snapwell Test.app'


def cache_root():
    """Shared by every checkout, so test builds use one build folder instead of one each."""
    return Path.home() / 'Library' / 'Caches' / 'co.snapwell.test-app'


def bundle_id(app):
    try:
        with (app / 'Contents/Info.plist').open('rb') as source:
            return plistlib.load(source).get('CFBundleIdentifier')
    except (OSError, plistlib.InvalidFileException):
        return None


def require_space(path, minimum=MINIMUM_FREE_GB):
    free = shutil.disk_usage(path).free / 1_000_000_000
    if free < minimum:
        raise RuntimeError(f'Only {free:.1f} GB free. A test build needs about {minimum} GB; free some space and try again.')


def require_own_branch(root, commit, run):
    """Anyone can open a pull request here, and this app gets the real library."""
    heads = run(['git', 'ls-remote', '--heads', 'origin'], capture=True, cwd=root).splitlines()
    if commit not in {line.split()[0] for line in heads if line}:
        raise RuntimeError('That pull request is not the tip of a branch in this repository, so it was not built. '
                           'For merged work, build the main branch instead.')


def source_checkout(root, pull_request, run):
    """The current checkout, or a separate copy of a pull request that leaves it untouched."""
    if pull_request is None:
        return root
    checkout = cache_root() / 'source'
    ref = f'refs/snapwell-test-app/{pull_request}'
    run(['git', 'fetch', '--no-tags', '--force', 'origin', f'refs/pull/{pull_request}/head:{ref}'], cwd=root)
    commit = run(['git', 'rev-parse', ref], capture=True, cwd=root).strip()
    require_own_branch(root, commit, run)
    url = run(['git', 'rev-parse', '--path-format=absolute', '--git-common-dir'], capture=True, cwd=root).strip()
    if not (checkout / '.git').exists():
        checkout.parent.mkdir(parents=True, exist_ok=True)
        run(['git', 'clone', '--no-checkout', url, checkout])
    run(['git', 'fetch', '--no-tags', '--force', url, f'{ref}:{ref}'], cwd=checkout)
    # Only generated project files can differ here; nobody edits this copy.
    run(['git', 'checkout', '--force', '--detach', commit], cwd=checkout)
    return checkout


def quit_running(timeout=20):
    def running():
        return subprocess.run(['pgrep', '-x', 'Snapwell'], stdout=subprocess.DEVNULL).returncode == 0
    if not running():
        return
    print('Quitting Snapwell…', flush=True)
    subprocess.run(['osascript', '-e', f'tell application id "{BUNDLE_ID}" to quit'],
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=60)
    deadline = time.monotonic() + timeout
    while running():
        if time.monotonic() > deadline:
            raise RuntimeError('Snapwell is still open. Quit it, then run this again; the finished build is kept.')
        time.sleep(0.5)


def install(built, destination):
    """Swap the new app in only once it is complete; keep the old one if anything fails."""
    if destination.is_symlink() or (destination.exists() and bundle_id(destination) != BUNDLE_ID):
        raise RuntimeError(f'{destination} is not a Snapwell app, so it was left alone.')
    destination.parent.mkdir(parents=True, exist_ok=True)
    incoming = destination.with_name('.Snapwell Test.incoming.app')
    previous = destination.with_name('.Snapwell Test.previous.app')
    for leftover in (incoming, previous):
        if leftover.exists():
            shutil.rmtree(leftover)
    shutil.copytree(built, incoming, symlinks=True)
    if destination.exists():
        os.rename(destination, previous)
    try:
        os.rename(incoming, destination)
    except OSError:
        if previous.exists():
            os.rename(previous, destination)
        raise
    if previous.exists():
        shutil.rmtree(previous)


def build_and_install(root, args, run, generate_mac_project):
    destination = app_path()
    first_install = not destination.exists()
    if args.dry_run:
        print(f'Would build {"PR " + str(args.pr) if args.pr else root} and install it at {destination}')
        return
    require_space(Path.home())
    source = source_checkout(root, args.pr, run)
    generate_mac_project(source)
    derived = cache_root() / 'derived'
    log = cache_root() / 'build.log'
    log.parent.mkdir(parents=True, exist_ok=True)
    print(f'Building; log: {log}', flush=True)
    with log.open('w') as output:
        result = subprocess.run(['xcodebuild', 'build', '-project', 'macos/Snapwell.xcodeproj', '-scheme', 'Snapwell',
                                 '-configuration', 'Debug', '-destination', 'platform=macOS',
                                 '-derivedDataPath', str(derived)],
                                cwd=source, stdout=output, stderr=subprocess.STDOUT, timeout=1800)
    if result.returncode:
        errors = [line for line in log.read_text(errors='replace').splitlines() if 'error:' in line]
        raise RuntimeError('The test app did not build:\n' + '\n'.join(errors[:20]))
    built = derived / 'Build/Products/Debug/Snapwell.app'
    run(['codesign', '--verify', '--deep', '--strict', built])
    quit_running()
    install(built, destination)
    commit = run(['git', 'rev-parse', '--short', 'HEAD'], capture=True, cwd=source).strip()
    if not args.no_open:
        run(['open', destination])
    print(f'Installed {commit} at {destination}')
    if first_install:
        print('Click Connect for Claude and ChatGPT once in Settings > MCP. Later builds keep the same path.')
    else:
        print('Claude and ChatGPT stay connected. Restart them only if the MCP helper itself changed.')


BUILD_PATTERNS = ('.context/*derived*', '.context/testing/*-derived', '.context/core-tests/.build',
                  '.context/release-tools-build')


def folder_size(folder):
    result = subprocess.run(['du', '-sk', str(folder)], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    return int(result.stdout.split()[0]) * 1024 if result.stdout else 0


def usage_text(home):
    """Everything that could name a build folder: connected AI apps and running programs."""
    settings = [home / '.codex/config.toml', *(home / 'Library/Application Support/Claude').glob('*.json'),
                *(home / 'Library/Application Support/Claude/Claude Extensions').glob('*/manifest.json')]
    text = [path.read_text(errors='replace') for path in settings if path.is_file()]
    processes = subprocess.run(['ps', '-axww', '-o', 'pid=,ppid=,command='], stdout=subprocess.PIPE, text=True, check=True)
    return '\n'.join(text), other_commands(processes.stdout, os.getpid())


def other_commands(listing, own_pid):
    """Leave out this command and the shells that started it: they name the folder being deleted."""
    processes = {int(pid): (int(parent), command) for pid, parent, command in
                 (line.split(None, 2) for line in listing.splitlines() if len(line.split(None, 2)) == 3)}
    while own_pid in processes:
        own_pid = processes.pop(own_pid)[0]
    return '\n'.join(command for _, command in processes.values())


def old_builds(root, home=None):
    """Build folders of Snapwell checkouts beside this one, in ~/Claude, and Xcode's own."""
    home = home or Path.home()
    checkouts = {path.resolve() for parent in {root.parent, home / 'Claude'} if parent.is_dir()
                 for path in parent.iterdir() if (path / 'macos/project.yml').is_file()}
    folders = {folder for checkout in checkouts for pattern in BUILD_PATTERNS for folder in checkout.glob(pattern)}
    folders.update((home / 'Library/Developer/Xcode/DerivedData').glob('Snapwell-*'))
    connected, running = usage_text(home)
    results = []
    for folder in sorted(folders):
        if folder.is_symlink() or not folder.is_dir():
            continue
        newest = max((item.stat().st_mtime for item in (folder, *folder.iterdir()) if item.exists()), default=0)
        if str(folder) + '/' in connected:
            use = 'a connected AI app uses it'
        elif str(folder) + '/' in running:
            use = 'a running program uses it'
        elif time.time() - newest < 3600:
            use = 'changed in the last hour'
        else:
            use = None
        results.append({'path': folder, 'bytes': folder_size(folder), 'in_use': use})
    return sorted(results, key=lambda item: -item['bytes'])


def print_old_builds(root):
    builds = old_builds(root)
    for item in builds:
        note = f'  (keep: {item["in_use"]})' if item['in_use'] else ''
        print(f'{item["bytes"] / 1_000_000_000:6.1f} GB  {item["path"]}{note}')
    removable = sum(item['bytes'] for item in builds if not item['in_use'])
    print(f'{removable / 1_000_000_000:.1f} GB can be freed. Nothing was deleted.')


def delete_builds(root, paths):
    """Delete only the named folders, checking each one again first."""
    builds = {str(item['path']): item for item in old_builds(root)}
    for path in paths:
        item = builds.get(path)
        if item is None:
            raise RuntimeError(f'{path} is not one of the listed build folders, so nothing more was deleted.')
        if item['in_use']:
            raise RuntimeError(f'{path} was kept: {item["in_use"]}.')
    for path in paths:
        shutil.rmtree(path)
        print(f'Deleted {path} ({builds[path]["bytes"] / 1_000_000_000:.1f} GB)')
