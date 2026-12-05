import 'package:zen_core/zen_core.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/generated/navigation_localizations.dart';
import '../zen_navigation.dart';
import '../zen_navigation_item.dart';
import 'navigation_badge.dart';
import 'navigation_more.dart';

/// Platform-specific navigation builder for mobile platforms.
/// It define the current platform via env variable ZEN_PLATFORM
/// and returns a CupertinoTabBar or BottomNavigationBar. A single destination gets
/// neither: there is nothing to switch to, and BottomNavigationBar refuses fewer
/// than two items.
const PlatformNavigationBuilder buildMobileNavigation = _widget;

/// The unselected tab colour of the iOS bar. Cupertino's own default, `inactiveGray`, is 2.71:1
/// over the bar's background, short of the 4.5:1 WCAG asks of 10 pt labels, and the bar reads no
/// colour from the theme, so an application cannot repair it. These two greys are 5.1:1 over the
/// light bar and 6.0:1 over the dark one, and still read as quieter than the selected tab.
const CupertinoDynamicColor _inactiveTabColor = CupertinoDynamicColor.withBrightness(
  color: Color(0xFF6B6B6B),
  darkColor: Color(0xFF9A9A9A),
);

Widget _widget({
  required BuildContext context,
  required int selectedIndex,
  required ValueChanged<int> onItemSelected,
  required List<ZenNavigationItem> items,
  ValueChanged<String>? onItemSelectedId,
  String? labelMore,
}) {
  if (items.length == 1) {
    return Scaffold(body: items[selectedIndex].builder(context));
  }

  final moreLabel = labelMore ?? NavigationLocalizations.of(context).more;
  final List<ZenNavigationItem> visible = items.take(zenMaxItemsMobile).toList();
  final List<ZenNavigationItem> overflow = items.length > zenMaxItemsMobile
      ? items.skip(zenMaxItemsMobile).toList()
      : <ZenNavigationItem>[];

  // Determine the index to show in the bottom navigation bar
  // If an overflow item is selected, show the "more" button as selected
  final displayIndex = selectedIndex >= zenMaxItemsMobile
      ? zenMaxItemsMobile // Show "more" as selected
      : selectedIndex;

  // Display the selected item's page (works for both regular and overflow items)
  final Widget bodyWidget = items[selectedIndex].builder(context);

  // Build bottom navigation bar items
  final List<BottomNavigationBarItem> itemsElements = [];
  for (final item in visible) {
    // The bar announces the label, selected state and position itself; see navigationBadge.
    itemsElements.add(BottomNavigationBarItem(icon: navigationBadge(item), label: item.label));
  }

  // Create the "more" item if there are overflow items
  final List<BottomNavigationBarItem> itemsMoreLabel = overflow.isNotEmpty
      ? <BottomNavigationBarItem>[
          BottomNavigationBarItem(
            icon: const Icon(zenIsIOS ? CupertinoIcons.ellipsis : Icons.more_horiz),
            label: moreLabel,
            tooltip: moreLabel,
          ),
        ]
      : <BottomNavigationBarItem>[];

  final itemsList = <BottomNavigationBarItem>[...itemsElements, ...itemsMoreLabel];

  // Handle navigation bar tap
  void handleNavTap(int index) {
    if (overflow.isNotEmpty && index == zenMaxItemsMobile) {
      // Tapped on "more" button - navigate to the overflow menu page
      Navigator.of(context).push(
        zenIsIOS
            ? CupertinoPageRoute<void>(
                builder: (BuildContext context) => NavigationMorePage(
                  overflowItems: overflow,
                  selectedIndex: selectedIndex,
                  indexOffset: zenMaxItemsMobile,
                  onItemSelected: (int globalIndex) {
                    onItemSelected(globalIndex);
                    onItemSelectedId?.call(items[globalIndex].id);
                    Navigator.of(context).pop();
                  },
                  labelMore: moreLabel,
                ),
              )
            : MaterialPageRoute<void>(
                builder: (BuildContext context) => NavigationMorePage(
                  overflowItems: overflow,
                  selectedIndex: selectedIndex,
                  indexOffset: zenMaxItemsMobile,
                  onItemSelected: (int globalIndex) {
                    onItemSelected(globalIndex);
                    onItemSelectedId?.call(items[globalIndex].id);
                    Navigator.of(context).pop();
                  },
                  labelMore: moreLabel,
                ),
              ),
      );
    } else {
      // Tapped on a regular item
      onItemSelected(index);
      onItemSelectedId?.call(items[index].id);
    }
  }

  return Scaffold(
    body: bodyWidget,
    bottomNavigationBar: zenIsIOS
        ? CupertinoTabBar(
            currentIndex: displayIndex,
            onTap: handleNavTap,
            items: itemsList,
            height: 64,
            inactiveColor: _inactiveTabColor,
          )
        : BottomNavigationBar(
            currentIndex: displayIndex,
            onTap: handleNavTap,
            items: itemsList,
            type: BottomNavigationBarType.fixed,
          ),
  );
}
