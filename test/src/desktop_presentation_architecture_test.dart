import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:busybooks/src/app/app_metadata.dart';
import 'package:collection/collection.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final controls = <_Controls>[];
  final dependencies = <Uri, Set<Uri>>{};
  late CompilationUnit designEntryPoint;
  setUpAll(() {
    for (final file in Directory(
      'lib',
    ).listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart')) continue;
      final visitor = _Controls(
        file.path.replaceAll(Platform.pathSeparator, '/'),
      );
      final unit = parseString(
        content: file.readAsStringSync(),
        path: file.path,
      ).unit;
      unit.accept(visitor);
      controls.add(visitor);
      if (visitor.path == 'lib/src/app/busybooks_design.dart') {
        designEntryPoint = unit;
      }
      final source = Uri.parse(
        visitor.path.replaceFirst('lib/', 'package:busybooks/'),
      );
      dependencies[source] = _dependencies(source, unit);
    }
    for (final targets in dependencies.values) {
      targets.retainWhere(dependencies.containsKey);
    }
  });

  test('application imports and exports remain acyclic', () {
    final cycles = stronglyConnectedComponents(dependencies).where((group) {
      // Flutter generates mutual imports between the localization base and
      // each locale. A cycle involving any handwritten library still fails.
      if (group.every(
        (uri) => uri.path.startsWith('busybooks/l10n/generated/'),
      )) {
        return false;
      }
      return group.length > 1 ||
          dependencies[group.single]!.contains(group.single);
    });
    expect(cycles, isEmpty, reason: 'Break the listed library cycles.');
  });

  test('the shared design entry point only exports libraries', () {
    expect(designEntryPoint.declarations, isEmpty);
    expect(designEntryPoint.directives, isNotEmpty);
    expect(designEntryPoint.directives, everyElement(isA<ExportDirective>()));
  });

  test(
    'About reports the package version without a second metadata dependency',
    () {
      final version = RegExp(
        r'^version:\s*([^+\s]+)',
        multiLine: true,
      ).firstMatch(File('pubspec.yaml').readAsStringSync())![1];
      expect(busyBooksAppVersion, 'v$version');
    },
  );
  test('visible primitive constructions have precise reviewed BusyMark owners', () {
    final manifest = jsonDecode(
      File('docs/development/desktop-control-contracts.json')
          .readAsStringSync(),
    ) as Map;
    final reviewed = <String, int>{};
    for (final contract in manifest['contracts'] as List) {
      expect(
        contract['reference'],
        anyOf(contains('BusyMark'), contains('busymark')),
      );
      expect((contract['construction'] as String).length, greaterThan(60));
      reviewed['${contract['source']}::${contract['owner']}::${contract['constructor']}'] =
          contract['count'] as int;
    }
    final actual = {for (final file in controls) ...file.primitives};
    expect(
      actual,
      reviewed,
      reason: 'New primitives require a specific reference construction and rendered review; no file-wide exemption.',
    );
  });

  test('all reader control entry points stay in the primary application', () {
    for (final file in controls) {
      expect(file.obsolete, isEmpty, reason: file.path);
      if (file.path.endsWith('/reading_location_control.dart')) {
        expect(
          file.calls.intersection({'TextButton', 'Tooltip', 'Focus'}),
          isEmpty,
        );
        expect(file.arguments, isNot(contains('onPressed')));
      }
    }
    for (final path in [
      'lib/src/reading/presentation/reader_popover.dart',
      'linux/runner/reader_popover.cc',
      'windows/runner/reader_popover.cpp',
    ]) {
      expect(File(path).existsSync(), isFalse, reason: path);
    }
    for (final root in ['linux/runner', 'windows/runner']) {
      for (final file in Directory(
        root,
      ).listSync(recursive: true).whereType<File>()) {
        if (!RegExp(r'\.(dart|cc|cpp|h|txt)$').hasMatch(file.path)) continue;
        final source = file.readAsStringSync();
        expect(
          source,
          isNot(
            matches(
              r'ReaderPopover|showPopover|capturePopover|popoverAction|busybooks-reader-popover',
            ),
          ),
          reason: file.path,
        );
      }
    }
    for (final host in [
      'linux/runner/reader_host.cc',
      'windows/runner/reader_host.cpp',
    ]) {
      expect(
        File(host).readAsStringSync(),
        isNot(matches(r'fl_view_new|fl_engine_new|FlutterViewController')),
        reason: 'Reader controls must share the primary application: $host',
      );
    }
  });

  test('desktop menus have one native presentation path and no Flutter fallback route', () {
    final design = controls.where(
      (c) => c.path.startsWith('lib/src/app/design/'),
    );
    expect(design, isNotEmpty);
    for (final file in design) {
      expect(
        file.calls.intersection({'showMenu', 'MenuAnchor', 'MenuItemButton'}),
        isEmpty,
        reason: file.path,
      );
      expect(file.routes, isEmpty, reason: file.path);
    }
  });

  test('every desktop text control opts into its own context menu', () {
    for (final file in controls) {
      expect(file.missingMenus, isEmpty, reason: file.path);
    }
  });
}

