enum BookSidebarPanel {
  outline,
  thumbnails,
  annotations,
  books;

  static BookSidebarPanel fromPreference(Object? value) {
    if (value == 'marks') return annotations;
    return values.where((panel) => panel.name == value).firstOrNull ?? outline;
  }

  bool available({required bool pageBased, required bool collection}) =>
      switch (this) {
        thumbnails => pageBased,
        books => collection,
        outline || annotations => true,
      };
}
