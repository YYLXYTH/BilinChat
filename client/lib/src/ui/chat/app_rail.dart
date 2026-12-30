import 'package:flutter/material.dart';

import '../../state/app_controller.dart';
import '../common_widgets.dart';
import '../theme.dart';
import 'shell_widgets.dart';

/// Left navigation sidebar for wide layouts: brand mark, labeled destinations
/// and a bottom account block.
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

  /// Fixed width of the navigation rail.
  static const double width = 208;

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
  Future<void> _toggleTheme() async {
    final dark = Theme.of(context).brightness == Brightness.dark;
    await widget.controller.setThemeMode(
      dark ? ThemeMode.light : ThemeMode.dark,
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
              : 'BilinChat');
    final iconRaw = widget.siteIconUrl.trim().isNotEmpty
        ? widget.siteIconUrl
        : widget.controller.site.siteIconUrl;
    final iconUrl = shellSiteIconUrl(widget.controller, iconRaw);
    final displayName = (session?.displayName.isNotEmpty == true)
        ? session!.displayName
        : (session?.username.isNotEmpty == true ? session!.username : '我');
    final avatarUrl = shellAbsUrl(widget.controller, session?.avatarUrl ?? '');
    final username = session?.username.trim() ?? '';

    return Container(
      width: AppRail.width,
      decoration: BoxDecoration(
        color: c.bgSidebar,
        border: Border(right: BorderSide(color: c.borderSubtle)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Brand / site mark
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
            child: Row(
              children: [
                ShellBrandMark(
                  iconUrl: iconUrl,
                  fallbackName: siteName,
                  size: 34,
                  radius: 10,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        siteName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          height: 1.3,
                          color: c.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        '团队沟通',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          height: 1.3,
                          color: c.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Divider(height: 1, thickness: 1, color: c.borderSubtle),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(12, 14, 12, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
                    child: Text(
                      '导航',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.6,
                        color: c.textMuted,
                      ),
                    ),
                  ),
                  _RailNavItem(
                    icon: Icons.chat_bubble_outline_rounded,
                    label: '会话',
                    active: true,
                    badgeCount: widget.unreadTotal,
                    onTap: () {},
                    semanticsLabel: '会话',
                  ),
                  if (widget.isAdmin) ...[
                    const SizedBox(height: 4),
                    _RailNavItem(
                      icon: Icons.verified_user_outlined,
                      label: '管理后台',
                      onTap: widget.onOpenAdmin,
                      semanticsLabel: '管理后台',
                    ),
                  ],
                  const SizedBox(height: 4),
                  _RailNavItem(
                    icon: isDark
                        ? Icons.light_mode_outlined
                        : Icons.dark_mode_outlined,
                    label: '切换主题',
                    onTap: _toggleTheme,
                    semanticsLabel: isDark ? '切换到浅色主题' : '切换到深色主题',
                  ),
                ],
              ),
            ),
          ),
          // Bottom user block
          Container(
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: c.borderSubtle)),
            ),
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    UiAvatar.size(
                      displayName,
                      src: avatarUrl,
                      size: 36,
                      radius: 10,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            displayName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              height: 1.3,
                              color: c.textPrimary,
                            ),
                          ),
                          if (username.isNotEmpty)
                            Text(
                              '@$username',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.5,
                                height: 1.3,
                                color: c.textMuted,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: _RailNavItem(
                        icon: Icons.settings_outlined,
                        label: '设置',
                        dense: true,
                        onTap: widget.onOpenSettings,
                        semanticsLabel: '设置',
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: _RailNavItem(
                        icon: Icons.logout_rounded,
                        label: '退出登录',
                        dense: true,
                        color: c.danger,
                        onTap: widget.onLogout,
                        semanticsLabel: '退出登录',
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _RailNavItem extends StatelessWidget {
  const _RailNavItem({
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
    this.dense = false,
    this.badgeCount = 0,
    this.color,
    this.semanticsLabel,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool active;
  final bool dense;
  final int badgeCount;
  final Color? color;
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final fg = color ??
        (active ? c.accent : c.textSecondary);
    final height = dense ? 38.0 : 42.0;
    final radius = BorderRadius.circular(10);
    return Semantics(
      button: true,
      selected: active,
      label: semanticsLabel ?? label,
      child: Material(
        color: active ? c.accentSoft : Colors.transparent,
        borderRadius: radius,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          borderRadius: radius,
          hoverColor: active ? c.accentSoft : c.bgHover,
          focusColor: c.bgActive,
          splashColor: c.accentSoft,
          child: SizedBox(
            height: height,
            child: Stack(
              children: [
                if (active)
                  Positioned(
                    left: 0,
                    top: 8,
                    bottom: 8,
                    child: Container(
                      width: 3,
                      decoration: BoxDecoration(
                        color: c.accent,
                        borderRadius: const BorderRadius.horizontal(
                          right: Radius.circular(3),
                        ),
                      ),
                    ),
                  ),
                Padding(
                  padding: EdgeInsets.only(
                    left: dense ? 10 : 14,
                    right: dense ? 8 : 10,
                  ),
                  child: Row(
                    children: [
                      Icon(icon, size: dense ? 16 : 19, color: fg),
                      SizedBox(width: dense ? 6 : 10),
                      Expanded(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: dense ? 12.5 : 13.5,
                            fontWeight:
                                active ? FontWeight.w600 : FontWeight.w500,
                            height: 1.2,
                            color: active ? c.accent : (color ?? c.textSecondary),
                          ),
                        ),
                      ),
                      if (badgeCount > 0 && !dense) ...[
                        const SizedBox(width: 6),
                        Container(
                          constraints: const BoxConstraints(minWidth: 20),
                          height: 20,
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: c.dangerFill,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            badgeCount > 99 ? '99+' : '$badgeCount',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              height: 1,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ],
                    ],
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
