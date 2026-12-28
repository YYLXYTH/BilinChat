import 'package:flutter/material.dart';

import '../../state/app_controller.dart';
import '../common_widgets.dart';
import '../theme.dart';
import 'shell_widgets.dart';

/// Left navigation rail, ported from components/chat/AppRail.vue (68px wide).
class AppRail extends StatefulWidget {
  const AppRail({
    super.key,
    required this.controller,
    required this.onOpenSettings,
    required this.onOpenAdmin,
    required this.onLogout,
    this.siteName = '',
    this.siteIconUrl = '',
    this.isAdmin = false,
    this.unreadTotal = 0,
  });

  final AppController controller;
  final VoidCallback onOpenSettings;
  final VoidCallback onOpenAdmin;
  final VoidCallback onLogout;
  final String siteName;
  final String siteIconUrl;
  final bool isAdmin;
  final int unreadTotal;

  @override
  State<AppRail> createState() => _AppRailState();
}

class _AppRailState extends State<AppRail> {
  final GlobalKey _avatarKey = GlobalKey();

  Future<void> _toggleTheme() async {
    final dark = Theme.of(context).brightness == Brightness.dark;
    await widget.controller.setThemeMode(
      dark ? ThemeMode.light : ThemeMode.dark,
    );
  }

  Future<void> _openAccountMenu() async {
    final c = FlatColors.of(context);
    final session = widget.controller.session;
    final displayName = (session?.displayName.isNotEmpty == true)
        ? session!.displayName
        : (session?.username.isNotEmpty == true ? session!.username : '我');
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final buttonBox =
        _avatarKey.currentContext?.findRenderObject() as RenderBox?;
    final overlayBox =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    RelativeRect position = const RelativeRect.fromLTRB(80, 200, 400, 200);
    if (buttonBox != null && overlayBox != null) {
      final topLeft = buttonBox.localToGlobal(
        Offset.zero,
        ancestor: overlayBox,
      );
      final overW = overlayBox.size.width;
      final overH = overlayBox.size.height;
      const menuWidth = 196.0;
      const menuHeight = 216.0;
      final left = (topLeft.dx + buttonBox.size.width + 12)
          .clamp(8.0, overW - menuWidth - 8)
          .toDouble();
      final top = (topLeft.dy + buttonBox.size.height - menuHeight)
          .clamp(8.0, overH - menuHeight - 8)
          .toDouble();
      position = RelativeRect.fromLTRB(
        left,
        top,
        (overW - left - menuWidth).clamp(0.0, overW).toDouble(),
        8,
      );
    }

    final action = await showMenu<String>(
      context: context,
      position: position,
      constraints: const BoxConstraints(minWidth: 188, maxWidth: 200),
      items: <PopupMenuEntry<String>>[
        PopupMenuItem<String>(
          enabled: false,
          height: 54,
          padding: EdgeInsets.zero,
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: c.borderSubtle)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: c.textPrimary,
                    height: 1.3,
                  ),
                ),
                if (session != null && session.username.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    '@${session.username}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: c.textMuted,
                      height: 1.3,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        _menuItem('settings', '个人设置', c.textPrimary),
        _menuItem('theme', isDark ? '切换浅色主题' : '切换深色主题', c.textPrimary),
        if (widget.isAdmin) _menuItem('admin', '管理后台', c.textPrimary),
        _menuItem('logout', '退出登录', c.danger),
      ],
    );

    if (!mounted || action == null) return;
    switch (action) {
      case 'settings':
        widget.onOpenSettings();
        break;
      case 'theme':
        await _toggleTheme();
        break;
      case 'admin':
        widget.onOpenAdmin();
        break;
      case 'logout':
        widget.onLogout();
        break;
    }
  }

  PopupMenuItem<String> _menuItem(String value, String label, Color color) {
    return PopupMenuItem<String>(
      value: value,
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        alignment: Alignment.centerLeft,
        child: Text(
          label,
          style: TextStyle(fontSize: 13, color: color, height: 1.2),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final session = widget.controller.session;
    final siteName = widget.siteName.isNotEmpty
        ? widget.siteName
        : (widget.controller.site.siteName.isNotEmpty
              ? widget.controller.site.siteName
              : 'Edgechat');
    final iconRaw = widget.siteIconUrl.trim().isNotEmpty
        ? widget.siteIconUrl
        : widget.controller.site.siteIconUrl;
    final iconUrl = shellSiteIconUrl(widget.controller, iconRaw);
    final displayName = (session?.displayName.isNotEmpty == true)
        ? session!.displayName
        : (session?.username.isNotEmpty == true ? session!.username : '我');
    final avatarUrl = shellAbsUrl(widget.controller, session?.avatarUrl ?? '');

    return Container(
      width: 68,
      decoration: BoxDecoration(
        color: c.bgSidebar,
        border: Border(right: BorderSide(color: c.borderSubtle)),
      ),
      child: Column(
        children: [
          const SizedBox(height: 14),
          Tooltip(
            message: siteName,
            child: ShellBrandMark(
              iconUrl: iconUrl,
              fallbackName: siteName,
              size: 42,
              radius: 13,
            ),
          ),
          const SizedBox(height: 12),
          _RailButton(
            icon: Icons.chat_bubble_outline_rounded,
            tooltip: '聊天',
            active: true,
            showDot: widget.unreadTotal > 0,
            onTap: () {},
          ),
          if (widget.isAdmin) ...[
            const SizedBox(height: 8),
            _RailButton(
              icon: Icons.verified_user_outlined,
              tooltip: '管理后台',
              active: false,
              onTap: widget.onOpenAdmin,
            ),
          ],
          const Spacer(),
          _RailButton(
            icon: isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
            tooltip: isDark ? '切换到浅色主题' : '切换到深色主题',
            active: false,
            onTap: _toggleTheme,
          ),
          const SizedBox(height: 8),
          Tooltip(
            message: '账户菜单',
            child: InkWell(
              key: _avatarKey,
              onTap: _openAccountMenu,
              borderRadius: BorderRadius.circular(12),
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: UiAvatar.size(
                  displayName,
                  src: avatarUrl,
                  size: 32,
                  radius: 9,
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
        ],
      ),
    );
  }
}

class _RailButton extends StatefulWidget {
  const _RailButton({
    required this.icon,
    required this.tooltip,
    required this.active,
    required this.onTap,
    this.showDot = false,
  });

  final IconData icon;
  final String tooltip;
  final bool active;
  final VoidCallback onTap;
  final bool showDot;

  @override
  State<_RailButton> createState() => _RailButtonState();
}

class _RailButtonState extends State<_RailButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final bg = widget.active
        ? (_hover ? c.accentFillHover : c.accentFill)
        : (_hover ? c.bgHover : Colors.transparent);
    final fg = widget.active
        ? Colors.white
        : (_hover ? c.textPrimary : c.textSecondary);
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(13),
            ),
            child: Stack(
              children: [
                Center(child: Icon(widget.icon, size: 22, color: fg)),
                if (widget.showDot)
                  Positioned(
                    top: 8,
                    right: 8,
                    child: Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color: c.dangerFill,
                        shape: BoxShape.circle,
                        border: Border.all(color: c.bgSidebar, width: 2),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
