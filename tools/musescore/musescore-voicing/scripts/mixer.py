"""Inspect, capture, and apply named MuseScore Studio 4 mixer presets."""
import argparse
import json
from pathlib import Path
import sys
import tempfile
from xml.etree import ElementTree as ET
from zipfile import ZipFile

DEFAULT = Path(__file__).resolve().parents[1] / 'presets/strauss-horn-concerto-orchestra.json'


def read_score(archive):
    manifest = ET.fromstring(archive.read('META-INF/container.xml'))
    root = next(x.get('full-path') for x in manifest.findall('.//rootfile')
                if x.get('full-path', '').endswith('.mscx'))
    score = ET.fromstring(archive.read(root)).find('Score')
    parts = {}
    for part in score.findall('Part'):
        name = part.findtext('trackName') or part.findtext('Instrument/longName')
        parts[str(part.get('id'))] = (name, part.find('Instrument').get('id'))
    return parts, json.loads(archive.read('audiosettings.json'))


def roster(parts, audio):
    result = {}
    for track in audio['tracks']:
        part = parts.get(str(track['partId']))
        if part is None:
            continue
        key = (part[0], track['instrumentId'])
        if key in result:
            raise ValueError(f'Ambiguous part and instrument: {key}. Give each part a unique name.')
        result[key] = track
    return result


def capture(parts, audio, name):
    tracks = roster(parts, audio)
    missing = {name for name, _ in parts.values()} - {role for role, instrument in tracks}
    if missing:
        raise ValueError(f'Missing mixer tracks for {sorted(missing)}. Save the initialized mixer first.')
    return dict(name=name, version=1,
                buses={k: audio[k] for k in ('activeSoundProfile', 'aux', 'master')},
                tracks=[dict(role=role, instrument=ins, sound=t['in'], output=t['out'])
                        for (role, ins), t in tracks.items()])


def apply(preset, parts, audio, mapping, partial):
    if preset['version'] != 1:
        raise ValueError('Unsupported preset version')
    targets = roster(parts, audio)
    selected = set()
    for spec in preset['tracks']:
        role = spec['role']
        if partial and role not in mapping:
            continue
        target_role = mapping.get(role, role)
        key = (target_role, spec['instrument'])
        candidates = [(pid, ins) for pid, (name, ins) in parts.items() if name == target_role]
        if key not in targets and len(candidates) == 1:
            pid, ins = candidates[0]
            if ins == spec['instrument'] or role in mapping:
                key = (target_role, ins)
                if key not in targets:
                    track = {'partId': pid, 'instrumentId': ins,
                             'soloMuteState': {'solo': False, 'mute': False}}
                    audio['tracks'].append(track)
                    targets[key] = track
        if key not in targets or key in selected:
            raise ValueError(f'Missing, incompatible or repeated target: {key}')
        selected.add(key)
        targets[key].update({'in': spec['sound'], 'out': spec['output']})
    if set(mapping) - {s['role'] for s in preset['tracks']}:
        raise ValueError('Unknown preset role in mapping')
    if not partial:
        if selected != set(targets) or {name for name, _ in parts.values()} != {k[0] for k in selected}:
            raise ValueError('Roster differs. Use --map to apply selected parts only.')
        audio.update(preset['buses'])


def write_archive(archive, audio, path):
    # Build completely before claiming a new destination, even on interruption.
    import os
    with tempfile.NamedTemporaryFile(dir=path.parent) as temp:
        with ZipFile(temp.name, 'w') as output:
            for entry in archive.infolist():
                data = (json.dumps(audio, indent=2).encode() if entry.filename == 'audiosettings.json'
                        else archive.read(entry))
                output.writestr(entry, data)
        os.link(temp.name, path)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest='action', required=True)
    for action in ('inspect', 'capture', 'apply'):
        cmd = sub.add_parser(action)
        cmd.add_argument('score', type=Path)
        if action != 'inspect':
            cmd.add_argument('output', type=Path)
        if action == 'capture':
            cmd.add_argument('--name', required=True)
        if action == 'apply':
            cmd.add_argument('--preset', type=Path, default=DEFAULT)
            cmd.add_argument('--map', action='append', default=[], metavar='PRESET_ROLE=TARGET_ROLE',
                             help='Apply only mapped tracks and preserve target buses')
    args = parser.parse_args()
    with ZipFile(args.score) as archive:
        parts, audio = read_score(archive)
        if args.action == 'inspect':
            tracks = roster(parts, audio)
            for role, ins in parts.values():
                if (role, ins) not in tracks:
                    print(role, ins, 'profile default', sep=' | ')
            for (role, ins), track in tracks.items():
                resource = track['in']['resourceMeta']
                attrs = resource.get('attributes', {})
                print(role, ins, attrs.get('musePack', ''), attrs.get('museName', resource['id']),
                      track['out']['volumeDb'], track['out']['balance'], track['soloMuteState'], sep=' | ')
        elif args.action == 'capture':
            preset = capture(parts, audio, args.name)
            with args.output.open('x') as output:
                output.write(json.dumps(preset, ensure_ascii=False, indent=2) + '\n')
        else:
            mapping = dict(item.split('=', 1) for item in args.map)
            if len(mapping) != len(args.map):
                raise ValueError('Repeated preset role in mapping')
            apply(json.loads(args.preset.read_text()), parts, audio, mapping, bool(mapping))
            write_archive(archive, audio, args.output)


if __name__ == '__main__':
    try:
        main()
    except (ValueError, KeyError, OSError) as error:
        sys.exit(str(error))
