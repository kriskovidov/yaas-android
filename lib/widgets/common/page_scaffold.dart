import 'package:flutter/material.dart';

/// Spacing shared by top-level pages.
class PageLayout {
  static const double horizontalPadding = 16;
  static const double headerHeight = 48;
}

/// Title row shown at the top of a page, with trailing actions and an
/// optional secondary row below.
///
/// Actions are laid out in a row that fills the space after the title, so an
/// [Expanded] action (such as a search field) takes the remaining width.
class PageHeader extends StatelessWidget {
  const PageHeader({
    super.key,
    required this.title,
    this.actions = const [],
    this.bottom,
    this.onBack,
    this.titleTrailing,
  });

  final String title;
  final List<Widget> actions;
  final Widget? bottom;
  final VoidCallback? onBack;
  final Widget? titleTrailing;

  @override
  Widget build(BuildContext context) {
    final isCompact = MediaQuery.sizeOf(context).width < 680;
    final hPad = isCompact ? 12.0 : PageLayout.horizontalPadding;
    final hasExpandedAction = actions.any((w) => w is Expanded || w is Spacer);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        isCompact ? 0 : hPad,
        0,
        isCompact ? 0 : hPad,
        isCompact ? 6 : 12,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (isCompact) ...[
            Padding(
              padding: EdgeInsets.symmetric(horizontal: hPad),
              child: SizedBox(
                height: 38,
                child: Row(
                  children: [
                    if (onBack != null) ...[
                      IconButton(
                        onPressed: onBack,
                        icon: const Icon(Icons.arrow_back),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints.tightFor(
                          width: 36,
                          height: 36,
                        ),
                      ),
                      const SizedBox(width: 4),
                    ],
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          title,
                          style: Theme.of(context)
                              .textTheme
                              .headlineSmall
                              ?.copyWith(
                                fontSize: 22,
                                fontWeight: FontWeight.w600,
                              ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                    if (titleTrailing != null) titleTrailing!,
                  ],
                ),
              ),
            ),
            if (actions.isNotEmpty) ...[
              const SizedBox(height: 6),
              SizedBox(
                height: 40,
                child: hasExpandedAction
                    ? Padding(
                        padding: EdgeInsets.symmetric(horizontal: hPad),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: actions,
                        ),
                      )
                    : Align(
                        alignment: Alignment.centerRight,
                        child: SingleChildScrollView(
                          padding: EdgeInsets.symmetric(horizontal: hPad),
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: actions,
                          ),
                        ),
                      ),
              ),
            ],
          ] else
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: SizedBox(
              height: PageLayout.headerHeight,
              child: Row(
                children: [
                  Text(
                    title,
                    style: Theme.of(context).textTheme.headlineSmall,
                    maxLines: 1,
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: actions,
                    ),
                  ),
                ],
              ),
            ),
            ),
          if (bottom != null) ...[
            const SizedBox(height: 8),
            bottom!,
          ],
        ],
      ),
    );
  }
}

/// Standard top-level page: a [PageHeader] above the page body.
///
/// With [maxWidth], the header is centered and aligned with a body whose
/// content is constrained to the same width.
class PageScaffold extends StatelessWidget {
  const PageScaffold({
    super.key,
    required this.title,
    required this.body,
    this.actions = const [],
    this.headerBottom,
    this.bottomBar,
    this.maxWidth,
    this.onBack,
    this.titleTrailing,
    this.standalone = false,
  });

  final String title;
  final Widget body;
  final List<Widget> actions;
  final Widget? headerBottom;
  final Widget? bottomBar;
  final double? maxWidth;
  final VoidCallback? onBack;
  final Widget? titleTrailing;
  final bool standalone;

  @override
  Widget build(BuildContext context) {
    Widget header = PageHeader(
      title: title,
      actions: actions,
      bottom: headerBottom,
      onBack: onBack,
      titleTrailing: titleTrailing,
    );
    final maxWidth = this.maxWidth;
    if (maxWidth != null) {
      header = Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: maxWidth + PageLayout.horizontalPadding * 2,
          ),
          child: header,
        ),
      );
    }

    final isCompact = MediaQuery.sizeOf(context).width < 680;
    return Scaffold(
      resizeToAvoidBottomInset: !isCompact,
      bottomNavigationBar: bottomBar,
      body: SafeArea(
        top: standalone || !isCompact,
        bottom: standalone || !isCompact,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            header,
            Expanded(child: body),
          ],
        ),
      ),
    );
  }
}
