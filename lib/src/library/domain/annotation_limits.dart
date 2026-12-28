/// Existing reading-data contract, measured in Dart/JSON UTF-16 code units.
const maxAnnotationTextLength = 1000000;

enum AnnotationKind { bookmark, highlight, region }

enum AnnotationColor {
  yellow,
  green,
  blue,
  pink;

  static bool supports(Object? value) =>
      values.any((color) => color.name == value);
}

bool validAnnotationText(String text) =>
    text.length <= maxAnnotationTextLength && !text.contains('\u0000');
