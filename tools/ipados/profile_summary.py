"""Summarize one staged iPad Profile run without collecting document content."""
import argparse
from collections import Counter, defaultdict
import csv
import json
from math import ceil
from pathlib import Path
import statistics


def distribution(values):
    values = sorted(values)
    if not values:
        return {'count': 0}
    return dict(count=len(values), median=round(statistics.median(values), 3),
                p95=round(values[ceil(len(values) * .95) - 1], 3), maximum=round(values[-1], 3))


def long_frames(rows):
    """Report temporal overlap, without assuming which event delayed a frame."""
    names = ('edit', 'query', 'snapshot', 'commit', 'transport-search', 'transport-annotations')
    events = [(r['event'], int(r['time_us']) - int(r['value']), int(r['time_us']))
              for r in rows if r['event'] in names]
    result = []
    for frame in rows:
        if frame['event'] != 'frame' or int(frame['total_us']) <= 100000:
            continue
        # FrameTiming's rasterFinishWallTime and the probe use wall-clock
        # microseconds. An operation can finish after the frame it overlapped.
        end = int(frame['time_us'])
        start = end - int(frame['total_us'])
        overlaps = Counter(key for key, a, b in events if a <= end and b >= start)
        result.append(dict(frame=int(frame['value']), total_us=int(frame['total_us']),
                           vsync_overhead_us=int(frame['vsync_overhead_us']),
                           overlaps=dict(overlaps)))
    return result


def input_timeline(frames, events):
    """Match long frames to VM events without mixing monotonic and wall clocks."""
    targets = {frame['frame']: frame for frame in frames}
    threads = defaultdict(list)
    for event in events:
        if 'ts' in event and event.get('name') in {
                'Reader.edit', 'Reader.query', 'Animator::BeginFrame',
                'VsyncProcessCallback', 'RuntimeController::DispatchPlatformMessage'}:
            threads[event['pid'], event['tid']].append(event)
    matches = {}
    for stream in threads.values():
        start = None
        callbacks = []
        messages = []
        stack = []
        for event in sorted(stream, key=lambda item: item['ts']):
            name, phase, now = event['name'], event['ph'], event['ts']
            args = event.get('args', {})
            if name.startswith('Reader.') and phase == 'i':
                callbacks.append((now, name))
            elif name == 'RuntimeController::DispatchPlatformMessage':
                if phase == 'B':
                    stack.append(now)
                elif phase == 'E' and stack:
                    messages.append((stack.pop(), now))
            elif name == 'VsyncProcessCallback' and phase == 'B':
                # The engine encodes StartTime in ns, trace timestamps in µs.
                start = int(args['StartTime']) // 1000 if 'StartTime' in args else None
            elif name == 'Animator::BeginFrame' and phase == 'B' and start is not None:
                number = int(args.get('frame_number', -1))
                origin, start = start, None
                if number not in targets or origin > now:
                    continue
                delay = now - origin
                # Require the independent FrameTiming measurement to agree
                # within 0.25 ms. A rolling trace may omit older frames.
                if abs(delay - targets[number]['vsync_overhead_us']) > 250:
                    continue
                inputs = [dict(event=kind, offset_us=stamp - origin)
                          for stamp, kind in callbacks if origin <= stamp < now]
                intervals = sorted((max(origin, a), min(now, b)) for a, b in messages
                                   if a < now and b > origin)
                covered, end = 0, origin
                for a, b in intervals:
                    covered += max(0, b - max(a, end))
                    end = max(b, end)
                if number in matches:
                    raise ValueError('ambiguous frame number in VM timeline')
                matches[number] = dict(frame=number, pre_build_us=delay,
                                       inputs=inputs, dispatch_us=covered)
    return list(matches.values())


def summarize(rows):
    frames = [r for r in rows if r['event'] == 'frame']
    phases = ('vsync_overhead_us', 'build_us', 'raster_us', 'total_us')
    result = {'events': dict(Counter(r['event'] for r in rows)),
              'rss_mib': distribution([int(r['value']) / 1048576 for r in rows if r['event'] == 'rss']),
              'frame_ms': {k[:-3]: distribution([int(r[k]) / 1000 for r in frames]) for k in phases}}
    for name in ('commit', 'transport-search', 'transport-annotations', 'transport-open'):
        result[name + '_ms'] = distribution([int(r['value']) / 1000 for r in rows if r['event'] == name])
    if frames:
        worst = max(frames, key=lambda r: int(r['total_us']))
        result['longest_ms'] = {k[:-3]: int(worst[k]) / 1000 for k in phases}
        result['longest_wall_us'] = int(worst['time_us'])
    return result


def read(directory):
    with (directory / 'profile.csv').open() as file:
        rows = list(csv.DictReader(file))
    result = summarize(rows)
    result['frames_over_100ms'] = long_frames(rows)
    timeline = directory / 'local-vm.json'
    if timeline.exists():
        captured = json.loads(timeline.read_text())
        events = captured.get('result', captured)['traceEvents']
        result['timeline_matches'] = input_timeline(result['frames_over_100ms'], events)
    result['display_hz'] = int(next(r['value'] for r in rows if r['event'] == 'refresh'))
    result['windows'] = {}
    starts = {}
    for line in (directory / 'run.log').read_text().splitlines():
        if not line.startswith('MEASURE '):
            continue
        _, stamp, event, key = line.split(maxsplit=3)
        stamp = int(stamp)
        starts[event, key] = stamp
        opening = {'typed': 'typing', 'results': 'query', 'ready': 'open',
                   'close': 'ready', 'rest': 'close'}.get(event)
        if (opening, key) not in starts:
            continue
        start = starts[opening, key]
        sample = summarize([r for r in rows if start <= int(r['time_us']) <= stamp])
        sample['automation_ms'] = (stamp - start) / 1000
        result['windows'][opening + ' ' + key] = sample
    return result


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory', type=Path)
    print(json.dumps(read(parser.parse_args().directory), indent=2))
