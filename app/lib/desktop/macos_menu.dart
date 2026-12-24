// A Mac's menu bar in the app's language (macos/Runner/DesktopMenu.swift draws it). The commands of
// the desktop window stand in it with their keys; the rest are AppKit's own, sent to whatever has
// the focus.

import '../l10n/l10n.dart';

/// What the menu bar asks the screens to do (lib/desktop/ui/desktop_frame.dart).
enum DesktopCommand { newChat, search, settings, sidebar, chats, hive, devices, agents, shortcuts, checkUpdate }

Map<String, Object> _command(String title, DesktopCommand id, [String? key]) => {
  'title': title,
  'id': id.name,
  'key': ?key,
};

Map<String, Object> _system(String title, String selector, [String? key, List<String> modifiers = const []]) => {
  'title': title,
  'selector': selector,
  'key': ?key,
  if (modifiers.isNotEmpty) 'modifiers': modifiers,
};

const Map<String, Object> _line = {'separator': true};

List<Map<String, Object>> macMenuBar(L10n l10n) => [
  {
    // macOS shows the app's own name here.
    'title': 'DSH Go',
    'items': [
      _system(l10n.macMenuAbout, 'orderFrontStandardAboutPanel:'),
      _command(l10n.desktopWindowTrayCheckUpdate, DesktopCommand.checkUpdate),
      _line,
      _command(l10n.macMenuSettings, DesktopCommand.settings, ','),
      _line,
      {'title': l10n.macMenuServices, 'role': 'services'},
      _line,
      _system(l10n.macMenuHide, 'hide:', 'h'),
      _system(l10n.macMenuHideOthers, 'hideOtherApplications:', 'h', const ['option']),
      _system(l10n.macMenuShowAll, 'unhideAllApplications:'),
      _line,
      _system(l10n.macMenuQuit, 'terminate:', 'q'),
    ],
  },
  {
    'title': l10n.macMenuFile,
    'items': [
      _command(l10n.desktopKeyNewChat, DesktopCommand.newChat, 'n'),
      _command(l10n.desktopKeySearch, DesktopCommand.search, 'k'),
      _line,
      _system(l10n.macMenuCloseWindow, 'performClose:', 'w'),
    ],
  },
  {
    'title': l10n.macMenuEdit,
    'items': [
      _system(l10n.macMenuUndo, 'undo:', 'z'),
      _system(l10n.macMenuRedo, 'redo:', 'z', const ['shift']),
      _line,
      _system(l10n.macMenuCut, 'cut:', 'x'),
      _system(l10n.macMenuCopy, 'copy:', 'c'),
      _system(l10n.macMenuPaste, 'paste:', 'v'),
      _system(l10n.macMenuSelectAll, 'selectAll:', 'a'),
    ],
  },
  {
    'title': l10n.macMenuView,
    'items': [
      _command(l10n.desktopChats, DesktopCommand.chats, '1'),
      _command(l10n.hiveTitle, DesktopCommand.hive, '2'),
      _command(l10n.desktopDevices, DesktopCommand.devices, '3'),
      _command(l10n.desktopAgents, DesktopCommand.agents, '4'),
      _line,
      _command(l10n.desktopKeySidebar, DesktopCommand.sidebar, 'b'),
      _system(l10n.macMenuFullScreen, 'toggleFullScreen:', 'f', const ['control']),
    ],
  },
  {
    'title': l10n.macMenuWindow,
    'role': 'window',
    'items': [
      _system(l10n.macMenuMinimize, 'performMiniaturize:', 'm'),
      _system(l10n.macMenuZoom, 'performZoom:'),
      _line,
      _system(l10n.macMenuBringAllToFront, 'arrangeInFront:'),
    ],
  },
  {
    'title': l10n.macMenuHelp,
    'role': 'help',
    'items': [_command(l10n.desktopKeyHelp, DesktopCommand.shortcuts, '/')],
  },
];
