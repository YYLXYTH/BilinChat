import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../state/app_controller.dart';
import 'chat/shell_widgets.dart';
import 'common_widgets.dart';
import 'settings_page.dart';
import 'theme.dart';

// -----------------------------------------------------------------------------
// Helpers
// -----------------------------------------------------------------------------

Map<String, dynamic> _mapOf(dynamic v) =>
    v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};

List<Map<String, dynamic>> _listOf(dynamic v) => v is List
    ? v.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
    : <Map<String, dynamic>>[];

String _shortTime(dynamic v) {
  final s = v?.toString() ?? '';
  return s.length >= 19 ? s.substring(0, 19).replaceAll('T', ' ') : s;
}

int _asInt(dynamic v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;

bool _isAdminMap(Map<String, dynamic> u) {
  final raw = u['isAdmin'];
  return raw == true ||
      raw == 1 ||
      raw == '1' ||
      raw == 'true' ||
      '${u['role'] ?? ''}'.toLowerCase() == 'admin';
}

String _resolveUrl(AppController c, String raw) {
  final url = raw.trim();
  if (url.isEmpty) return '';
  if (url.startsWith('http://') || url.startsWith('https://')) return url;
  return c.api.absoluteUrl(url);
}

void _toast(BuildContext context, String message) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

Future<bool> _confirm(
  BuildContext context,
  String title,
  String content, {
  String confirmLabel = '确定',
  bool danger = false,
  String? requireText,
}) async {
  final input = requireText == null ? null : TextEditingController();
  final target = requireText?.trim() ?? '';
  var canConfirm = target.isEmpty;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) {
      final c = FlatColors.of(ctx);
      return StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          scrollable: true,
          title: Text(title),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(content),
              if (input != null) ...[
                const SizedBox(height: 12),
                Text(
                  '此操作不可恢复。请输入“$target”以确认：',
                  style: TextStyle(
                    color: c.textSecondary,
                    fontSize: 13,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: input,
                  autofocus: true,
                  style: TextStyle(fontSize: 14, color: c.textPrimary),
                  onChanged: (value) =>
                      setLocal(() => canConfirm = value.trim() == target),
                  onSubmitted: (_) {
                    if (canConfirm) Navigator.pop(ctx, true);
                  },
                  decoration: _dec(c, target),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              style: danger
                  ? FilledButton.styleFrom(
                      backgroundColor: c.dangerFill,
                      foregroundColor: Colors.white,
                    )
                  : null,
              onPressed: canConfirm ? () => Navigator.pop(ctx, true) : null,
              child: Text(confirmLabel),
            ),
          ],
        ),
      );
    },
  );
  input?.dispose();
  return ok == true;
}

Widget _banners(String info, String error) {
  if (info.isEmpty && error.isEmpty) return const SizedBox.shrink();
  return Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (error.isNotEmpty) UiErrorText(error),
        if (error.isNotEmpty && info.isNotEmpty) const SizedBox(height: 8),
        if (info.isNotEmpty) UiInfoBanner(info),
      ],
    ),
  );
}

InputDecoration _dec(
  FlatColors c,
  String hint, {
  Widget? prefix,
  Widget? suffix,
}) {
  OutlineInputBorder border(Color color, [double width = 1]) =>
      OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: color, width: width),
      );
  return InputDecoration(
    hintText: hint,
    hintStyle: TextStyle(color: c.textMuted, fontSize: 13.5),
    prefixIcon: prefix,
    prefixIconConstraints: const BoxConstraints(minWidth: 38, minHeight: 38),
    suffixIcon: suffix,
    suffixIconConstraints: const BoxConstraints(minWidth: 38, minHeight: 38),
    isDense: true,
    filled: true,
    fillColor: c.bgInput,
    contentPadding: const EdgeInsets.symmetric(horizontal: 11, vertical: 11),
    border: border(c.border),
    enabledBorder: border(c.border),
    disabledBorder: border(c.border),
    focusedBorder: border(c.accent, 1.5),
    errorBorder: border(c.danger),
    focusedErrorBorder: border(c.danger, 1.5),
  );
}

Widget _tf(
  BuildContext context,
  TextEditingController controller,
  String hint, {
  bool obscure = false,
  bool enabled = true,
  ValueChanged<String>? onSubmitted,
  TextInputType? keyboardType,
  int maxLines = 1,
  Widget? suffix,
  Widget? prefix,
  ValueChanged<String>? onChanged,
}) {
  final c = FlatColors.of(context);
  final field = TextField(
    controller: controller,
    obscureText: obscure,
    enabled: enabled,
    onSubmitted: onSubmitted,
    onChanged: maxLines > 1
        ? (value) {
            if (value.contains('\n') || value.contains('\r')) {
              final clean = value.replaceAll(RegExp(r'[\r\n]+'), '');
              controller.value = TextEditingValue(
                text: clean,
                selection: TextSelection.collapsed(offset: clean.length),
              );
              onChanged?.call(clean);
              return;
            }
            onChanged?.call(value);
          }
        : onChanged,
    keyboardType: keyboardType,
    minLines: maxLines > 1 ? 3 : 1,
    maxLines: maxLines,
    style: TextStyle(fontSize: 13.5, color: c.textPrimary),
    decoration: _dec(c, hint, prefix: prefix, suffix: suffix),
  );
  if (maxLines > 1) {
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 84),
      child: field,
    );
  }
  return ConstrainedBox(
    constraints: const BoxConstraints(minHeight: 44),
    child: field,
  );
}

Widget _fieldBlock(
  BuildContext context,
  String label,
  Widget child, {
  String? hint,
}) {
  final c = FlatColors.of(context);
  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      UiField(label: label, labelSize: 12.5, child: child),
      if (hint != null && hint.isNotEmpty) ...[
        const SizedBox(height: 5),
        Text(
          hint,
          style: TextStyle(color: c.textMuted, fontSize: 12, height: 1.5),
        ),
      ],
    ],
  );
}

Widget _adminBody(BuildContext context, List<Widget> children) {
  return LayoutBuilder(
    builder: (context, constraints) {
      final pad = constraints.maxWidth >= 720 ? 28.0 : 14.0;
      return SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(pad, 26, pad, 56),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1120),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
        ),
      );
    },
  );
}

Widget _panel(
  BuildContext context, {
  required Widget child,
  EdgeInsetsGeometry padding = const EdgeInsets.all(18),
  EdgeInsetsGeometry margin = const EdgeInsets.only(bottom: 14),
  double radius = 15,
  Color? color,
  BoxBorder? border,
}) {
  final c = FlatColors.of(context);
  return Container(
    width: double.infinity,
    margin: margin,
    padding: padding,
    decoration: BoxDecoration(
      color: color ?? c.bgSurface,
      border: border ?? Border.all(color: c.borderSubtle),
      borderRadius: BorderRadius.circular(radius),
    ),
    child: child,
  );
}

Widget _panelTitle(BuildContext context, String title, {Widget? trailing}) {
  final c = FlatColors.of(context);
  return Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Row(
      children: [
        Container(
          width: 3,
          height: 15,
          decoration: BoxDecoration(
            color: c.accent,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            title,
            style: TextStyle(
              color: c.textPrimary,
              fontSize: 14.5,
              fontWeight: FontWeight.w700,
              height: 1.35,
            ),
          ),
        ),
        if (trailing != null) ...[const SizedBox(width: 8), trailing],
      ],
    ),
  );
}

Widget _pageHeader(
  BuildContext context,
  String title,
  String description, {
  List<Widget> actions = const [],
}) {
  final c = FlatColors.of(context);
  final left = Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(
        title,
        style: TextStyle(
          color: c.textPrimary,
          fontSize: 22,
          fontWeight: FontWeight.w700,
          height: 1.3,
          letterSpacing: -0.2,
        ),
      ),
      const SizedBox(height: 5),
      Text(
        description,
        style: TextStyle(color: c.textMuted, fontSize: 13.5, height: 1.55),
      ),
    ],
  );
  if (actions.isEmpty) {
    return Padding(padding: const EdgeInsets.only(bottom: 18), child: left);
  }
  return LayoutBuilder(
    builder: (context, constraints) {
      final right = Wrap(spacing: 8, runSpacing: 8, children: actions);
      if (constraints.maxWidth >= 640) {
        return Padding(
          padding: const EdgeInsets.only(bottom: 18),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(child: left),
              const SizedBox(width: 12),
              right,
            ],
          ),
        );
      }
      return Padding(
        padding: const EdgeInsets.only(bottom: 18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [left, const SizedBox(height: 12), right],
        ),
      );
    },
  );
}

class _MetricData {
  const _MetricData(this.label, this.value, this.tone);
  final String label;
  final String value;
  final int tone;
}

Widget _metrics(BuildContext context, List<_MetricData> items) {
  final c = FlatColors.of(context);
  Color toneColor(int tone) {
    switch (tone % 4) {
      case 0:
        return c.accent;
      case 1:
        return c.success;
      case 2:
        return c.warning;
      default:
        return c.violet;
    }
  }

  Widget card(int index) {
    final item = items[index];
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: BoxDecoration(
        color: c.bgSurface,
        border: Border.all(color: c.borderSubtle),
        borderRadius: BorderRadius.circular(13),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 26,
            height: 3,
            decoration: BoxDecoration(
              color: toneColor(item.tone),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            item.value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: c.textPrimary,
              fontSize: 24,
              fontWeight: FontWeight.w700,
              height: 1.15,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            item.label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: c.textMuted,
              fontSize: 12.5,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }

  return LayoutBuilder(
    builder: (context, constraints) {
      const gap = 12.0;
      final cols = constraints.maxWidth >= 760
          ? items.length
          : (constraints.maxWidth >= 420 ? 2 : 1);
      final safeCols = cols < 1 ? 1 : cols;
      final width = (constraints.maxWidth - gap * (safeCols - 1)) / safeCols;
      return Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (var i = 0; i < items.length; i++)
              SizedBox(width: width, child: card(i)),
          ],
        ),
      );
    },
  );
}

Widget _emptyHint(BuildContext context, String text) {
  final c = FlatColors.of(context);
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 26, horizontal: 12),
    child: Center(
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: TextStyle(color: c.textMuted, fontSize: 13, height: 1.5),
      ),
    ),
  );
}

