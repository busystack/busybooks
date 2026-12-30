"""Build a disposable EPUB with a web link. Never overwrite an original."""
import argparse
import hashlib
import io
from pathlib import Path
import zipfile

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / 'test/fixtures/formats/epub2.epub'


def publication():
    result = io.BytesIO()
    with zipfile.ZipFile(SOURCE) as original, zipfile.ZipFile(result, 'w') as output:
        for entry in original.infolist():
            body = original.read(entry)
            if entry.filename == 'OPS/book.opf':
                body = body.replace(b'EPUB Two', b'Consent Fixture').replace(
                    b'urn:busybooks:epub2', b'urn:busybooks:consent')
            if entry.filename == 'OPS/first.xhtml':
                body = body.replace(
                    b'</h1>', b'</h1><p><a href="https://example.org/busybooks">'
                    b'Check external link</a></p>')
                if body.count(b'Check external link') != 1:
                    raise ValueError('unexpected chapter structure')
            output.writestr(entry, body)
    return result.getvalue()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory', type=Path)
    folder = parser.parse_args().directory.resolve()
    if ROOT == folder or ROOT in folder.parents:
        parser.error('use an external fixture folder')
    fixture = publication()
    folder.mkdir(parents=True, exist_ok=True)
    with (folder / 'BB3-consent.epub').open('xb') as target:
        target.write(fixture)
    print(hashlib.sha256(fixture).hexdigest(), 'BB3-consent.epub', sep='  ')


if __name__ == '__main__':
    main()
