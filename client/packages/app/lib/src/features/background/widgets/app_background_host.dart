// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Puts the picture of the theme in use behind the shell's panes.
///
/// The tree is the same with or without a picture, so changing the
/// theme never remounts the conversation under it.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../settings/providers/display_preferences.dart';
import '../../settings/providers/resolved_theme.dart';
import '../../settings/providers/theme_pictures.dart';
import '../providers/theme_picture_ref.dart';

/// Whether pictures may show behind the panes: neither this app's high
/// contrast nor the platform's is asking for plain surfaces.
bool picturesAllowed(WidgetRef ref, BuildContext context) =>
    !ref.watch(highContrastControllerProvider) &&
    !MediaQuery.highContrastOf(context);

class AppBackgroundHost extends ConsumerStatefulWidget {
  const AppBackgroundHost({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<AppBackgroundHost> createState() => _AppBackgroundHostState();
}

typedef _Shown = ({ThemePictureRef picture, ThemePicture treatment});

class _AppBackgroundHostState extends ConsumerState<AppBackgroundHost> {
  /// What was last ready to paint. It stays until the next picture is, so
  /// stepping through themes does not flash the bare base colour between two.
  _Shown? _shown;

  /// The picture to paint now, held in memory by being watched.
  AppPicture? _picture(ThemePictureRef? wanted, ThemePicture? treatment) {
    if (wanted == null || treatment == null) {
      _shown = null;
      return null;
    }
    final next = ref.watch(appPictureProvider(wanted));
    if (!next.isLoading) _shown = (picture: wanted, treatment: treatment);
    final shown = _shown;
    if (shown == null || shown.picture == wanted) return next.valueOrNull;
    return ref.watch(appPictureProvider(shown.picture)).valueOrNull;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = theme.extension<AppTokens>()!;
    final slot = ref.watch(
      wornThemeProvider.select((worn) => worn.showing(theme.brightness)),
    );
    final picture = _picture(
      picturesAllowed(ref, context) ? slot.picture : null,
      slot.treatment,
    );
    final style = picture == null
        ? null
        : AppBackgroundStyle.readable(tokens, _shown!.treatment, picture.range);
    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned.fill(
          child: ColoredBox(
            color: tokens.surfaceBase,
            child: style == null
                ? null
                : AppBackgroundLayer(
                    image: picture!.image,
                    base: tokens.surfaceBase,
                    style: style,
                  ),
          ),
        ),
        AppBackgroundScope(
          paneAlpha: style == null ? null : kBackgroundPaneAlpha,
          veil: style == null
              ? null
              : AppBackgroundVeil.of(style, tokens.surfaceBase),
          child: widget.child,
        ),
      ],
    );
  }
}
