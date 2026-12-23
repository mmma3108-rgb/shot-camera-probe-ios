"""Structural checks available on Windows; does not claim to compile Swift."""
import pathlib
import plistlib
import re
import xml.etree.ElementTree as ET

root = pathlib.Path(__file__).resolve().parents[1]
info = plistlib.loads((root / 'App/Info.plist').read_bytes())
assert info['NSCameraUsageDescription']
assert 'NSMicrophoneUsageDescription' not in info
scheme = ET.parse(root / 'CameraProbe.xcodeproj/xcshareddata/xcschemes/CameraProbe.xcscheme')
assert scheme.find('.//BuildableReference').get('BlueprintName') == 'CameraProbe'
project = (root / 'CameraProbe.xcodeproj/project.pbxproj').read_text(encoding='utf-8')
definitions = re.findall(r'^\s*(A[0-9A-F]{23}) = ', project, re.MULTILINE)
assert len(definitions) == len(set(definitions)), 'duplicate project object IDs'
assert set(re.findall(r'A[0-9A-F]{23}', project)) <= set(definitions), 'undefined project object ID'
for source in (root / 'App').glob('*.swift'):
    assert source.name in project, f'untracked Swift source: {source.name}'
assert 'ShotCore.c' in project and 'ShotCore.h' in project
assert project.count('SWIFT_OBJC_BRIDGING_HEADER = App/ShotCore.h;') == 2
for path in root.rglob('*'):
    if path.is_file() and path.suffix.lower() in {'.p12', '.mobileprovision', '.key', '.mp4', '.mov'}:
        raise AssertionError(f'Unexpected private credential or video: {path}')
print('PASS: plist, shared scheme, project IDs, source membership, no credentials/videos')
