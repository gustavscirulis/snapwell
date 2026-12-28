#!/usr/bin/env python3
"""Run production model/HTTP/filesystem tests without an app host or testmanagerd."""
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
PACKAGE = ROOT / '.context' / 'core-tests'
SOURCES = [
    'macos/Snapwell/Models/MediaItem.swift',
    'macos/Snapwell/Models/Space.swift',
    'macos/Snapwell/Models/SpaceMembership.swift',
    'macos/Snapwell/Models/AnalysisResult.swift',
    'macos/Snapwell/Services/AIAnalysisService.swift',
    'macos/Snapwell/Services/ModelDiscoveryService.swift',
    'macos/Snapwell/Services/OllamaClient.swift',
    'macos/Snapwell/Services/KeychainService.swift',
    'ios/Snapwell/Services/ShareImportService.swift',
    'macos/Snapwell/Services/MetadataSidecarService.swift',
    'macos/Snapwell/Services/MediaStorageService.swift',
    'macos/Snapwell/Services/LibraryAvailability.swift',
    'Shared/SearchIndexService.swift',
    'Shared/SimilarItems.swift',
    'Shared/ImageLooks.swift',
    'Shared/Comments/ImageCommentFiles.swift',
    'Shared/Comments/ImageCommentStore.swift',
    'macos/Snapwell/Services/ImageCommentLibrary.swift',
    'Shared/ImagePalette.swift',
    'Shared/ImagePalettes.swift',
    'Shared/VideoMoment.swift',
    'Shared/VideoAnalysis.swift',
    'macos/Snapwell/Services/LibraryBridge/LibraryBridgeProtocol.swift',
    'macos/Snapwell/Services/LibraryBridge/LibraryBridgeClient.swift',
    'macos/Snapwell/Services/LibraryBridge/LibraryBridgeServer.swift',
    'macos/Snapwell/Services/LibraryBridge/LibraryBridgeService.swift',
    'macos/Snapwell/Services/LibraryBridge/MCPMessageHandler.swift',
    'macos/Snapwell/Services/LibraryBridge/RemoteMediaDownload.swift',
    'macos/Snapwell/Services/LibraryBridge/AIAppSetup.swift',
    'Shared/Sync/ICloudFile.swift',
    'Shared/Sync/ContainerScanner.swift',
    'Shared/Sync/DownloadRequester.swift',
    'Shared/Sync/LocalToiCloudMigrationService.swift',
    'Shared/Sync/SharedThumbnailWriter.swift',
    'Shared/Sync/SidecarWriteService.swift',
    'Shared/AutomationEnvironment.swift',
    'Shared/AutomationFixtures.swift',
    'Shared/AnalysisRecovery.swift',
    'Shared/ShareStagingStore.swift',
    'Shared/EmbeddedVideoMetadata.swift',
    'Shared/EmbeddedVideoMetadataBackfill.swift',
    'macos/Snapwell/Extensions/ModelContext+SaveOrLog.swift',
    'macos/Snapwell/Extensions/NSImage+Thumbnail.swift',
    'Shared/GridColumnPreferences.swift',
    'Shared/LibraryShufflePreferences.swift',
]
TESTS = [
    'macos/SnapwellTests/Helpers/TestTags.swift',
    'macos/SnapwellTests/Helpers/IntegrationTestSupport.swift',
    'macos/SnapwellTests/LibraryBridgeTests.swift',
    'Tests/Compatibility/CloudProviderHTTPTests.swift',
    'Tests/Compatibility/PersistenceIntegrationTests.swift',
    'Tests/Compatibility/EmbeddedVideoMetadataTests.swift',
    'Tests/Compatibility/ShareStagingTests.swift',
    'Tests/Compatibility/GridColumnPreferencesTests.swift',
    'Tests/Compatibility/LibraryShufflePreferencesTests.swift',
    'ios/SnapwellTests/ShareHandoffIntegrationTests.swift',
    'ios/SnapwellTests/LocalMigrationIntegrationTests.swift',
]
VIDEO_FIXTURES = ['clip.mp4', 'embedded-itunes.mp4', 'embedded-keyed.mp4', 'embedded-quicktime.mov']


def prepare():
    for directory, files in [('Sources/Snapwell', SOURCES), ('Tests/CoreTests', TESTS)]:
        destination = PACKAGE / directory
        destination.mkdir(parents=True, exist_ok=True)
        # Only maintain this runner's generated source links, never source files.
        for existing in destination.glob('*.swift'):
            if existing.is_symlink():
                existing.unlink()
        for name in files:
            (destination / Path(name).name).symlink_to(ROOT / name)
    fixtures = PACKAGE / 'Tests' / 'CoreTests' / 'Fixtures'
    fixtures.mkdir(exist_ok=True)
    for name in VIDEO_FIXTURES:
        shutil.copyfile(ROOT / 'Tests' / 'Fixtures' / name, fixtures / name)
    (PACKAGE / 'Package.swift').write_text('''// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "SnapwellCoreTests", platforms: [.macOS(.v15)], targets: [
    .target(name: "Snapwell", swiftSettings: [.define("SNAPWELL_AUTOMATION")]),
    .testTarget(name: "CoreTests", dependencies: ["Snapwell"], resources: [.process("Fixtures")])
])
''')


if __name__ == '__main__':
    prepare()
    sys.exit(subprocess.call(['swift', 'test', '--disable-sandbox', '--package-path', str(PACKAGE),
                             '-Xswiftc', '-disable-sandbox', *sys.argv[1:]], cwd=ROOT))
