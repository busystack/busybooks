"""Create an isolated Profile source copy. No measurement code enters Runner."""
import argparse
from pathlib import Path
import shutil
import subprocess

root = Path(__file__).resolve().parents[2]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('destination', type=Path)
dest = parser.parse_args().destination.resolve()
if dest == root or root in dest.parents or dest.exists():
    parser.error('use a new directory outside the checkout')
dest.mkdir(parents=True)
for name in subprocess.check_output(['git', 'ls-files', '-z', '--', 'lib', 'ios',
        'assets', 'pubspec.*', 'l10n.yaml'], cwd=root).decode().split('\0'):
    if name:
        (dest/name).parent.mkdir(exist_ok=True, parents=True)
        shutil.copy2(root/name, dest/name)

def change(file, old, new):
    file = dest/file
    source = file.read_text()
    if source.count(old) != 1:
        raise ValueError(f'Unexpected instrumentation point in {file}: {old}')
    file.write_text(source.replace(old, new))

(dest/'lib/measure.dart').write_text((Path(__file__).parent/'profile.dart.txt').read_text())
change('lib/main.dart', '  WidgetsFlutterBinding.ensureInitialized();',
       '  WidgetsFlutterBinding.ensureInitialized();\n  await startMeasurements();')
for path, marker, event in [
    ('annotations/application/annotation_drafts', '  void edit(ReadingAnnotation annotation, String text) {', 'edit'),
    ('book_workspace/presentation/book_workspace_screen','  Widget _ipadWorkspace(BuildContext context) {','workspace'),
    ('reading/presentation/reader_screen','    final error = state.bookId == widget.id && state.error != null;', 'reader'),
    ('reading/application/reader_annotations','  Future<bool> sendSnapshot(List<Map<String, dynamic>> values) async {','snapshot'),
    ('reading/application/reader_controller', "    final rendererAnnotations = _marks.rendererAnnotations;",'open'),
    ('search/book_search_session','  void query(String value) {','query')]:
    file = 'lib/src/'+path+'.dart'
    change(file, marker, marker+"\n    recordMetric('"+event+"');")
    (dest/file).write_text("import 'package:busybooks/measure.dart';\n"+(dest/file).read_text())
main = dest/'lib/main.dart'
main.write_text("import 'measure.dart';\n"+main.read_text())
change('lib/src/annotations/application/annotation_drafts.dart',
       '        if (draft.creating && !draft.creationWritten) {',
       "        final watch = Stopwatch()..start();\n        if (draft.creating && !draft.creationWritten) {")
change('lib/src/annotations/application/annotation_drafts.dart',
       '        final current = state.drafts[id];\n        if (current != null) {',
       "        recordMetric('commit',watch.elapsedMicroseconds);\n        final current = state.drafts[id];\n        if (current != null) {")
change('lib/src/reading/application/reader_controller.dart',
       '    await _transport.dispatch(', '    final dispatchClock=Stopwatch()..start();\n    await _transport.dispatch(')
change('lib/src/reading/application/reader_controller.dart',
       '  }\n\n  Future<AsyncCallback> coverForModal()', "    recordMetric('transport-$action',dispatchClock.elapsedMicroseconds);\n  }\n\n  Future<AsyncCallback> coverForModal()")