Widget _loadingBox() => const Padding(
  padding: EdgeInsets.symmetric(vertical: 64),
  child: Center(child: CircularProgressIndicator()),
);

Widget _divider(BuildContext context) =>
    Divider(height: 1, color: FlatColors.of(context).borderSubtle);

// -----------------------------------------------------------------------------
// Admin shell (flat sidebar + content workspace)
// -----------------------------------------------------------------------------

class AdminPage extends StatefulWidget {
  const AdminPage({super.key, required this.controller});

  final AppController controller;

  @override
  State<AdminPage> createState() => _AdminPageState();
}

class _AdminPageState extends State<AdminPage> {
  static const _labels = ['概览', '用户', '邀请链接', '频道/私信', '消息', '站点设置'];
  static const _icons = [
    Icons.dashboard_outlined,
    Icons.people_outline,
    Icons.card_giftcard_outlined,
    Icons.forum_outlined,
    Icons.message_outlined,
    Icons.settings_outlined,
  ];

  int _tab = 0;
  late final List<Widget> _pages;

  @override
  void initState() {
    super.initState();
    _pages = [
      _OverviewTab(controller: widget.controller),
      _UsersTab(controller: widget.controller),
      _InvitesTab(controller: widget.controller),
      _RoomsTab(controller: widget.controller),
      _MessagesTab(controller: widget.controller),
      _SiteSettingsTab(key: _siteSettingsKey, controller: widget.controller),
    ];
  }

  final GlobalKey<_SiteSettingsTabState> _siteSettingsKey =
      GlobalKey<_SiteSettingsTabState>();

  void _go(int index) {
    if (_tab != index) setState(() => _tab = index);
  }

