"""Summarize one staged iPad Profile run without collecting document content."""
import argparse
from collections import Counter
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