Set<Uri> _dependencies(Uri source, CompilationUnit unit) => {
  for (final directive in unit.directives.whereType<NamespaceDirective>()) ...[
    source.resolve(directive.uri.stringValue!),
    for (final config in directive.configurations)
      source.resolve(config.uri.stringValue!),
  ],
};

/// Parse each source once. Dart represents implicit constructor calls as
/// invocations until resolution, and explicit const/new calls as creations.
final class _Controls extends RecursiveAstVisitor<void> {
  _Controls(this.path);
  final String path;
  final primitives = <String, int>{};
  final calls = <String>{},
      arguments = <String>{},
      routes = <String>{},
      obsolete = <String>{};
  final missingMenus = <String>[];
  static const _primitives = {
    'TextButton',
    'FilledButton',
    'ElevatedButton',
    'OutlinedButton',
    'IconButton',
    'TextField',
    'TextFormField',
    'Tooltip',
    'InkWell',
    'InkResponse',
    'Switch',
    'Checkbox',
    'Radio',
    'Slider',
    'DropdownButton',
    'PopupMenuButton',
    'MenuAnchor',
    'MenuItemButton',
    'AlertDialog',
    'SimpleDialog',
    'Dialog',
    'YaruListTile',
    'YaruSwitch',
    'YaruCheckbox',
    'YaruIconButton',
    'Material',
    'Card',
    'SelectableText',
    'CircularProgressIndicator',
    'LinearProgressIndicator',
    'YaruCircularProgressIndicator',
    'YaruLinearProgressIndicator',
    'YaruWindowControl',
    'YaruMasterTile',
    'YaruSwitchListTile',
    'YaruInfoBox',
    'YaruDialogTitleBar',
    'SwitchListTile',
    'CheckboxListTile',
    'RadioListTile',
    'SegmentedButton',
    'ToggleButtons',
    'ChoiceChip',
    'FilterChip',
    'ActionChip',
    'InputChip',
    'Chip',
    'TabBar',
    'NavigationRail',
    'NavigationBar',
    'DropdownMenu',
    'MenuBar',
  };

  @override
  void visitClassDeclaration(ClassDeclaration node) {
    if (node.extendsClause?.superclass.name.lexeme == 'PopupRoute') {
      routes.add(node.namePart.typeName.lexeme);
    }
    super.visitClassDeclaration(node);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (const {
      'showGoTo',
      'ReaderPanelKind',
      'ReaderPopover',
      'showPopover',
      'capturePopover',
      'popoverAction',
    }.contains(node.name)) {
      obsolete.add(node.name);
    }
    super.visitSimpleIdentifier(node);
  }

  @override
  void visitSimpleStringLiteral(SimpleStringLiteral node) {
    if (const {
      'goto-entry',
      '--busybooks-reader-popover',
      'popoverAction',
      'capturePopover',
      'showPopover',
    }.contains(node.value)) {
      obsolete.add(node.value);
    }
    super.visitSimpleStringLiteral(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final target = node.target;
    final method = node.methodName.name;
    if (target is SimpleIdentifier &&
        target.name == 'reader' &&
        method == 'goTo') {
      obsolete.add('reader.goTo');
    }
    final name =
        target is SimpleIdentifier &&
            _primitives.contains(target.name) &&
            !const {'styleFrom', 'dismissAllToolTips'}.contains(method)
        ? target.name
        : method;
    _record(name, node.argumentList);
    super.visitMethodInvocation(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    _record(node.constructorName.type.name.lexeme, node.argumentList);
    super.visitInstanceCreationExpression(node);
  }

  void _record(String name, ArgumentList args) {
    calls.add(name);
    final named = args.arguments.whereType<NamedArgument>();
    arguments.addAll(named.map((a) => a.name.lexeme));
    if (!_primitives.contains(name)) return;
    final owner =
        args
            .thisOrAncestorOfType<ClassDeclaration>()
            ?.namePart
            .typeName
            .lexeme ??
        '<top-level>';
    primitives.update(
      '$path::$owner::$name',
      (count) => count + 1,
      ifAbsent: () => 1,
    );
    if (const {'TextField', 'TextFormField', 'SelectableText'}.contains(name)) {
      final builder = named
          .where((a) => a.name.lexeme == 'contextMenuBuilder')
          .firstOrNull
          ?.argumentExpression;
      if (builder is! SimpleIdentifier ||
          builder.name != 'busyBooksTextContextMenu') {
        missingMenus.add('$owner.$name at offset ${args.offset}');
      }
    }
  }
}