  void _openSettings() {
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => SettingsPage(controller: widget.controller),
      ),
    );
  }

  String _siteName() {
    final raw = widget.controller.site.siteName.trim();
    return raw.isEmpty ? 'BilinChat' : raw;
  }

  Widget _sideItem(BuildContext context, int index) {
    final c = FlatColors.of(context);
    final active = _tab == index;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _go(index),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            height: 42,
            decoration: BoxDecoration(
              color: active ? c.accentSoft : Colors.transparent,
              borderRadius: BorderRadius.circular(9),
            ),
            child: Row(
              children: [
                AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  width: 3,
                  height: 20,
                  decoration: BoxDecoration(
                    color: active ? c.accent : Colors.transparent,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(width: 8),
                Icon(
                  _icons[index],
                  size: 18,
                  color: active ? c.accent : c.textSecondary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _labels[index],
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: active ? c.accent : c.textSecondary,
                      fontSize: 13.5,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w500,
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

  Widget _sidebar(BuildContext context) {
    final c = FlatColors.of(context);
    final name = _siteName();
    final icon = shellSiteIconUrl(
      widget.controller,
      widget.controller.site.siteIconUrl,
    );
    return Container(
      width: 240,
      decoration: BoxDecoration(
        color: c.bgSidebar,
        border: Border(right: BorderSide(color: c.borderSubtle)),
      ),
      child: SafeArea(
        right: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 20, 18, 16),
              child: Row(
                children: [
                  ShellBrandMark(
                    iconUrl: icon,
                    fallbackName: name,
                    size: 38,
                    radius: 11,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: c.textPrimary,
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '管理后台',
                          style: TextStyle(color: c.textMuted, fontSize: 11.5),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(21, 2, 18, 8),
              child: Text(
                '工作台',
                style: TextStyle(
                  color: c.textMuted,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.6,
                ),
              ),
            ),
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                itemCount: _labels.length,
                itemBuilder: (context, i) => _sideItem(context, i),
              ),
            ),
            Container(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 14),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: c.borderSubtle)),
              ),
              child: Column(
                children: [
                  UiButton(
                    variant: UiButtonVariant.secondary,
                    size: UiButtonSize.small,
                    icon: Icons.settings_outlined,
                    label: '个人设置',
                    expanded: true,
                    onPressed: _openSettings,
                  ),
                  const SizedBox(height: 8),
                  UiButton(
                    variant: UiButtonVariant.ghost,
                    size: UiButtonSize.small,
                    icon: Icons.arrow_back,
                    label: '返回聊天',
                    expanded: true,
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _mobileTab(BuildContext context, int index) {
    final c = FlatColors.of(context);
    final active = _tab == index;
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _go(index),
          child: Container(
            height: 32,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: active ? c.accentSoft : c.bgSurface2,
              border: Border.all(color: active ? c.accent : c.borderSubtle),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  _icons[index],
                  size: 15,
                  color: active ? c.accent : c.textSecondary,
                ),
                const SizedBox(width: 5),
                Text(
                  _labels[index],
                  style: TextStyle(
                    color: active ? c.accent : c.textSecondary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _mobileBar(BuildContext context) {
    final c = FlatColors.of(context);
    return Container(
      decoration: BoxDecoration(
        color: c.bgSidebar,
        border: Border(bottom: BorderSide(color: c.borderSubtle)),
      ),
      child: SafeArea(
        bottom: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 14, 4),
              child: Row(
                children: [
                  UiButton(
                    variant: UiButtonVariant.ghost,
                    size: UiButtonSize.iconSmall,
                    icon: Icons.arrow_back,
                    label: '',
                    tooltip: '返回聊天',
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '${_siteName()} · 管理后台',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: c.textPrimary,
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(
              height: 42,
              child: ListView.builder(
                padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
                scrollDirection: Axis.horizontal,
                itemCount: _labels.length,
                itemBuilder: _mobileTab,
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    if (widget.controller.session?.isAdmin != true) {
      return Scaffold(
        backgroundColor: c.bgApp,
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              child: _panel(
                context,
                margin: EdgeInsets.zero,
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 52,
                      height: 52,
                      decoration: BoxDecoration(
                        color: c.dangerSoft,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Icon(
                        Icons.lock_outline,
                        color: c.danger,
                        size: 24,
                      ),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      '无权限访问管理后台',
                      style: TextStyle(
                        color: c.textPrimary,
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '当前账号不是管理员，请使用管理员账号登录。',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: c.textMuted,
                        fontSize: 13,
                        height: 1.5,
                      ),
                    ),
                    const SizedBox(height: 16),
                    UiButton(
                      variant: UiButtonVariant.secondary,
                      size: UiButtonSize.small,
                      icon: Icons.arrow_back,
                      label: '返回聊天',
                      onPressed: () => Navigator.of(context).maybePop(),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }
    return Scaffold(
      backgroundColor: c.bgApp,
      body: LayoutBuilder(
        builder: (context, constraints) {
          final content = IndexedStack(index: _tab, children: _pages);
          if (constraints.maxWidth >= 1024) {
            return Row(
              children: [
                _sidebar(context),
                Expanded(child: content),
              ],
            );
          }
          return Column(
            children: [
              _mobileBar(context),
              Expanded(child: content),
            ],
          );
        },
      ),
      bottomNavigationBar: _tab == 5 &&
              MediaQuery.sizeOf(context).width < 1024
          ? SafeArea(
              child: Material(
                color: c.bgSurface,
                elevation: 0,
                child: Container(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                  decoration: BoxDecoration(
                    border: Border(top: BorderSide(color: c.borderSubtle)),
                  ),
                  child: UiButton(
                    icon: Icons.save_outlined,
                    label: '保存站点设置',
                    onPressed: () {
                      _siteSettingsKey.currentState?.saveFromBottomBar();
                    },
                  ),
                ),
              ),
            )
          : null,
    );
  }
}

// -----------------------------------------------------------------------------
// Overview
// -----------------------------------------------------------------------------

class _OverviewTab extends StatefulWidget {
  const _OverviewTab({required this.controller});
  final AppController controller;

  @override
  State<_OverviewTab> createState() => _OverviewTabState();
}

class _OverviewTabState extends State<_OverviewTab> {
  Map<String, dynamic>? _data;
  bool _loading = true;
  String _error = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final data = await widget.controller.api.adminOverview();
      if (mounted) setState(() => _data = data);
    } catch (e) {
      if (mounted) setState(() => _error = '加载站点概况失败：$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Widget _userRow(BuildContext context, Map<String, dynamic> u) {
    final c = FlatColors.of(context);
    final username = '${u['username'] ?? ''}';
    final display = '${u['displayName'] ?? ''}'.trim().isEmpty
        ? username
        : '${u['displayName']}';
    final avatar = _resolveUrl(widget.controller, '${u['avatarUrl'] ?? ''}');
    final disabled = u['isDisabled'] == true;
    final admin = _isAdminMap(u);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          UiAvatar.size(display, src: avatar, size: 34, radius: 9),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  display,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: c.textPrimary,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '@$username${_shortTime(u['createdAt']).isEmpty ? '' : ' · 创建于 ${_shortTime(u['createdAt'])}'}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: c.textMuted, fontSize: 12),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (admin) ...[const UiBadge(text: '管理员'), const SizedBox(width: 5)],
          UiBadge(
            text: disabled ? '已禁用' : '正常',
            variant: disabled
                ? UiBadgeVariant.secondary
                : UiBadgeVariant.success,
          ),
        ],
      ),
    );
  }

  Widget _channelRow(BuildContext context, Map<String, dynamic> ch) {
    final c = FlatColors.of(context);
    final name = '${ch['name'] ?? ch['title'] ?? '频道 ${ch['id'] ?? ''}'}';
    final kind = '${ch['kind'] ?? 'public'}';
    final private = kind == 'private';
    final members = ch['memberCount'] ?? ch['membersCount'];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: private ? c.violetSoft : c.accentSoft,
              borderRadius: BorderRadius.circular(9),
            ),
            child: Icon(
              private ? Icons.lock_outline : Icons.tag,
              size: 17,
              color: private ? c.violet : c.accent,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: c.textPrimary,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${private ? '私有频道' : '公开频道'}${members != null ? ' · 成员 $members' : ''}',
                  style: TextStyle(color: c.textMuted, fontSize: 12),
                ),
              ],
            ),
          ),
          UiBadge(
            text: private ? '私有' : '公开',
            variant: private
                ? UiBadgeVariant.secondary
                : UiBadgeVariant.defaultVariant,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = _data ?? <String, dynamic>{};
    final users = _listOf(data['users']);
    final channels = _listOf(data['channels']);
    final dms = _listOf(data['dms']);
    final site = _mapOf(data['site']);
    final siteName = '${site['siteName'] ?? widget.controller.site.siteName}'
        .trim();
    return _adminBody(context, [
      _pageHeader(
        context,
        '站点概览',
        '快速了解站点规模与最近活跃的账号和频道。',
        actions: [
          UiButton(
            variant: UiButtonVariant.secondary,
            size: UiButtonSize.small,
            icon: Icons.refresh,
            label: _loading ? '刷新中…' : '刷新',
            loading: _loading,
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
      _banners('', _error),
      if (_loading && _data == null) _loadingBox(),
      if (_data != null) ...[
        _metrics(context, [
          _MetricData('用户数', '${users.length}', 0),
          _MetricData('群组数', '${channels.length}', 1),
          _MetricData('私信数', '${dms.length}', 2),
          _MetricData('站点名称', siteName.isEmpty ? 'BilinChat' : siteName, 3),
        ]),
        _panel(
          context,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _panelTitle(context, '最近用户'),
              if (users.isEmpty)
                _emptyHint(context, '暂无用户')
              else
                for (var i = 0; i < users.take(6).length; i++) ...[
                  if (i > 0) _divider(context),
                  _userRow(context, users[i]),
                ],
            ],
          ),
        ),
        _panel(
          context,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _panelTitle(context, '频道列表'),
              if (channels.isEmpty)
                _emptyHint(context, '暂无频道')
              else
                for (var i = 0; i < channels.take(8).length; i++) ...[
                  if (i > 0) _divider(context),
                  _channelRow(context, channels[i]),
                ],
            ],
          ),
        ),
      ],
    ]);
  }
}

// -----------------------------------------------------------------------------
// Users
// -----------------------------------------------------------------------------

class _UsersTab extends StatefulWidget {
  const _UsersTab({required this.controller});
  final AppController controller;

  @override
  State<_UsersTab> createState() => _UsersTabState();
}

class _UsersTabState extends State<_UsersTab> {
  final _username = TextEditingController();
  final _displayName = TextEditingController();
  final _password = TextEditingController();

  List<Map<String, dynamic>> _users = [];
  bool _loading = true;
  bool _creating = false;
  bool _createAdmin = false;
  int _busyId = 0;
  int _typeBusyId = 0;
  String _info = '';
  String _error = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _username.dispose();
    _displayName.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final list = await widget.controller.api.adminUsers();
      if (mounted) setState(() => _users = list);
    } catch (e) {
      if (mounted) setState(() => _error = '加载用户失败：$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _createUser() async {
    if (_creating) return;
    final username = _username.text.trim();
    final display = _displayName.text.trim();
    final password = _password.text;
    if (username.isEmpty || password.isEmpty) {
      setState(() {
        _info = '';
        _error = '请填写用户名和初始密码';
      });
      return;
    }
    if (password.length < 6 || password.length > 128) {
      setState(() {
        _info = '';
        _error = '初始密码长度需为 6-128 个字符';
      });
      return;
    }
    setState(() {
      _creating = true;
      _info = '';
      _error = '';
    });
    try {
      await widget.controller.api.createAdminUser(
        username: username,
        password: password,
        displayName: display.isEmpty ? null : display,
        isAdmin: _createAdmin,
      );
      if (!mounted) return;
      _username.clear();
      _displayName.clear();
      _password.clear();
      setState(() {
        _createAdmin = false;
        _creating = false;
        _info = '用户已创建';
      });
      await _load();
    } catch (e) {
      if (mounted) {
        setState(() {
          _creating = false;
          _error = '创建用户失败：$e';
        });
      }
    }
  }

  Future<void> _toggleDisabled(Map<String, dynamic> user) async {
    final id = _asInt(user['id']);
    if (id == 0 || _busyId != 0 || _typeBusyId != 0) return;
    final disabled = user['isDisabled'] == true;
    final name = '${user['displayName'] ?? user['username'] ?? ''}'.trim();
    if (!disabled) {
      final ok = await _confirm(
        context,
        '禁用用户',
        '确定禁用用户 $name 吗？禁用后该用户将无法登录。',
        confirmLabel: '确认禁用用户',
        danger: true,
      );
      if (!ok) return;
    }
    setState(() {
      _busyId = id;
      _info = '';
      _error = '';
    });
    try {
      final displayName = '${user['displayName'] ?? ''}'.trim();
      await widget.controller.api.updateAdminUser(
        id,
        isDisabled: !disabled,
        displayName: displayName.isEmpty ? null : displayName,
      );
      if (!mounted) return;
      setState(() {
        _busyId = 0;
        _info = disabled ? '已启用用户 $name' : '已禁用用户 $name';
      });
      await _load();
    } catch (e) {
      if (mounted) {
        setState(() {
          _busyId = 0;
          _error = '更新用户状态失败：$e';
        });
      }
    }
  }

  Future<void> _toggleAdmin(
    Map<String, dynamic> user,
    bool currentlyAdmin,
  ) async {
    final id = _asInt(user['id']);
    final selfId = widget.controller.session?.userId ?? 0;
    if (id == 0 || id == selfId || _typeBusyId != 0 || _busyId != 0) return;
    final name = '${user['displayName'] ?? user['username'] ?? ''}'.trim();
    if (currentlyAdmin) {
      final ok = await _confirm(
        context,
        '移除管理员',
        '确认将 $name 的管理员身份移除吗？',
        confirmLabel: '确认移除管理员',
        danger: true,
      );
      if (!ok) return;
    }
    setState(() {
      _typeBusyId = id;
      _info = '';
      _error = '';
    });
    try {
      await widget.controller.api.updateAdminUser(id, isAdmin: !currentlyAdmin);
      if (!mounted) return;
      setState(() {
        _typeBusyId = 0;
        _info = currentlyAdmin ? '已移除 $name 的管理员身份' : '已将 $name 设为管理员';
      });
      await _load();
    } catch (e) {
      if (mounted) {
        setState(() {
          _typeBusyId = 0;
          _error = '更新用户类型失败：$e';
        });
      }
    }
  }

  Future<void> _resetPassword(Map<String, dynamic> user) async {
    final id = _asInt(user['id']);
    final name = '${user['displayName'] ?? user['username'] ?? ''}'.trim();
    final flat = FlatColors.of(context);
    final controller = TextEditingController();
    String? localError;
    final next = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          void submit() {
            final pw = controller.text;
            if (pw.length < 6 || pw.length > 128) {
              setLocal(() => localError = '密码长度需为 6-128 个字符');
              return;
            }
            Navigator.pop(ctx, pw);
          }

          return AlertDialog(
            scrollable: true,
            title: const Text('重置密码'),
            content: SizedBox(
              width: 340,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '为用户 $name 设置新密码（6-128 位）。',
                    style: TextStyle(
                      color: flat.textSecondary,
                      fontSize: 13,
                      height: 1.5,
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: controller,
                    obscureText: true,
                    autofocus: true,
                    onSubmitted: (_) => submit(),
                    style: TextStyle(fontSize: 14, color: flat.textPrimary),
                    decoration: _dec(flat, '输入新密码'),
                  ),
                  if (localError != null) ...[
                    const SizedBox(height: 8),
                    UiErrorText(localError!),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('取消'),
              ),
              FilledButton(onPressed: submit, child: const Text('重置')),
            ],
          );
        },
      ),
    );
    controller.dispose();
    if (next == null || !mounted) return;
    setState(() {
      _busyId = id;
      _info = '';
      _error = '';
    });
    try {
      await widget.controller.api.resetAdminUserPassword(id, next);
      if (!mounted) return;
      setState(() {
        _busyId = 0;
        _info = '已为用户 $name 重置密码';
      });
      _toast(context, '密码已重置');
    } catch (e) {
      if (mounted) {
        setState(() {
          _busyId = 0;
          _error = '重置密码失败：$e';
        });
      }
    }
  }

  Future<void> _deleteUser(Map<String, dynamic> user) async {
    final id = _asInt(user['id']);
    if (id == 0 || id == (widget.controller.session?.userId ?? 0)) return;
    final name = '${user['displayName'] ?? user['username'] ?? ''}'.trim();
    final ok = await _confirm(
      context,
      '删除用户',
      '确认删除用户 $name 吗？此操作不可恢复，该用户的账号与登录状态将被移除。',
      confirmLabel: '确认删除用户',
      danger: true,
      requireText: name.isEmpty ? '删除' : name,
    );
    if (!ok || !mounted) return;
    setState(() {
      _busyId = id;
      _info = '';
      _error = '';
    });
    try {
      await widget.controller.api.deleteAdminUser(id);
      if (!mounted) return;
      setState(() {
        _busyId = 0;
        _info = '已删除用户 $name';
      });
      await _load();
    } catch (e) {
      if (mounted) {
        setState(() {
          _busyId = 0;
          _error = '删除用户失败：$e';
        });
      }
    }
  }

  Widget _userRow(BuildContext context, Map<String, dynamic> user) {
    final c = FlatColors.of(context);
    final id = _asInt(user['id']);
    final selfId = widget.controller.session?.userId ?? 0;
    final isSelf = id == selfId;
    final username = '${user['username'] ?? ''}';
    final name = '${user['displayName'] ?? ''}'.trim().isEmpty
        ? username
        : '${user['displayName']}';
    final avatar = _resolveUrl(widget.controller, '${user['avatarUrl'] ?? ''}');
    final disabled = user['isDisabled'] == true;
    final admin = _isAdminMap(user);
    final busy = _busyId == id || _typeBusyId == id;

    final info = Row(
      children: [
        UiAvatar.size(name, src: avatar, size: 40, radius: 11),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    name,
                    style: TextStyle(
                      color: c.textPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (admin) const UiBadge(text: '管理员'),
                  UiBadge(
                    text: disabled ? '已禁用' : '正常',
                    variant: disabled
                        ? UiBadgeVariant.secondary
                        : UiBadgeVariant.success,
                  ),
                ],
              ),
              const SizedBox(height: 3),
              Text(
                '@$username${isSelf ? ' · 当前账号' : ''} · 创建于 ${_shortTime(user['createdAt'])}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: c.textMuted,
                  fontSize: 12,
                  height: 1.45,
                ),
              ),
            ],
          ),
        ),
      ],
    );

    final actions = Wrap(
      spacing: 7,
      runSpacing: 7,
      alignment: WrapAlignment.end,
      children: [
        UiButton(
          variant: UiButtonVariant.secondary,
          size: UiButtonSize.small,
          label: admin ? '取消管理员' : '设为管理员',
          tooltip: isSelf ? '不能修改自己的管理员身份' : '切换用户类型',
          onPressed: (isSelf || busy) ? null : () => _toggleAdmin(user, admin),
        ),
        UiButton(
          variant: UiButtonVariant.secondary,
          size: UiButtonSize.small,
          label: disabled ? '启用' : '禁用',
          onPressed: busy ? null : () => _toggleDisabled(user),
        ),
        UiButton(
          variant: UiButtonVariant.secondary,
          size: UiButtonSize.small,
          label: '重置密码',
          onPressed: busy ? null : () => _resetPassword(user),
        ),
        UiButton(
          variant: UiButtonVariant.destructive,
          size: UiButtonSize.small,
          label: '删除',
          tooltip: isSelf ? '不能删除当前登录账号' : '删除用户',
          onPressed: (isSelf || busy) ? null : () => _deleteUser(user),
        ),
      ],
    );

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth >= 860) {
            return Row(
              children: [
                Expanded(flex: 5, child: info),
                const SizedBox(width: 14),
                Expanded(
                  flex: 4,
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: actions,
                  ),
                ),
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              info,
              const SizedBox(height: 10),
              Padding(padding: const EdgeInsets.only(left: 52), child: actions),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final activeCount = _users.where((u) => u['isDisabled'] != true).length;
    final disabledCount = _users.where((u) => u['isDisabled'] == true).length;
    final adminCount = _users.where(_isAdminMap).length;
    return _adminBody(context, [
      _pageHeader(
        context,
        '用户管理',
        '创建站内账号、分配管理员、禁用用户或重置密码。',
        actions: [
          UiButton(
            variant: UiButtonVariant.secondary,
            size: UiButtonSize.small,
            icon: Icons.refresh,
            label: _loading ? '刷新中…' : '刷新',
            loading: _loading,
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
      _banners(_info, _error),
      _metrics(context, [
        _MetricData('总用户数', '${_users.length}', 0),
        _MetricData('正常用户', '$activeCount', 1),
        _MetricData('已禁用', '$disabledCount', 2),
        _MetricData('管理员', '$adminCount', 3),
      ]),
      _panel(
        context,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _panelTitle(context, '创建用户'),
            LayoutBuilder(
              builder: (context, constraints) {
                const gap = 12.0;
                final cols = constraints.maxWidth >= 720
                    ? 3
                    : (constraints.maxWidth >= 460 ? 2 : 1);
                final width = (constraints.maxWidth - gap * (cols - 1)) / cols;
                return Wrap(
                  spacing: gap,
                  runSpacing: gap,
                  crossAxisAlignment: WrapCrossAlignment.end,
                  children: [
                    SizedBox(
                      width: width,
                      child: _fieldBlock(
                        context,
                        '用户名',
                        _tf(
                          context,
                          _username,
                          '登录用户名',
                          enabled: !_creating,
                          onSubmitted: (_) => _createUser(),
                        ),
                      ),
                    ),
                    SizedBox(
                      width: width,
                      child: _fieldBlock(
                        context,
                        '显示名称',
                        _tf(
                          context,
                          _displayName,
                          '聊天中显示的名称（可选）',
                          enabled: !_creating,
                        ),
                      ),
                    ),
                    SizedBox(
                      width: width,
                      child: _fieldBlock(
                        context,
                        '初始密码',
                        _tf(
                          context,
                          _password,
                          '设置初始登录密码（6-128 位）',
                          obscure: true,
                          enabled: !_creating,
                          onSubmitted: (_) => _createUser(),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                UiSwitch(
                  value: _createAdmin,
                  semanticLabel: '设为管理员',
                  onChanged: _creating
                      ? null
                      : (v) => setState(() => _createAdmin = v),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '设为管理员',
                        style: TextStyle(
                          color: c.textPrimary,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        '新用户将拥有管理后台访问权限。',
                        style: TextStyle(color: c.textMuted, fontSize: 12),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Align(
              alignment: Alignment.centerLeft,
              child: UiButton(
                icon: Icons.person_add_alt_1_outlined,
                label: _creating ? '创建中…' : '创建用户',
                loading: _creating,
                onPressed: _creating ? null : _createUser,
              ),
            ),
          ],
        ),
      ),
      _panel(
        context,
        padding: EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 0),
              child: _panelTitle(
                context,
                '用户列表',
                trailing: Text(
                  '${_users.length} 个账号',
                  style: TextStyle(color: c.textMuted, fontSize: 12),
                ),
              ),
            ),
            if (_loading && _users.isEmpty)
              _loadingBox()
            else if (_users.isEmpty)
              _emptyHint(context, '暂无用户数据。')
            else
              for (var i = 0; i < _users.length; i++) ...[
                if (i > 0) _divider(context),
                _userRow(context, _users[i]),
              ],
          ],
        ),
      ),
    ]);
  }
}

// -----------------------------------------------------------------------------
// Invites
// -----------------------------------------------------------------------------

class _InvitesTab extends StatefulWidget {
  const _InvitesTab({required this.controller});
  final AppController controller;

  @override
  State<_InvitesTab> createState() => _InvitesTabState();
}

class _InvitesTabState extends State<_InvitesTab> {
  final _note = TextEditingController();
  List<Map<String, dynamic>> _links = [];
  bool _loading = true;
  bool _creating = false;
  String _info = '';
  String _error = '';
  String _copiedKey = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final list = await widget.controller.api.adminRegisterLinks();
      if (mounted) setState(() => _links = list);
    } catch (e) {
      if (mounted) setState(() => _error = '加载邀请链接失败：$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _create() async {
    if (_creating) return;
    setState(() {
      _creating = true;
      _info = '';
      _error = '';
    });
    try {
      await widget.controller.api.createAdminRegisterLink(_note.text.trim());
      if (!mounted) return;
      _note.clear();
      setState(() {
        _creating = false;
        _info = '注册链接已创建';
      });
      await _load();
    } catch (e) {
      if (mounted) {
        setState(() {
          _creating = false;
          _error = '创建注册链接失败：$e';
        });
      }
    }
  }

  Future<void> _copy(String text, String key, String toastText) async {
    try {
      await Clipboard.setData(ClipboardData(text: text));
      if (!mounted) return;
      setState(() => _copiedKey = key);
      _toast(context, toastText);
      await Future<void>.delayed(const Duration(seconds: 2));
      if (mounted && _copiedKey == key) setState(() => _copiedKey = '');
    } catch (e) {
      if (mounted) {
        setState(() => _error = '复制失败，请手动复制：$e');
      }
    }
  }

  Future<void> _revoke(Map<String, dynamic> item) async {
    final id = _asInt(item['id']);
    if (id == 0) return;
    final ok = await _confirm(
      context,
      '停用邀请链接',
      '确认停用这个注册链接吗？停用后该链接将无法再用于注册。',
      confirmLabel: '确认停用链接',
      danger: true,
    );
    if (!ok || !mounted) return;
    setState(() {
      _info = '';
      _error = '';
    });
    try {
      await widget.controller.api.revokeAdminRegisterLink(id);
      if (!mounted) return;
      setState(() => _info = '注册链接已停用');
      await _load();
    } catch (e) {
      if (mounted) setState(() => _error = '停用注册链接失败：$e');
    }
  }

  String _status(Map<String, dynamic> item) {
    if (item['isAvailable'] == true) return 'available';
    if (item['deletedAt'] != null) return 'deleted';
    return 'used';
  }

  Widget _inviteCard(BuildContext context, Map<String, dynamic> item) {
    final c = FlatColors.of(context);
    final id = _asInt(item['id']);
    final token = '${item['token'] ?? ''}';
    final base = (widget.controller.serverUrl ?? '').replaceAll(
      RegExp(r'/+$'),
      '',
    );
    final url = '$base/register/$token';
    final status = _status(item);
    final note = '${item['note'] ?? ''}'.trim();
    final creator = '${item['creatorDisplayName'] ?? item['creatorName'] ?? ''}'
        .trim();
    final consumer =
        '${item['consumerDisplayName'] ?? item['consumerName'] ?? ''}'.trim();
    final badgeText = status == 'available'
        ? '可用 · 限 1 人注册'
        : (status == 'deleted' ? '已停用' : '已使用');
    final badgeVariant = status == 'available'
        ? UiBadgeVariant.success
        : (status == 'deleted'
              ? UiBadgeVariant.secondary
              : UiBadgeVariant.warning);
    final copiedUrl = _copiedKey == '$id:url';
    final copiedToken = _copiedKey == '$id:token';

    return _panel(
      context,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 10,
            runSpacing: 8,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    note.isEmpty ? '未命名注册链接' : note,
                    style: TextStyle(
                      color: c.textPrimary,
                      fontSize: 14.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  UiBadge(text: badgeText, variant: badgeVariant),
                ],
              ),
              Wrap(
                spacing: 7,
                runSpacing: 7,
                children: [
                  UiButton(
                    variant: UiButtonVariant.secondary,
                    size: UiButtonSize.small,
                    icon: copiedUrl ? Icons.check : Icons.copy_outlined,
                    label: copiedUrl ? '已复制' : '复制链接',
                    onPressed: token.isEmpty
                        ? null
                        : () => _copy(url, '$id:url', '已复制邀请链接'),
                  ),
                  UiButton(
                    variant: UiButtonVariant.secondary,
                    size: UiButtonSize.small,
                    label: copiedToken ? 'token 已复制' : '复制 token',
                    onPressed: token.isEmpty
                        ? null
                        : () => _copy(token, '$id:token', '已复制邀请 token'),
                  ),
                  if (status == 'available')
                    UiButton(
                      variant: UiButtonVariant.destructive,
                      size: UiButtonSize.small,
                      label: '停用',
                      onPressed: () => _revoke(item),
                    ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 11),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
            decoration: BoxDecoration(
              color: c.bgInput,
              border: Border.all(color: c.borderSubtle),
              borderRadius: BorderRadius.circular(9),
            ),
            child: SelectableText(
              url,
              style: TextStyle(
                color: c.accent,
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
                height: 1.45,
              ),
            ),
          ),
          const SizedBox(height: 9),
          Wrap(
            spacing: 14,
            runSpacing: 4,
            children: [
              Text(
                '创建者：${creator.isEmpty ? '未知' : creator}',
                style: TextStyle(color: c.textMuted, fontSize: 12),
              ),
              Text(
                '创建时间：${_shortTime(item['createdAt'])}',
                style: TextStyle(color: c.textMuted, fontSize: 12),
              ),
              if (consumer.isNotEmpty)
                Text(
                  '使用者：$consumer',
                  style: TextStyle(color: c.textMuted, fontSize: 12),
                ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return _adminBody(context, [
      _pageHeader(
        context,
        '邀请链接',
        '创建一次性注册链接，邀请新成员加入站点。',
        actions: [
          UiButton(
            variant: UiButtonVariant.secondary,
            size: UiButtonSize.small,
            icon: Icons.refresh,
            label: _loading ? '刷新中…' : '刷新',
            loading: _loading,
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
      _banners(_info, _error),
      _panel(
        context,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _panelTitle(context, '创建邀请链接'),
            LayoutBuilder(
              builder: (context, constraints) {
                final wide = constraints.maxWidth >= 560;
                final field = _fieldBlock(
                  context,
                  '链接备注',
                  _tf(
                    context,
                    _note,
                    '例如：四月新成员入口（可选）',
                    enabled: !_creating,
                    onSubmitted: (_) => _create(),
                  ),
                );
                final button = UiButton(
                  icon: Icons.add_link,
                  label: _creating ? '创建中…' : '创建一次性注册链接',
                  loading: _creating,
                  onPressed: _creating ? null : _create,
                );
                if (wide) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(child: field),
                      const SizedBox(width: 12),
                      button,
                    ],
                  );
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [field, const SizedBox(height: 12), button],
                );
              },
            ),
            const SizedBox(height: 9),
            Text(
              '每个邀请链接仅限 1 人注册；用户可在登录页的“邀请注册”中粘贴链接或 token。',
              style: TextStyle(color: c.textMuted, fontSize: 12, height: 1.5),
            ),
          ],
        ),
      ),
      if (_loading && _links.isEmpty)
        _loadingBox()
      else if (_links.isEmpty)
        _panel(context, child: _emptyHint(context, '还没有注册链接。'))
      else
        for (final item in _links) _inviteCard(context, item),
    ]);
  }
}

// -----------------------------------------------------------------------------
// Rooms (channels + DMs)
// -----------------------------------------------------------------------------

String _participantsText(dynamic value) {
  if (value is List) {
    return value
        .map((e) {
          if (e is Map) {
            return '${e['displayName'] ?? e['username'] ?? e['name'] ?? ''}';
          }
          return '$e';
        })
        .where((s) => s.trim().isNotEmpty)
        .join('、');
  }
  return '';
}

class _RoomsTab extends StatefulWidget {
  const _RoomsTab({required this.controller});
  final AppController controller;

  @override
  State<_RoomsTab> createState() => _RoomsTabState();
}

class _RoomsTabState extends State<_RoomsTab> {
  List<Map<String, dynamic>> _channels = [];
  List<Map<String, dynamic>> _dms = [];
  bool _loading = true;
  String _error = '';
  String _busyKey = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final results = await Future.wait([
        widget.controller.api.adminChannels(),
        widget.controller.api.adminDms(),
      ]);
      if (!mounted) return;
      setState(() {
        _channels = results[0];
        _dms = results[1];
      });
    } catch (e) {
      if (mounted) setState(() => _error = '加载频道与私信失败：$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _roomName(Map<String, dynamic> room, {required bool dm}) {
    final name = '${room['name'] ?? room['title'] ?? ''}'.trim();
    if (!dm && name.isNotEmpty) return name;
    final participants = _participantsText(room['participants']);
    if (dm && participants.isNotEmpty) return participants;
    if (name.isNotEmpty) return name;
    return '${dm ? '私信' : '频道'} ${room['id'] ?? ''}'.trim();
  }

  void _viewMessages(Map<String, dynamic> room, {required bool dm}) {
    final id = _asInt(room['id']);
    final kind = dm ? 'dm' : '${room['kind'] ?? 'public'}';
    final name = _roomName(room, dm: dm);
    final typeText = dm ? '私信' : _kindLabel(kind);
    showDialog<void>(
      context: context,
      builder: (_) => _RoomMessagesDialog(
        title: '$name · $typeText',
        controller: widget.controller,
        onLoad: () => widget.controller.api.adminRoomMessages(kind, id),
        onDelete: (messageId) =>
            widget.controller.api.deleteAdminMessage(messageId),
      ),
    );
  }

  Future<void> _deleteRoom(
    Map<String, dynamic> room, {
    required bool dm,
  }) async {
    final id = _asInt(room['id']);
    if (id == 0 || _busyKey.isNotEmpty) return;
    final name = _roomName(room, dm: dm);
    final label = dm ? '私信' : '频道';
    final ok = await _confirm(
      context,
      '删除$label',
      '确定删除$label「$name」吗？此操作不可恢复，相关会话与消息可能无法再访问。',
      confirmLabel: '确认删除$label',
      danger: true,
      requireText: name.isEmpty ? '删除' : name,
    );
    if (!ok || !mounted) return;
    final key = '${dm ? 'dm' : 'channel'}:$id';
    setState(() {
      _busyKey = key;
      _error = '';
    });
    try {
      if (dm) {
        await widget.controller.api.deleteAdminDm(id);
      } else {
        await widget.controller.api.deleteAdminChannel(id);
      }
      if (!mounted) return;
      setState(() => _busyKey = '');
      _toast(context, '已删除$label「$name」');
      await _load();
    } catch (e) {
      if (mounted) {
        setState(() {
          _busyKey = '';
          _error = '删除$label失败：$e';
        });
      }
    }
  }

  Widget _roomRow(
    BuildContext context,
    Map<String, dynamic> room, {
    required bool dm,
  }) {
    final c = FlatColors.of(context);
    final id = _asInt(room['id']);
    final name = _roomName(room, dm: dm);
    final kind = dm ? 'dm' : '${room['kind'] ?? 'public'}';
    final private = kind == 'private';
    final key = '${dm ? 'dm' : 'channel'}:$id';
    final busy = _busyKey == key;
    final count = room['memberCount'] ?? room['membersCount'];
    final msgCount = room['messageCount'];
    final participants = _participantsText(room['participants']);
    final meta = dm
        ? (participants.isNotEmpty
              ? '参与者：$participants${msgCount != null ? ' · 消息 $msgCount' : ''}'
              : '私信会话${msgCount != null ? ' · 消息 $msgCount' : ''}')
        : '${private ? '私有频道' : '公开频道'}${count != null ? ' · 成员 $count' : ''}${msgCount != null ? ' · 消息 $msgCount' : ''}';

    final info = Row(
      children: [
        Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: dm ? c.violetSoft : (private ? c.violetSoft : c.accentSoft),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(
            dm
                ? Icons.mail_outline
                : (private ? Icons.lock_outline : Icons.tag),
            size: 18,
            color: dm || private ? c.violet : c.accent,
          ),
        ),
        const SizedBox(width: 11),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: c.textPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  UiBadge(
                    text: dm ? '私信' : (private ? '私有' : '公开'),
                    variant: dm
                        ? UiBadgeVariant.secondary
                        : (private
                              ? UiBadgeVariant.warning
                              : UiBadgeVariant.defaultVariant),
                  ),
                ],
              ),
              const SizedBox(height: 3),
              Text(
                meta,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: c.textMuted,
                  fontSize: 12,
                  height: 1.45,
                ),
              ),
            ],
          ),
        ),
      ],
    );

    final actions = Wrap(
      spacing: 7,
      runSpacing: 7,
      children: [
        UiButton(
          variant: UiButtonVariant.secondary,
          size: UiButtonSize.small,
          icon: Icons.forum_outlined,
          label: '查看消息',
          onPressed: () => _viewMessages(room, dm: dm),
        ),
        UiButton(
          variant: UiButtonVariant.destructive,
          size: UiButtonSize.small,
          label: dm ? '删除私信' : '删除频道',
          loading: busy,
          onPressed: busy ? null : () => _deleteRoom(room, dm: dm),
        ),
      ],
    );

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth >= 760) {
            return Row(
              children: [
                Expanded(flex: 5, child: info),
                const SizedBox(width: 12),
                Expanded(
                  flex: 3,
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: actions,
                  ),
                ),
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              info,
              const SizedBox(height: 9),
              Padding(padding: const EdgeInsets.only(left: 49), child: actions),
            ],
          );
        },
      ),
    );
  }

  Widget _roomPanel(
    BuildContext context,
    String title,
    List<Map<String, dynamic>> items, {
    required bool dm,
  }) {
    final c = FlatColors.of(context);
    return _panel(
      context,
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 0),
            child: _panelTitle(
              context,
              title,
              trailing: Text(
                '${items.length} 个',
                style: TextStyle(color: c.textMuted, fontSize: 12),
              ),
            ),
          ),
          if (items.isEmpty)
            _emptyHint(context, dm ? '暂无私信会话。' : '暂无频道。')
          else
            for (var i = 0; i < items.length; i++) ...[
              if (i > 0) _divider(context),
              _roomRow(context, items[i], dm: dm),
            ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return _adminBody(context, [
      _pageHeader(
        context,
        '频道与私信',
        '浏览站内群组频道与私信会话，查看完整消息或删除会话。',
        actions: [
          UiButton(
            variant: UiButtonVariant.secondary,
            size: UiButtonSize.small,
            icon: Icons.refresh,
            label: _loading ? '刷新中…' : '刷新',
            loading: _loading,
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
      _banners('', _error),
      if (_loading && _channels.isEmpty && _dms.isEmpty)
        _loadingBox()
      else ...[
        _roomPanel(context, '频道', _channels, dm: false),
        _roomPanel(context, '私信', _dms, dm: true),
      ],
    ]);
  }
}

class _RoomMessagesDialog extends StatefulWidget {
  const _RoomMessagesDialog({
    required this.title,
    required this.controller,
    required this.onLoad,
    required this.onDelete,
  });

  final String title;
  final AppController controller;
  final Future<List<Map<String, dynamic>>> Function() onLoad;
  final Future<void> Function(int messageId) onDelete;

  @override
  State<_RoomMessagesDialog> createState() => _RoomMessagesDialogState();
}

class _RoomMessagesDialogState extends State<_RoomMessagesDialog> {
  List<Map<String, dynamic>> _items = [];
  bool _loading = true;
  String _error = '';
  int _deletingId = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final list = await widget.onLoad();
      if (mounted) setState(() => _items = list.reversed.toList());
    } catch (e) {
      if (mounted) setState(() => _error = '加载消息失败：$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _deleteMessage(Map<String, dynamic> message) async {
    final id = _asInt(message['id']);
    if (id == 0 || _deletingId != 0) return;
    final ok = await _confirm(
      context,
      '删除消息',
      '确定删除这条消息吗？此操作不可恢复。',
      confirmLabel: '确认删除消息',
      danger: true,
    );
    if (!ok || !mounted) return;
    setState(() => _deletingId = id);
    try {
      await widget.onDelete(id);
      if (!mounted) return;
      setState(() => _deletingId = 0);
      _toast(context, '消息已删除');
      await _load();
    } catch (e) {
      if (mounted) {
        setState(() {
          _deletingId = 0;
          _error = '删除消息失败：$e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return AlertDialog(
      scrollable: true,
      titlePadding: const EdgeInsets.fromLTRB(20, 18, 20, 0),
      contentPadding: const EdgeInsets.fromLTRB(20, 12, 20, 6),
      actionsPadding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
      title: Row(
        children: [
          Expanded(
            child: Text(
              widget.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: c.textPrimary,
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          UiBadge(text: '${_items.length} 条'),
        ],
      ),
      content: SizedBox(
        width: 680,
        height: 480,
        child: _loading
            ? _loadingBox()
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_error.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: UiErrorText(_error),
                    ),
                  Expanded(
                    child: _items.isEmpty
                        ? _emptyHint(context, '暂无消息。')
                        : ListView.separated(
                            itemCount: _items.length,
                            separatorBuilder: (_, __) => _divider(context),
                            itemBuilder: (context, i) {
                              final m = _items[i];
                              final id = _asInt(m['id']);
                              final sender = _mapOf(m['sender']);
                              final att = _mapOf(m['attachment']);
                              final senderName =
                                  '${sender['displayName'] ?? sender['username'] ?? '未知用户'}';
                              final content = '${m['content'] ?? ''}';
                              final attName =
                                  '${att['name'] ?? m['attachmentName'] ?? ''}';
                              final deleting = _deletingId == id;
                              return Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 10,
                                ),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    UiAvatar.size(
                                      senderName,
                                      src: _resolveUrl(
                                        widget.controller,
                                        '${sender['avatarUrl'] ?? ''}',
                                      ),
                                      size: 30,
                                      radius: 8,
                                    ),
                                    const SizedBox(width: 9),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Wrap(
                                            spacing: 8,
                                            runSpacing: 2,
                                            crossAxisAlignment:
                                                WrapCrossAlignment.center,
                                            children: [
                                              Text(
                                                senderName,
                                                style: TextStyle(
                                                  color: c.textPrimary,
                                                  fontSize: 12.5,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                              Text(
                                                _shortTime(m['createdAt']),
                                                style: TextStyle(
                                                  color: c.textMuted,
                                                  fontSize: 11.5,
                                                ),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 4),
                                          if (content.isNotEmpty)
                                            Text(
                                              content,
                                              style: TextStyle(
                                                color: c.textPrimary,
                                                fontSize: 13,
                                                height: 1.55,
                                              ),
                                            ),
                                          if (attName.isNotEmpty) ...[
                                            const SizedBox(height: 4),
                                            Row(
                                              children: [
                                                Icon(
                                                  Icons.attach_file,
                                                  size: 13,
                                                  color: c.textMuted,
                                                ),
                                                const SizedBox(width: 4),
                                                Expanded(
                                                  child: Text(
                                                    '[附件] $attName',
                                                    style: TextStyle(
                                                      color: c.textSecondary,
                                                      fontSize: 12,
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ],
                                          if (content.isEmpty &&
                                              attName.isEmpty)
                                            Text(
                                              '（空消息）',
                                              style: TextStyle(
                                                color: c.textMuted,
                                                fontSize: 12,
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    UiButton(
                                      variant: UiButtonVariant.destructive,
                                      size: UiButtonSize.iconSmall,
                                      icon: Icons.delete_outline,
                                      label: '',
                                      tooltip: '删除消息',
                                      loading: deleting,
                                      onPressed: deleting
                                          ? null
                                          : () => _deleteMessage(m),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                  ),
                ],
              ),
      ),
      actions: [
        UiButton(
          variant: UiButtonVariant.secondary,
          size: UiButtonSize.small,
          label: '关闭',
          onPressed: () => Navigator.pop(context),
        ),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// Messages
// -----------------------------------------------------------------------------

String _kindLabel(String kind) {
  switch (kind) {
    case 'public':
      return '公开频道';
    case 'private':
      return '私有频道';
    case 'dm':
      return '私信';
    default:
      return kind.isEmpty ? '未知类型' : kind;
  }
}

class _MessagesTab extends StatefulWidget {
  const _MessagesTab({required this.controller});
  final AppController controller;

  @override
  State<_MessagesTab> createState() => _MessagesTabState();
}

class _MessagesTabState extends State<_MessagesTab> {
  final _keyword = TextEditingController();
  String _kind = 'all';
  List<Map<String, dynamic>> _results = [];
  bool _loading = false;
  bool _searched = false;
  int _deletingId = 0;
  String _info = '';
  String _error = '';

  @override
  void dispose() {
    _keyword.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _searched = true;
      _info = '';
      _error = '';
    });
    try {
      final list = await widget.controller.api.adminMessagesSearch(
        keyword: _keyword.text.trim(),
        kind: _kind == 'all' ? null : _kind,
      );
      if (mounted) setState(() => _results = list);
    } catch (e) {
      if (mounted) setState(() => _error = '搜索消息失败：$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _deleteMessage(Map<String, dynamic> message) async {
    final id = _asInt(message['id']);
    if (id == 0 || _deletingId != 0) return;
    final ok = await _confirm(
      context,
      '删除消息',
      '确定删除这条消息吗？此操作不可恢复。',
      confirmLabel: '确认删除消息',
      danger: true,
    );
    if (!ok || !mounted) return;
    setState(() {
      _deletingId = id;
      _info = '';
      _error = '';
    });
    try {
      await widget.controller.api.deleteAdminMessage(id);
      if (!mounted) return;
      setState(() {
        _deletingId = 0;
        _results.removeWhere((item) => _asInt(item['id']) == id);
        _info = '消息已删除';
      });
      _toast(context, '消息已删除');
    } catch (e) {
      if (mounted) {
        setState(() {
          _deletingId = 0;
          _error = '删除消息失败：$e';
        });
      }
    }
  }

  Widget _searchPanel(BuildContext context) {
    final c = FlatColors.of(context);
    final keywordField = _fieldBlock(
      context,
      '关键词',
      _tf(
        context,
        _keyword,
        '关键词（留空查全部）',
        enabled: !_loading,
        prefix: Icon(Icons.search, size: 17, color: c.textMuted),
        onSubmitted: (_) => _search(),
      ),
    );
    final kindField = _fieldBlock(
      context,
      '类型',
      ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 40),
        child: DropdownButtonFormField<String>(
          initialValue: _kind,
          isExpanded: true,
          style: TextStyle(fontSize: 13.5, color: c.textPrimary),
          dropdownColor: c.bgElevated,
          icon: Icon(Icons.expand_more, size: 18, color: c.textMuted),
          decoration: _dec(c, '全部'),
          items: const [
            DropdownMenuItem(value: 'all', child: Text('全部')),
            DropdownMenuItem(value: 'public', child: Text('公开')),
            DropdownMenuItem(value: 'private', child: Text('私有')),
            DropdownMenuItem(value: 'dm', child: Text('私信')),
          ],
          onChanged: _loading
              ? null
              : (v) => setState(() => _kind = v ?? 'all'),
        ),
      ),
    );
    final button = UiButton(
      icon: Icons.search,
      label: _loading ? '搜索中…' : '搜索',
      loading: _loading,
      onPressed: _loading ? null : _search,
    );
    return _panel(
      context,
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth >= 640) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(child: keywordField),
                const SizedBox(width: 10),
                SizedBox(width: 140, child: kindField),
                const SizedBox(width: 10),
                button,
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              keywordField,
              const SizedBox(height: 12),
              kindField,
              const SizedBox(height: 12),
              button,
            ],
          );
        },
      ),
    );
  }

  Widget _messageCard(BuildContext context, Map<String, dynamic> m) {
    final c = FlatColors.of(context);
    final id = _asInt(m['id']);
    final room = _mapOf(m['room']);
    final sender = _mapOf(m['sender']);
    final att = _mapOf(m['attachment']);
    final roomName = '${room['name'] ?? m['roomName'] ?? '未知会话'}';
    final roomKind = '${room['kind'] ?? m['roomKind'] ?? ''}';
    final senderName =
        '${sender['displayName'] ?? sender['username'] ?? m['senderName'] ?? '未知用户'}';
    final attachmentName = '${att['name'] ?? m['attachmentName'] ?? ''}'.trim();
    final content = '${m['content'] ?? ''}';
    final deleting = _deletingId == id;
    return _panel(
      context,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 5,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              UiBadge(
                text:
                    '$roomName${roomKind.isEmpty ? '' : ' · ${_kindLabel(roomKind)}'}',
                variant: UiBadgeVariant.secondary,
              ),
              Text(
                senderName,
                style: TextStyle(
                  color: c.textPrimary,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                _shortTime(m['createdAt']),
                style: TextStyle(color: c.textMuted, fontSize: 12),
              ),
            ],
          ),
          const SizedBox(height: 9),
          Text(
            content.isEmpty
                ? (attachmentName.isEmpty ? '（空消息）' : '[附件] $attachmentName')
                : content,
            style: TextStyle(
              color: content.isEmpty ? c.textMuted : c.textPrimary,
              fontSize: 13.5,
              height: 1.6,
            ),
          ),
          if (attachmentName.isNotEmpty && content.isNotEmpty) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                Icon(Icons.attach_file, size: 14, color: c.textMuted),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    '附件：$attachmentName',
                    style: TextStyle(color: c.textSecondary, fontSize: 12.5),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerRight,
            child: UiButton(
              variant: UiButtonVariant.destructive,
              size: UiButtonSize.small,
              icon: Icons.delete_outline,
              label: '删除消息',
              loading: deleting,
              onPressed: deleting ? null : () => _deleteMessage(m),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return _adminBody(context, [
      _pageHeader(
        context,
        '消息管理',
        '按关键词与类型检索全站消息，必要时删除违规内容。',
        actions: [
          UiButton(
            variant: UiButtonVariant.secondary,
            size: UiButtonSize.small,
            icon: Icons.refresh,
            label: _loading ? '搜索中…' : '重新搜索',
            loading: _loading,
            onPressed: _loading ? null : _search,
          ),
        ],
      ),
      _banners(_info, _error),
      _searchPanel(context),
      if (_loading)
        _loadingBox()
      else if (!_searched)
        _panel(context, child: _emptyHint(context, '输入关键词或选择类型后点击“搜索”。'))
      else if (_results.isEmpty)
        _panel(context, child: _emptyHint(context, '未找到匹配的消息。'))
      else ...[
        Padding(
          padding: const EdgeInsets.fromLTRB(2, 2, 2, 10),
          child: Text(
            '共找到 ${_results.length} 条消息',
            style: TextStyle(
              color: FlatColors.of(context).textMuted,
              fontSize: 12.5,
            ),
          ),
        ),
        for (final m in _results) _messageCard(context, m),
      ],
    ]);
  }
}

// -----------------------------------------------------------------------------
// Site settings
// -----------------------------------------------------------------------------

Widget _switchBlock(
  BuildContext context, {
  required String title,
  required String description,
  required bool value,
  required ValueChanged<bool>? onChanged,
}) {
  final c = FlatColors.of(context);
  return Row(
    crossAxisAlignment: CrossAxisAlignment.center,
    children: [
      UiSwitch(value: value, onChanged: onChanged, semanticLabel: title),
      const SizedBox(width: 12),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: TextStyle(
                color: c.textPrimary,
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              description,
              style: TextStyle(color: c.textMuted, fontSize: 12, height: 1.5),
            ),
          ],
        ),
      ),
    ],
  );
}

Widget _fieldGrid(BuildContext context, List<Widget> children) {
  const gap = 12.0;
  return LayoutBuilder(
    builder: (context, constraints) {
      final cols = constraints.maxWidth >= 480 ? 2 : 1;
      final width = (constraints.maxWidth - gap * (cols - 1)) / cols;
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [
          for (final child in children) SizedBox(width: width, child: child),
        ],
      );
    },
  );
}

class _SiteSettingsTab extends StatefulWidget {
  const _SiteSettingsTab({super.key, required this.controller});
  final AppController controller;

  @override
  State<_SiteSettingsTab> createState() => _SiteSettingsTabState();
}

class _SiteSettingsTabState extends State<_SiteSettingsTab> {
  final _name = TextEditingController();
  final _icon = TextEditingController();
  final _maxMessageLength = TextEditingController();
  final _messageRetentionDays = TextEditingController();
  final _softDeleteRetentionDays = TextEditingController();
  final _gcBatchSize = TextEditingController();
  final _gcMaxBatchesPerRun = TextEditingController();
  final _allowedFileTypes = TextEditingController();
  final _maxUploadMb = TextEditingController();
  final _ntfyAllowedHosts = TextEditingController();
  final _clientDeepLinkBase = TextEditingController();

  bool _allowReg = false;
  bool _allowLocalPush = false;
  bool _loading = true;
  bool _loaded = false;
  bool _saving = false;
  bool _iconUploading = false;
  String _info = '';
  String _error = '';

  int _usersCount = 0;
  int _publicGroups = 0;
  int _privateGroups = 0;
  int _dmsCount = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _name.dispose();
    _icon.dispose();
    _maxMessageLength.dispose();
    _messageRetentionDays.dispose();
    _softDeleteRetentionDays.dispose();
    _gcBatchSize.dispose();
    _gcMaxBatchesPerRun.dispose();
    _allowedFileTypes.dispose();
    _maxUploadMb.dispose();
    _ntfyAllowedHosts.dispose();
    _clientDeepLinkBase.dispose();
    super.dispose();
  }

  void _applySite(Map<String, dynamic> site) {
    _name.text = '${site['siteName'] ?? widget.controller.site.siteName ?? ''}';
    _icon.text = '${site['siteIconUrl'] ?? ''}';
    _allowReg = site['allowPublicRegister'] == true;
    _maxMessageLength.text = '${site['maxMessageLength'] ?? 4000}';
    _messageRetentionDays.text = '${site['messageRetentionDays'] ?? 7}';
    _softDeleteRetentionDays.text = '${site['softDeleteRetentionDays'] ?? 60}';
    _gcBatchSize.text = '${site['gcBatchSize'] ?? 500}';
    _gcMaxBatchesPerRun.text = '${site['gcMaxBatchesPerRun'] ?? 20}';
    _allowedFileTypes.text =
        '${site['allowedFileTypes'] ?? 'image/,video/,application/pdf,text/'}';
    _maxUploadMb.text = '${site['maxUploadMb'] ?? 20}';
    _ntfyAllowedHosts.text = '${site['ntfyAllowedHosts'] ?? 'ntfy.sh'}';
    _allowLocalPush = site['allowLocalPush'] == true;
    _clientDeepLinkBase.text = '${site['clientDeepLinkBase'] ?? ''}';
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final api = widget.controller.api;
      final results = await Future.wait<Map<String, dynamic>>([
        api.adminOverview(),
        api.adminGetSiteSettings(),
      ]);
      if (!mounted) return;
      final overview = results[0];
      final settings = results[1];
      final site = settings.isEmpty ? _mapOf(overview['site']) : settings;
      final users = _listOf(overview['users']);
      final channels = _listOf(overview['channels']);
      final dms = _listOf(overview['dms']);
      setState(() {
        _usersCount = users.length;
        _publicGroups = channels
            .where((ch) => '${ch['kind'] ?? 'public'}' == 'public')
            .length;
        _privateGroups = channels
            .where((ch) => '${ch['kind'] ?? ''}' == 'private')
            .length;
        _dmsCount = dms.length;
        _applySite(site);
        _loaded = true;
      });
    } catch (e) {
      if (mounted) setState(() => _error = '加载站点设置失败：$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _reset() async {
    if (_saving || _iconUploading) return;
    setState(() {
      _info = '';
      _error = '';
    });
    await _load();
    if (mounted && _error.isEmpty && _loaded) {
      setState(() => _info = '已重置为当前已保存值');
    }
  }

  Future<void> _uploadIcon() async {
    if (_iconUploading || _saving) return;
    final picked = await FilePicker.platform.pickFiles(type: FileType.image);
    final file = picked?.files.single;
    final path = file?.path;
    if (file == null || path == null || path.isEmpty) return;
    setState(() {
      _iconUploading = true;
      _info = '';
      _error = '';
    });
    try {
      final att = await widget.controller.uploadAttachment(
        path,
        file.name,
        purpose: 'attachment',
      );
      if (!mounted) return;
      if (att == null) {
        setState(() {
          _iconUploading = false;
          _error = '图标上传失败，请重试';
        });
        return;
      }
      final url = att.url.trim().isNotEmpty
          ? att.url.trim()
          : '/files/${Uri.encodeComponent(att.key)}';
      setState(() {
        _icon.text = url;
        _iconUploading = false;
        _info = '图标已上传，保存设置后生效';
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _iconUploading = false;
          _error = '图标上传失败：$e';
        });
      }
    }
  }

  void saveFromBottomBar() {
    if (mounted) {
      unawaited(_save());
    }
  }

  Future<void> _save() async {
    if (_saving || _iconUploading) return;
    String? validationError;
    final siteName = _name.text.trim();
    if (siteName.isEmpty) validationError = '请填写站点名称';
    final allowedTypes = _allowedFileTypes.text.trim();
    if (allowedTypes.isEmpty) validationError ??= '请填写允许的文件类型';
    final ntfyHosts = _ntfyAllowedHosts.text.trim();
    if (ntfyHosts.isEmpty) validationError ??= '请填写允许的 ntfy 推送主机名';

    int? parse(TextEditingController ctrl, String label, int min, int max) {
      final value = int.tryParse(ctrl.text.trim());
      if (value == null || value < min || value > max) {
        validationError ??= '$label需为 $min-$max 的整数';
        return null;
      }
      return value;
    }

    final maxLen = parse(_maxMessageLength, '单条消息最大长度', 1, 10000);
    final retention = parse(_messageRetentionDays, '消息保留天数', 1, 3650);
    final softDelete = parse(_softDeleteRetentionDays, '软删除保留天数', 1, 3650);
    final gcBatch = parse(_gcBatchSize, 'GC 每批条数', 10, 1000);
    final gcMaxBatches = parse(_gcMaxBatchesPerRun, 'GC 每轮最多批次数', 1, 100);
    final maxUpload = parse(_maxUploadMb, '单文件大小上限 MB', 1, 100);
    if (validationError != null) {
      setState(() {
        _info = '';
        _error = validationError!;
      });
      return;
    }

    setState(() {
      _saving = true;
      _info = '';
      _error = '';
    });
    try {
      final result = await widget.controller.api.adminUpdateSiteSettings(
        siteName: siteName,
        siteIconUrl: _icon.text.trim(),
        allowPublicRegister: _allowReg,
        maxMessageLength: maxLen,
        messageRetentionDays: retention,
        softDeleteRetentionDays: softDelete,
        gcBatchSize: gcBatch,
        gcMaxBatchesPerRun: gcMaxBatches,
        allowedFileTypes: allowedTypes,
        maxUploadMb: maxUpload,
        ntfyAllowedHosts: ntfyHosts,
        allowLocalPush: _allowLocalPush,
        clientDeepLinkBase: _clientDeepLinkBase.text.trim(),
      );
      if (!mounted) return;
      setState(() {
        if (result.isNotEmpty) _applySite(result);
        _saving = false;
        _info = '系统设置已保存';
      });
      _toast(context, '系统设置已保存');
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = '保存系统设置失败：$e';
        });
      }
    }
  }

  Widget _sitePreview(BuildContext context) {
    final c = FlatColors.of(context);
    final iconRaw = _icon.text.trim();
    final resolved = shellSiteIconUrl(widget.controller, iconRaw);
    final name = _name.text.trim();
    final rawSiteName = widget.controller.site.siteName.trim();
    final fallbackName = rawSiteName.isEmpty ? 'BilinChat' : rawSiteName;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.bgSurface2,
        border: Border.all(color: c.borderSubtle),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: c.accentSoft,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.avatarRing),
            ),
            clipBehavior: Clip.antiAlias,
            alignment: Alignment.center,
            child: ShellBrandMark(
              iconUrl: resolved,
              fallbackName: name.isEmpty ? fallbackName : name,
              size: 44,
              radius: 12,
            ),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name.isEmpty ? fallbackName : name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: c.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  iconRaw.isEmpty ? '未设置图标 URL（使用默认 Logo）' : iconRaw,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: c.textMuted, fontSize: 12),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final busy = _saving || _iconUploading;
    final sitePanel = _panel(
      context,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _panelTitle(context, '站点与注册'),
          _fieldBlock(
            context,
            '站点名称',
            _tf(
              context,
              _name,
              '例如：BilinChat',
              enabled: !busy,
              onChanged: (_) => setState(() {}),
            ),
          ),
          const SizedBox(height: 12),
          _fieldBlock(
            context,
            '站点图标 URL',
            _tf(
              context,
              _icon,
              '/files/... 或 https://...',
              enabled: !busy,
              onChanged: (_) => setState(() {}),
            ),
          ),
          const SizedBox(height: 12),
          _sitePreview(context),
          const SizedBox(height: 10),
          Wrap(
            spacing: 9,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              UiButton(
                variant: UiButtonVariant.secondary,
                size: UiButtonSize.small,
                icon: Icons.upload_outlined,
                label: _iconUploading ? '上传中…' : '上传图标',
                loading: _iconUploading,
                onPressed: (busy) ? null : _uploadIcon,
              ),
              Text(
                '图标上传后需点击“保存设置”才会应用到全站。',
                style: TextStyle(color: c.textMuted, fontSize: 12, height: 1.5),
              ),
            ],
          ),
          const SizedBox(height: 14),
          _switchBlock(
            context,
            title: '允许公开注册',
            description: '开启后登录页显示“注册账号”，任何人均可注册；关闭后登录页不显示注册入口，仅管理员生成的邀请链接可注册（首次部署无用户时除外：第一个注册用户将自动成为管理员）。',
            value: _allowReg,
            onChanged: busy ? null : (v) => setState(() => _allowReg = v),
          ),
        ],
      ),
    );

    final messagePanel = _panel(
      context,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _panelTitle(context, '消息与清理'),
          _fieldGrid(context, [
            _fieldBlock(
              context,
              '单条消息最大长度',
              _tf(
                context,
                _maxMessageLength,
                '1-10000',
                enabled: !busy,
                keyboardType: TextInputType.number,
              ),
            ),
            _fieldBlock(
              context,
              '消息保留天数',
              _tf(
                context,
                _messageRetentionDays,
                '1-3650',
                enabled: !busy,
                keyboardType: TextInputType.number,
              ),
            ),
            _fieldBlock(
              context,
              '软删除保留天数',
              _tf(
                context,
                _softDeleteRetentionDays,
                '1-3650',
                enabled: !busy,
                keyboardType: TextInputType.number,
              ),
            ),
          ]),
          const SizedBox(height: 12),
          Text(
            '高级维护参数，通常无需修改。',
            style: TextStyle(color: c.textMuted, fontSize: 12, height: 1.5),
          ),
          const SizedBox(height: 8),
          _fieldGrid(context, [
            _fieldBlock(
              context,
              'GC 每批条数',
              _tf(
                context,
                _gcBatchSize,
                '10-1000',
                enabled: !busy,
                keyboardType: TextInputType.number,
              ),
            ),
            _fieldBlock(
              context,
              'GC 每轮最多批次数',
              _tf(
                context,
                _gcMaxBatchesPerRun,
                '1-100',
                enabled: !busy,
                keyboardType: TextInputType.number,
              ),
            ),
          ]),
        ],
      ),
    );

    final uploadPanel = _panel(
      context,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _panelTitle(context, '上传与文件'),
          _fieldBlock(
            context,
            '单文件大小上限（MB）',
            _tf(
              context,
              _maxUploadMb,
              '1-100',
              enabled: !busy,
              keyboardType: TextInputType.number,
            ),
          ),
          const SizedBox(height: 12),
          _fieldBlock(
            context,
            '允许的文件类型',
            _tf(
              context,
              _allowedFileTypes,
              'image/,video/,audio/,application/pdf,text/',
              enabled: !busy,
              keyboardType: TextInputType.multiline,
              maxLines: 4,
            ),
          ),
          const SizedBox(height: 7),
          Text(
            '逗号分隔的 MIME 类型或前缀，如 image/,video/,application/（允许所有 application/*）,application/pdf,text/。',
            style: TextStyle(color: c.textMuted, fontSize: 12, height: 1.5),
          ),
        ],
      ),
    );

    final pushPanel = _panel(
      context,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _panelTitle(context, '推送服务'),
          _fieldBlock(
            context,
            '允许的 ntfy 推送主机名',
            _tf(
              context,
              _ntfyAllowedHosts,
              'ntfy.sh',
              enabled: !busy,
              keyboardType: TextInputType.multiline,
              maxLines: 3,
            ),
            hint: '允许的 ntfy 推送主机名，逗号分隔。',
          ),
          const SizedBox(height: 12),
          _switchBlock(
            context,
            title: '允许本机调试推送地址',
            description: 'localhost / 127.0.0.1，仅开发调试使用。',
            value: _allowLocalPush,
            onChanged: busy ? null : (v) => setState(() => _allowLocalPush = v),
          ),
          const SizedBox(height: 12),
          _fieldBlock(
            context,
            '客户端通知跳转基础地址（选填）',
            _tf(
              context,
              _clientDeepLinkBase,
              '例如：https://chat.example.com',
              enabled: !busy,
              keyboardType: TextInputType.url,
            ),
            hint: '选填，客户端通知点击跳转的基础地址。',
          ),
        ],
      ),
    );

    return _adminBody(context, [
      _pageHeader(
        context,
        '系统设置',
        '管理站点配置、消息与清理、上传限制和推送服务。',
        actions: [
          UiButton(
            variant: UiButtonVariant.secondary,
            size: UiButtonSize.small,
            icon: Icons.refresh,
            label: _loading ? '加载中…' : '刷新概况',
            loading: _loading,
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
      _banners(_info, _error),
      if (_loading && !_loaded)
        _loadingBox()
      else ...[
        _metrics(context, [
          _MetricData('站内用户', '$_usersCount', 0),
          _MetricData('公开群组', '$_publicGroups', 1),
          _MetricData('私有群组', '$_privateGroups', 2),
          _MetricData('私信会话', '$_dmsCount', 3),
        ]),
        LayoutBuilder(
          builder: (context, constraints) {
            final twoCols = constraints.maxWidth >= 1040;
            final width = twoCols
                ? (constraints.maxWidth - 14) / 2
                : constraints.maxWidth;
            return Wrap(
              spacing: 14,
              runSpacing: 0,
              children: [
                SizedBox(width: width, child: sitePanel),
                SizedBox(width: width, child: messagePanel),
                SizedBox(width: width, child: uploadPanel),
                SizedBox(width: width, child: pushPanel),
              ],
            );
          },
        ),
        _panel(
          context,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _panelTitle(context, '保存设置'),
              Text(
                '以上系统设置将一并保存。图标上传后点击“保存设置”才会应用到全站。',
                style: TextStyle(
                  color: c.textMuted,
                  fontSize: 12.5,
                  height: 1.55,
                ),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 9,
                runSpacing: 9,
                children: [
                  UiButton(
                    icon: Icons.save_outlined,
                    label: _saving ? '保存中…' : '保存设置',
                    loading: _saving,
                    onPressed: busy ? null : _save,
                  ),
                  UiButton(
                    variant: UiButtonVariant.secondary,
                    icon: Icons.restore,
                    label: '重置为当前已保存值',
                    onPressed: busy ? null : _reset,
                  ),
                ],
              ),
            ],
          ),
        ),
        _panel(
          context,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _panelTitle(context, '后台入口说明'),
              Wrap(
                spacing: 16,
                runSpacing: 12,
                children: [
                  _noteItem(
                    context,
                    '用户管理',
                    '负责账号生命周期，包括创建、禁用、角色调整、删号、密码重置与注册链接。',
                  ),
                  _noteItem(context, '消息查看', '负责全站消息检索，以及打开任意群组和私信的完整对话。'),
                  _noteItem(context, '系统设置', '负责站点外观、注册策略、消息与清理、上传限制和推送服务配置。'),
                ],
              ),
            ],
          ),
        ),
      ],
    ]);
  }

  Widget _noteItem(BuildContext context, String title, String desc) {
    final c = FlatColors.of(context);
    return SizedBox(
      width: 280,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              color: c.textPrimary,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            desc,
            style: TextStyle(color: c.textMuted, fontSize: 12, height: 1.55),
          ),
        ],
      ),
    );
  }
}
