// Adapted from BusyMark (BusyStack, Apache-2.0); modified for BusyBooks.

import 'package:flutter/widgets.dart';
import 'package:yaru/yaru.dart';

import 'material.dart';

abstract final class BusyBooksSpacing {
  static const double xxs = 2;
  static const double xs = 4;
  static const double headerInset = 6;
  static const double sm = 8;
  static const double smPlus = 10;
  static const double md = 12;
  static const double mdPlus = 14;
  static const double lg = 16;
  static const double lgPlus = 18;
  static const double xl = 24;
  static const double xxl = 32;
  static const double tooltipHorizontal = 10;
  static const double tooltipVertical = 6;
}

abstract final class BusyBooksRadius {
  static const double sm = 4;
  static const double tooltip = kYaruButtonRadius;
  static const double md = 8;
  static const double lg = kYaruContainerRadius;
  static const double headerButton = kYaruButtonRadius;
  // Compatibility name for sidebar callers; geometry remains Yaru-owned.
  static const double nativeHeaderButton = kYaruButtonRadius;
  static const double pill = 999;
}

abstract final class BusyBooksSizes {
  static const double contentWidth = 760;
  static const double sidebarWidth = 300;
  // The workspace header also needs room for document actions and window controls.
  static const double workspaceSidebarBreakpoint = sidebarWidth + 480;
  static const double sidebarRowHeight = 36;
  static const double sidebarComfortableRecordHeight = 54;
  static const double settingsWidth = 760;
  static const double settingsSidebarBreakpoint = sidebarWidth + 520;
  static const double toolbarHeight = kYaruTitleBarHeight;
  static const double iconButton = kYaruTitleBarItemHeight;
  static const double compactIconButton = 24;
  static const double compactIcon = 13;
  static const double iconSm = 16;
  static const double tooltipMinHeight = 30;
  static const double dialog = 520;
  static const double popupMenuMinWidth = 180;
  static const double languagePopupMinWidth = 220;
  static const double languagePopupMaxWidth = 280;
  static const double languageButtonMaxWidth = 256;
  // The surrounding hairline insets bring tree rows to the same outer height
  // as sidebar header controls.
  static const double sidebarTreeRowHeight =
      iconButton - BusyBooksStroke.hairline * 2;
  static const double sidebarTreeDepthBase = 4;
  static const double sidebarTreeDepthIndent = 14;
  static const double sidebarTreeControl = 18;
  static const double sidebarTreeArrow = 14;
  static const double previewInlineImageMaxHeight = 180;
  static const double controlRowWidth = 256;
}

abstract final class BusyBooksFormLayout {
  static const double comboInlineMaxFraction = 0.46;
}

abstract final class BusyBooksElevation {
  static const double none = 0;
  static const double surface = 2;
}

abstract final class BusyBooksStroke {
  static const double hairline = 1;
  static const double focus = kYaruFocusBorderWidth;
}

abstract final class BusyBooksAlpha {
  static const double groupedRowLightHoverStrength = 0.50;
  static const double tooltipBackground = 0.80;
  static const double tooltipBorder = 0.10;
  static const double textSelection = 0.32;
}

/// Native libadwaita/Yaru shadow layers shared by grouped card surfaces.
abstract final class BusyBooksShadow {
  static List<BoxShadow> nativeCardShadows(Color semanticShadow) {
    Color layer(double opacity) {
      return semanticShadow.withValues(alpha: semanticShadow.a * opacity);
    }

    // ShapeDecoration paints later shadows over earlier ones. Keep the
    // perimeter last so the compact native edge remains above the broad layer.
    return [
      BoxShadow(
        color: layer(0.03),
        blurRadius: 6,
        spreadRadius: 2,
        offset: const Offset(0, 2),
      ),
      BoxShadow(
        color: layer(0.07),
        blurRadius: 3,
        spreadRadius: 1,
        offset: const Offset(0, 1),
      ),
      BoxShadow(color: layer(0.03), spreadRadius: 1),
    ];
  }

  static List<BoxShadow> nativeCardShadowsFor(BuildContext context) {
    final theme = Theme.of(context);
    return nativeCardShadows(
      CardTheme.of(context).shadowColor ?? theme.colorScheme.shadow,
    );
  }
}

abstract final class BusyBooksTypography {
  static const String monoFontFamily = 'Ubuntu Mono';
  static const List<String> monoFontFamilyFallback = [
    'Noto Sans Arabic',
    'Noto Sans Mono',
    'DejaVu Sans Mono',
    'DejaVu Sans',
  ];
  static const double defaultFontSize = 14;
  static const double tooltipFontSize = defaultFontSize;
}

abstract final class BusyBooksMotion {
  static const Duration fast = Duration(milliseconds: 100);
  static const Duration sidebar = Duration(milliseconds: 200);
  static const Curve presentationCurve = Curves.easeOutCubic;
  static const Duration bannerReveal = Duration(milliseconds: 250);
  static const Duration sidebarExpand = Duration(milliseconds: 120);
  static const Duration tooltipWait = Duration(milliseconds: 450);
  static const Curve bannerRevealCurve = Curves.easeOutCubic;
}

abstract final class BusyBooksInsets {
  static const settingsPage = EdgeInsets.fromLTRB(
    BusyBooksSpacing.xl,
    BusyBooksSpacing.mdPlus,
    BusyBooksSpacing.xl,
    BusyBooksSpacing.xxl,
  );
  static const welcomePage = EdgeInsets.fromLTRB(
    BusyBooksSpacing.xl,
    BusyBooksSpacing.lgPlus,
    BusyBooksSpacing.xl,
    BusyBooksSpacing.xxl,
  );
  static const sidebarHeader = EdgeInsetsDirectional.fromSTEB(
    BusyBooksSpacing.mdPlus,
    BusyBooksSpacing.mdPlus,
    BusyBooksSpacing.sm,
    BusyBooksSpacing.sm - BusyBooksSpacing.xxs,
  );
  static const sidebarList = EdgeInsets.fromLTRB(
    BusyBooksSpacing.sm,
    BusyBooksSpacing.xxs,
    BusyBooksSpacing.sm,
    BusyBooksSpacing.smPlus,
  );
  static const sectionLabel = EdgeInsets.fromLTRB(
    BusyBooksSpacing.md,
    BusyBooksSpacing.mdPlus,
    BusyBooksSpacing.md,
    6,
  );
}

abstract final class BusyBooksLinuxPalette {
  static const transparent = Color(0x00000000);
  static const white = Color(0xFFFFFFFF);
  static const ubuntuBlueAccent = Color(0xFF0073E5);
  static const ubuntuGreenAccent = Color(0xFF3A944A);
  static const ubuntuYellowAccent = Color(0xFFC88800);
  static const destructiveForegroundLight = Color(0xFFC30000);
  static const destructiveForegroundDark = Color(0xFFFF938C);
  static const red = Color(0xFFC01C28);
  static const black = Color(0xFF000000);
}
