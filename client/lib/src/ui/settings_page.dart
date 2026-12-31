import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/cache_store.dart';
import '../core/models.dart';
import '../platform/platform_bridge.dart';
import '../state/app_controller.dart';
import 'common_widgets.dart';
import 'server_setup_page.dart';
import 'theme.dart';

enum _CacheTimeRange { all, day1, day7, day30, custom }

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, required this.controller, this.onOpenAdmin});

  final AppController controller;
  final VoidCallback? onOpenAdmin;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final TextEditingController _nameController;
  final _curPassController = TextEditingController();
  final _newPassController = TextEditingController();
  final _confirmPassController = TextEditingController();

  bool _obscureCur = true;
  bool _obscureNew = true;
  bool _obscureConfirm = true;
  bool _profileBusy = false;
  bool _avatarBusy = false;
  bool _passwordBusy = false;
  bool _pushBusy = false;
  bool _updateChecking = false;
  bool _logoutBusy = false;
  bool _bgEnabled = false;
  bool _bgBusy = false;
  bool _serviceRunning = false;
  bool? _ignoringBattery;
  String _manufacturer = '';

  String _profileInfo = '';
  String _profileError = '';
  String _passwordInfo = '';
  String _passwordError = '';
  String _pushInfo = '';
  String _pushError = '';

  // 本地缓存与聊天记录
  bool _cacheStatsLoading = true;
  CacheUsageStats _cacheStats = const CacheUsageStats();
  List<CachedRoomInfo> _cachedRooms = const <CachedRoomInfo>[];
  _CacheTimeRange _cacheRange = _CacheTimeRange.all;
  DateTime? _cacheCustomDate;
  bool _cacheClearMessages = true;
  bool _cacheClearFiles = true; // explicit manual downloads
  bool _cacheClearAutoImages = true;
  bool _cacheClearAutoAudio = true;
  bool _cacheClearOther = true;
  Set<String> _cacheSelectedRooms = <String>{};
  bool _cacheClearing = false;
  String _cacheInfo = '';
  String _cacheError = '';

  bool get _isDesktop => Platform.isWindows || Platform.isLinux;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(
      text: widget.controller.session?.displayName ?? '',
    );
    if (Platform.isAndroid) _loadAndroidStatus();
    _loadCacheOverview(initial: true);
  }

  Future<void> _loadAndroidStatus() async {
    final prefs = await SharedPreferences.getInstance();
    final results = await Future.wait([
      PlatformBridge.instance.isBackgroundServiceRunning(),
      PlatformBridge.instance.isIgnoringBatteryOptimizations(),
      PlatformBridge.instance.deviceManufacturer(),
    ]);
    if (!mounted) return;
    final running = results[0] as bool;
    setState(() {
      _bgEnabled =
          (prefs.getBool('bilinchat.bgtaskEnabled') ?? false) || running;
      _serviceRunning = running;
      _ignoringBattery = results[1] as bool;
      _manufacturer = results[2] as String;
    });
  }

  @override
  void dispose() {
    _nameController.dispose();
    _curPassController.dispose();
    _newPassController.dispose();
    _confirmPassController.dispose();
    super.dispose();
  }

  void _snack(String text, {SnackBarAction? action}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text), action: action));
  }

  String get _siteName {
    final raw = widget.controller.site.siteName.trim();
    return raw.isEmpty ? 'BilinChat' : raw;
  }

  Future<void> _showUpdateDialog(
    String latest,
    String currentVersion,
    String releaseUrl,
  ) async {
    var busy = false;
    String? error;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setLocal) {
          Future<void> openDownload() async {
            if (busy) return;
            if (releaseUrl.isEmpty) {
              setLocal(() => error = '未获取到下载链接，请稍后重试检查更新。');
              return;
            }
            setLocal(() {
              busy = true;
              error = null;
            });
            var ok = false;
            try {
              ok = await launchUrl(
                Uri.parse(releaseUrl),
                mode: LaunchMode.externalApplication,
              );
            } catch (_) {
              ok = false;
            }
            if (!ok) {
              setLocal(() {
                busy = false;
                error = '打开下载页失败，请检查系统浏览器后重试，或复制下载链接手动打开。';
              });
            } else {
              setLocal(() {
                busy = false;
                error = null;
              });
            }
          }

          Future<void> copyLink() async {
            try {
              await Clipboard.setData(ClipboardData(text: releaseUrl));
              if (!dialogContext.mounted) return;
              setLocal(() => error = '下载链接已复制到剪贴板。');
            } catch (_) {
              if (!dialogContext.mounted) return;
              setLocal(() => error = '复制失败，请手动复制：$releaseUrl');
            }
          }

          return AlertDialog(
            scrollable: true,
            title: Text('发现新版本 v$latest'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('当前版本 v$currentVersion，最新版本 v$latest。'),
                if (releaseUrl.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  SelectableText(
                    releaseUrl,
                    style: const TextStyle(fontSize: 12),
                  ),
                ],
                if (error != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    error!,
                    style: TextStyle(
                      color: FlatColors.of(dialogContext).danger,
                      fontSize: 13,
                    ),
                  ),
                ],
              ],
            ),
            actions: [
              TextButton(
                onPressed: busy
                    ? null
                    : () => Navigator.of(dialogContext).pop(),
                child: const Text('稍后再说'),
              ),
              if (releaseUrl.isNotEmpty)
                TextButton(
                  onPressed: busy ? null : copyLink,
                  child: const Text('复制链接'),
                ),
              FilledButton(
                onPressed: busy ? null : openDownload,
                child: Text(
                  busy
                      ? '正在打开…'
                      : (error != null && releaseUrl.isNotEmpty
                            ? '重试'
                            : '前往下载'),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  List<int>? _parseSemver(String version) {
    final match = RegExp(r'^(\d+)\.(\d+)\.(\d+)').firstMatch(version.trim());
    if (match == null) return null;
    return [
      int.parse(match.group(1)!),
      int.parse(match.group(2)!),
      int.parse(match.group(3)!),
    ];
  }

  bool _isNewerVersion(String latest, String current) {
    final l = _parseSemver(latest);
    final c = _parseSemver(current);
    if (l == null || c == null) return latest.trim() != current.trim();
    for (var i = 0; i < 3; i++) {
      if (l[i] != c[i]) return l[i] > c[i];
    }
    return false;
  }

  Future<void> _checkForUpdate() async {
    if (_updateChecking) return;
    setState(() => _updateChecking = true);
    try {
      final info = await PackageInfo.fromPlatform();
      final response = await http
          .get(
            Uri.parse(
              'https://api.github.com/repos/YYLXYTH/BilinChat/releases/latest',
            ),
            headers: {
              'User-Agent': 'BilinChat/${info.version}',
              'Accept': 'application/vnd.github+json',
            },
          )
          .timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) {
        throw Exception('HTTP ${response.statusCode}');
      }
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      final rawTag = (data['tag_name'] ?? '').toString().trim();
      final latest = rawTag.replaceFirst(RegExp(r'^[vV]'), '');
      final releaseUrl = (data['html_url'] ?? '').toString().trim();
      if (latest.isEmpty) throw Exception('Missing tag_name');
      if (!_isNewerVersion(latest, info.version)) {
        _snack('已是最新版本');
        return;
      }
      if (!mounted) return;
      await _showUpdateDialog(latest, info.version, releaseUrl);
    } catch (_) {
      _snack(
        '检查更新失败，请检查网络连接后重试',
        action: SnackBarAction(label: '重试', onPressed: _checkForUpdate),
      );
    } finally {
      if (mounted) setState(() => _updateChecking = false);
    }
  }

  Future<void> _setAutoStart(bool value) async {
    try {
      await widget.controller.setAutoStart(value);
      if (mounted) setState(() {});
    } catch (e) {
      _snack('设置开机自启失败：$e');
      if (mounted) setState(() {});
    }
  }

  Future<void> _saveName() async {
    final name = _nameController.text.trim();
    if (name.isEmpty) {
      setState(() {
        _profileInfo = '';
        _profileError = '请输入显示名称';
      });
      return;
    }
    setState(() {
      _profileBusy = true;
      _profileInfo = '';
      _profileError = '';
    });
    try {
      await widget.controller.updateProfile(displayName: name);
      if (mounted) setState(() => _profileInfo = '资料已保存');
    } catch (e) {
      if (mounted) setState(() => _profileError = '保存失败：$e');
    } finally {
      if (mounted) setState(() => _profileBusy = false);
    }
  }

  Future<void> _changeAvatar() async {
    final picked = await FilePicker.platform.pickFiles(type: FileType.image);
    final path = picked?.files.single.path;
    if (path == null || path.isEmpty) return;
    final name = picked!.files.single.name;
    setState(() {
      _avatarBusy = true;
      _profileInfo = '';
      _profileError = '';
    });
    try {
      final att = await widget.controller.uploadAttachment(
        path,
        name,
        purpose: 'avatar',
      );
      if (att == null) {
        if (mounted) {
          setState(() => _profileError = '头像上传失败，请重试');
        }
        return;
      }
      final currentName = _nameController.text.trim().isNotEmpty
          ? _nameController.text.trim()
          : (widget.controller.session?.displayName ?? '');
      await widget.controller.updateProfile(
        displayName: currentName,
        avatarKey: att.key,
      );
      if (mounted) setState(() => _profileInfo = '头像已更新');
    } catch (e) {
      if (mounted) setState(() => _profileError = '更换头像失败：$e');
    } finally {
      if (mounted) setState(() => _avatarBusy = false);
    }
  }

  Future<void> _changePassword() async {
    final cur = _curPassController.text;
    final next = _newPassController.text;
    final confirm = _confirmPassController.text;
    if (cur.isEmpty || next.isEmpty) {
      setState(() {
        _passwordInfo = '';
        _passwordError = '请填写当前密码和新密码';
      });
      return;
    }
    if (next.length < 6 || next.length > 128) {
      setState(() {
        _passwordInfo = '';
        _passwordError = '新密码长度需为 6-128 个字符';
      });
      return;
    }
    if (next != confirm) {
      setState(() {
        _passwordInfo = '';
        _passwordError = '两次输入的新密码不一致';
      });
      return;
    }
    setState(() {
      _passwordBusy = true;
      _passwordInfo = '';
      _passwordError = '';
    });
    try {
      await widget.controller.changePassword(cur, next);
      _curPassController.clear();
      _newPassController.clear();
      _confirmPassController.clear();
      if (mounted) setState(() => _passwordInfo = '密码已更新');
    } catch (e) {
      if (mounted) setState(() => _passwordError = '修改密码失败：$e');
    } finally {
      if (mounted) setState(() => _passwordBusy = false);
    }
  }

  Future<void> _togglePushPreview(bool next) async {
    if (_pushBusy) return;
    setState(() {
      _pushBusy = true;
      _pushInfo = '';
      _pushError = '';
    });
    try {
      await widget.controller.setPushIncludePreview(next);
      if (mounted) {
        setState(() {
          _pushInfo = next ? '推送将显示消息内容' : '推送将只显示“你有一条新消息”';
        });
      }
    } catch (e) {
      if (mounted) setState(() => _pushError = '设置保存失败：$e');
    } finally {
      if (mounted) setState(() => _pushBusy = false);
    }
  }

  Future<void> _requestNotificationPermission() async {
    final granted = await FlutterLocalNotificationsPlugin()
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >()
        ?.requestNotificationsPermission();
    _snack(granted == true ? '通知权限已开启' : '已请求通知权限，请在系统提示或设置中允许');
  }

  Future<void> _toggleBackgroundService(bool value) async {
    if (_bgBusy) return;
    setState(() => _bgBusy = true);
    final prefs = await SharedPreferences.getInstance();
    try {
      if (value) {
        final serverUrl = widget.controller.serverUrl;
        final session = widget.controller.session;
        if (serverUrl == null || session == null) {
          _snack('请先登录后再开启后台常驻连接');
          return;
        }
        final deviceId = prefs.getString('bilinchat.deviceId') ?? '';
        final ok = await PlatformBridge.instance.startBackgroundService(
          serverUrl: serverUrl,
          token: session.token,
          deviceId: deviceId,
        );
        if (!ok) {
          _snack('后台服务启动失败，请检查系统后台运行权限');
          return;
        }
        await prefs.setBool('bilinchat.bgtaskEnabled', true);
        if (mounted) {
          setState(() {
            _bgEnabled = true;
            _serviceRunning = true;
          });
        }
      } else {
        await PlatformBridge.instance.stopBackgroundService();
        await prefs.setBool('bilinchat.bgtaskEnabled', false);
        if (mounted) {
          setState(() {
            _bgEnabled = false;
            _serviceRunning = false;
          });
        }
      }
    } catch (e) {
      _snack('切换后台服务失败：$e');
    } finally {
      if (mounted) {
        setState(() => _bgBusy = false);
        _refreshBattery();
      }
    }
  }

  Future<void> _refreshBattery() async {
    final ignoring = await PlatformBridge.instance
        .isIgnoringBatteryOptimizations();
    if (mounted) setState(() => _ignoringBattery = ignoring);
  }

  Future<void> _logout() async {
    if (_logoutBusy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('退出登录'),
        content: const Text('确定退出当前账号吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('退出登录'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _logoutBusy = true);
    try {
      await widget.controller.logout();
      if (mounted && Navigator.canPop(context)) Navigator.pop(context);
    } catch (e) {
      _snack(
        '退出登录失败，请重试：$e',
        action: SnackBarAction(label: '重试', onPressed: _logout),
      );
    } finally {
      if (mounted) setState(() => _logoutBusy = false);
    }
  }

  String _oemGuide() {
    final m = _manufacturer.toLowerCase();
    final app = _siteName;
    if (m.contains('xiaomi') || m.contains('redmi') || m.contains('小米')) {
      return '小米/Redmi：设置 → 应用设置 → 应用管理 → $app → 省电策略选择“无限制”，并在“自启动”中允许。也可在应用详情的“自启动管理”中开启。';
    }
    if (m.contains('huawei') ||
        m.contains('honor') ||
        m.contains('华为') ||
        m.contains('荣耀')) {
      return '华为/荣耀：设置 → 应用和服务 → 应用启动管理 → 找到 $app，关闭“自动管理”，手动允许“自启动、关联启动、后台活动”。';
    }
    if (m.contains('oppo') ||
        m.contains('realme') ||
        m.contains('oneplus') ||
        m.contains('一加')) {
      return 'OPPO/一加/realme：设置 → 电池 → 后台耗电管理（或应用管理 → $app → 耗电管理），允许后台运行，并在“自启动”管理中允许 $app。';
    }
    if (m.contains('vivo') || m.contains('iqoo')) {
      return 'vivo/iQOO：i 管家 → 应用管理/省电管理 → 后台高耗电与自启动管理 → 允许 $app 后台高耗电并开启自启动。';
    }
    if (m.contains('samsung') || m.contains('三星')) {
      return '三星：设置 → 电池和设备维护 → 电池 → 后台使用限制 → 将 $app 加入“从不自动睡眠的应用”。';
    }
    return '通用指引：在系统应用详情中允许自启动、关闭电池优化/省电限制，并将 $app 设为后台无限制（小米、华为/荣耀、OPPO、vivo、三星等厂商路径见应用自启动设置）。';
  }

  // ---------------------------------------------------------------------------
  // Shared flat building blocks
  // ---------------------------------------------------------------------------

  Widget _section(
    FlatColors flat, {
    required String title,
    String? desc,
    required List<Widget> children,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 22, horizontal: 24),
      decoration: BoxDecoration(
        color: flat.bgSurface,
        border: Border.all(color: flat.borderSubtle),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 4,
                height: 16,
                decoration: BoxDecoration(
                  color: flat.accent,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    color: flat.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    height: 1.35,
                  ),
                ),
              ),
            ],
          ),
          if (desc != null && desc.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              desc,
              style: TextStyle(
                color: flat.textMuted,
                fontSize: 13,
                height: 1.55,
              ),
            ),
          ],
          const SizedBox(height: 16),
          ...children,
        ],
      ),
    );
  }

  Widget _note(FlatColors flat, String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: flat.bgSurface2,
        border: Border(left: BorderSide(color: flat.borderStrong, width: 3)),
        borderRadius: const BorderRadius.horizontal(right: Radius.circular(10)),
      ),
      child: Text(
        text,
        style: TextStyle(color: flat.textMuted, fontSize: 12.5, height: 1.6),
      ),
    );
  }

  Widget _row(
    FlatColors flat, {
    required String title,
    String? desc,
    String? hint,
    Color? hintColor,
    required Widget trailing,
    bool first = false,
  }) {
    return Container(
      padding: EdgeInsets.only(top: first ? 2 : 14, bottom: 14),
      decoration: BoxDecoration(
        border: Border(
          top: BorderSide(
            color: first ? Colors.transparent : flat.borderSubtle,
          ),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: flat.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    height: 1.35,
                  ),
                ),
                if (desc != null && desc.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    desc,
                    style: TextStyle(
                      color: flat.textMuted,
                      fontSize: 12.5,
                      height: 1.55,
                    ),
                  ),
                ],
                if (hint != null && hint.isNotEmpty) ...[
                  const SizedBox(height: 7),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 6,
                        height: 6,
                        margin: const EdgeInsets.only(top: 5),
                        decoration: BoxDecoration(
                          color: hintColor ?? flat.textMuted,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          hint,
                          style: TextStyle(
                            color: hintColor ?? flat.textMuted,
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            height: 1.4,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 16),
          trailing,
        ],
      ),
    );
  }

  Widget _banners(String info, String error) {
    if (info.isEmpty && error.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 12),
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

  InputDecoration _inputDec(FlatColors flat, String hint, {Widget? suffix}) {
    OutlineInputBorder border(Color color, [double width = 1]) =>
        OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: color, width: width),
        );
    return InputDecoration(
      hintText: hint,
      suffixIcon: suffix,
      suffixIconConstraints: const BoxConstraints(minWidth: 38, minHeight: 38),
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      border: border(flat.border),
      enabledBorder: border(flat.border),
      focusedBorder: border(flat.accent, 1.5),
      disabledBorder: border(flat.border),
      errorBorder: border(flat.danger),
      focusedErrorBorder: border(flat.danger, 1.5),
    );
  }

  Widget _eye(bool obscure, VoidCallback onTap) => IconButton(
    tooltip: obscure ? '显示密码' : '隐藏密码',
    onPressed: onTap,
    padding: EdgeInsets.zero,
    iconSize: 18,
    visualDensity: VisualDensity.compact,
    constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
    icon: Icon(
      obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined,
    ),
  );

  // ---------------------------------------------------------------------------
  // Header
  // ---------------------------------------------------------------------------

  Widget _header(BuildContext context, FlatColors flat, AppController c) {
    final showAdmin = c.session?.isAdmin == true && widget.onOpenAdmin != null;
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.start,
      spacing: 12,
      runSpacing: 12,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            UiButton(
              variant: UiButtonVariant.ghost,
              size: UiButtonSize.small,
              icon: Icons.arrow_back,
              label: '返回聊天',
              onPressed: () => Navigator.pop(context),
            ),
            const SizedBox(height: 10),
            Text(
              '个人设置',
              style: TextStyle(
                color: flat.textPrimary,
                fontSize: 24,
                fontWeight: FontWeight.w700,
                height: 1.3,
                letterSpacing: -0.2,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '管理外观、通知、个人资料与登录密码。',
              style: TextStyle(
                color: flat.textMuted,
                fontSize: 13.5,
                height: 1.55,
              ),
            ),
          ],
        ),
        if (showAdmin)
          UiButton(
            variant: UiButtonVariant.secondary,
            size: UiButtonSize.small,
            label: '管理后台',
            onPressed: widget.onOpenAdmin,
          ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // 外观
  // ---------------------------------------------------------------------------

  Widget _themePreview(FlatColors flat, ThemeMode mode) {
    const lightBg = Color(0xffeef1f6);
    const lightBorder = Color(0xffd5dce8);
    const lightSide = Color(0xffe1e7f0);
    const lightBar = Color(0xffd3dae6);
    const darkBg = Color(0xff0e1014);
    const darkBorder = Color(0xff2c323e);
    const darkSide = Color(0xff181b21);
    const darkBar = Color(0xff2c323e);
    final outerBg = mode == ThemeMode.dark ? darkBg : lightBg;
    final outerBorder = mode == ThemeMode.dark ? darkBorder : lightBorder;
    final sideBg = mode == ThemeMode.dark ? darkSide : lightSide;
    final sideBorder = mode == ThemeMode.dark
        ? const Color(0xff232833)
        : lightBorder;
    final mainBg = mode == ThemeMode.light ? lightBg : darkBg;
    final barColor = mode == ThemeMode.light ? lightBar : darkBar;
    final bubble = mode == ThemeMode.light
        ? const Color(0xff3366f0)
        : const Color(0xff3d6fe8);
    return Container(
      height: 62,
      decoration: BoxDecoration(
        color: outerBg,
        border: Border.all(color: outerBorder),
        borderRadius: BorderRadius.circular(9),
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            width: 54,
            decoration: BoxDecoration(
              color: sideBg,
              border: Border(right: BorderSide(color: sideBorder)),
            ),
          ),
          Expanded(
            child: Container(
              color: mainBg,
              padding: const EdgeInsets.symmetric(horizontal: 9),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  FractionallySizedBox(
                    widthFactor: 0.62,
                    child: Container(
                      height: 6,
                      decoration: BoxDecoration(
                        color: barColor,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                  ),
                  const SizedBox(height: 5),
                  Align(
                    alignment: Alignment.centerRight,
                    child: FractionallySizedBox(
                      widthFactor: 0.46,
                      child: Container(
                        height: 10,
                        decoration: BoxDecoration(
                          color: bubble,
                          borderRadius: const BorderRadius.only(
                            topLeft: Radius.circular(5),
                            topRight: Radius.circular(5),
                            bottomLeft: Radius.circular(2),
                            bottomRight: Radius.circular(5),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 5),
                  FractionallySizedBox(
                    widthFactor: 0.74,
                    child: Container(
                      height: 6,
                      decoration: BoxDecoration(
                        color: barColor,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _themeOption(
    FlatColors flat,
    ThemeMode mode,
    String label,
    String desc,
    bool active,
    VoidCallback onTap,
  ) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.all(11),
          decoration: BoxDecoration(
            color: active ? flat.accentSoft : flat.bgSurface2,
            border: Border.all(color: active ? flat.accent : flat.border),
            borderRadius: BorderRadius.circular(13),
            boxShadow: active
                ? [BoxShadow(color: flat.accentRing, spreadRadius: 2)]
                : null,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      label,
                      style: TextStyle(
                        color: active ? flat.accent : flat.textPrimary,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        height: 1.35,
                      ),
                    ),
                  ),
                  if (active)
                    Container(
                      width: 20,
                      height: 20,
                      decoration: BoxDecoration(
                        color: flat.accentFill,
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.check,
                        size: 13,
                        color: Colors.white,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 9),
              _themePreview(flat, mode),
              const SizedBox(height: 9),
              Text(
                desc,
                style: TextStyle(
                  color: flat.textMuted,
                  fontSize: 12,
                  height: 1.5,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _appearanceSection(FlatColors flat, AppController c) {
    final options = <Widget>[
      _themeOption(
        flat,
        ThemeMode.system,
        '跟随系统',
        '自动匹配系统深浅色',
        c.themeMode == ThemeMode.system,
        () => c.setThemeMode(ThemeMode.system),
      ),
      _themeOption(
        flat,
        ThemeMode.light,
        '浅色',
        '明亮、干净的浅色界面',
        c.themeMode == ThemeMode.light,
        () => c.setThemeMode(ThemeMode.light),
      ),
      _themeOption(
        flat,
        ThemeMode.dark,
        '深色',
        '适合夜间与长时间使用',
        c.themeMode == ThemeMode.dark,
        () => c.setThemeMode(ThemeMode.dark),
      ),
    ];
    return _section(
      flat,
      title: '外观',
      desc: '选择界面主题，跟随系统或固定为浅色 / 深色。',
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            if (constraints.maxWidth >= 520) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var i = 0; i < options.length; i++) ...[
                    if (i > 0) const SizedBox(width: 12),
                    Expanded(child: options[i]),
                  ],
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < options.length; i++) ...[
                  if (i > 0) const SizedBox(height: 10),
                  options[i],
                ],
              ],
            );
          },
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // 通知
  // ---------------------------------------------------------------------------

  Widget _notifySection(
    FlatColors flat,
    AppController c,
    SessionInfo? session,
  ) {
    final previewOn = session?.pushIncludePreview != false;
    final rows = <Widget>[
      _row(
        flat,
        first: true,
        title: '启用消息通知',
        desc: '新消息到达时通过系统通知提醒。',
        trailing: UiSwitch(
          value: c.notifyEnabled,
          semanticLabel: '启用消息通知',
          onChanged: c.setNotifyEnabled,
        ),
      ),
      _row(
        flat,
        title: '通知提示音',
        desc: '收到新消息时播放提示音。',
        trailing: UiSwitch(
          value: c.notifySound,
          semanticLabel: '通知提示音',
          onChanged: c.setNotifySound,
        ),
      ),
      if (!Platform.isAndroid)
        _row(
          flat,
          title: 'QQ 风格悬浮通知',
          desc: '新消息到达时在桌面右下角弹出悬浮通知。',
          trailing: UiSwitch(
            value: c.qqPopupEnabled,
            semanticLabel: 'QQ 风格悬浮通知',
            onChanged: c.setQqPopupEnabled,
          ),
        ),
      _row(
        flat,
        title: '推送通知显示消息内容',
        desc: '仅对自己生效，适用于 ntfy / UnifiedPush 推送订阅。关闭后，推送到你设备的通知只显示“你有一条新消息”，不显示消息内容。',
        hint: _pushError.isNotEmpty
            ? _pushError
            : (_pushInfo.isNotEmpty ? _pushInfo : null),
        hintColor: _pushError.isNotEmpty ? flat.danger : flat.success,
        trailing: UiSwitch(
          value: previewOn,
          semanticLabel: '推送通知显示消息内容',
          onChanged: _pushBusy ? null : _togglePushPreview,
        ),
      ),
    ];
    return _section(
      flat,
      title: '通知',
      desc: '控制新消息提醒方式；桌面通知设置保存在当前设备，推送内容偏好保存在账号中。',
      children: [
        Column(children: rows),
        const SizedBox(height: 4),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            UiButton(
              variant: UiButtonVariant.secondary,
              size: UiButtonSize.small,
              icon: Icons.notifications_active_outlined,
              label: '测试通知',
              onPressed: () => PlatformBridge.instance.showTestNotification(),
            ),
            if (Platform.isAndroid) ...[
              UiButton(
                variant: UiButtonVariant.secondary,
                size: UiButtonSize.small,
                label: '请求通知权限',
                onPressed: _requestNotificationPermission,
              ),
              UiButton(
                variant: UiButtonVariant.secondary,
                size: UiButtonSize.small,
                label: '打开系统通知设置',
                onPressed: () =>
                    PlatformBridge.instance.openNotificationSettings(),
              ),
            ],
          ],
        ),
        const SizedBox(height: 12),
        _note(
          flat,
          Platform.isAndroid
              ? '移动端通知依赖后台常驻连接与系统通知权限；若应用被系统强制停止，将无法收到提醒。'
              : '桌面通知、悬浮窗与提示音仅在 $_siteName 运行时生效，完全退出后无法收到提醒；可在下方开启开机自启与最小化到托盘以保持在线。',
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // 个人资料
  // ---------------------------------------------------------------------------

  Widget _profileSection(
    FlatColors flat,
    AppController c,
    SessionInfo? session,
    String avatarUrl,
  ) {
    final displayName = (session?.displayName ?? '').isNotEmpty
        ? session!.displayName
        : (session?.username ?? '?');
    final profileBlock = LayoutBuilder(
      builder: (context, constraints) {
        final info = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              (session?.displayName ?? '').isNotEmpty
                  ? session!.displayName
                  : '未设置名称',
              style: TextStyle(
                color: flat.textPrimary,
                fontSize: 16,
                fontWeight: FontWeight.w600,
                height: 1.35,
              ),
            ),
            if ((session?.username ?? '').isNotEmpty) ...[
              const SizedBox(height: 3),
              Text(
                '@${session!.username}',
                style: TextStyle(color: flat.textMuted, fontSize: 12.5),
              ),
            ],
            const SizedBox(height: 9),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                UiButton(
                  variant: UiButtonVariant.secondary,
                  size: UiButtonSize.small,
                  label: _avatarBusy ? '上传中…' : '更换头像',
                  loading: _avatarBusy,
                  onPressed: _avatarBusy ? null : _changeAvatar,
                ),
                Text(
                  '支持 JPG / PNG / WebP 图片',
                  style: TextStyle(color: flat.textMuted, fontSize: 12),
                ),
              ],
            ),
          ],
        );
        final avatar = UiAvatar(
          fallback: displayName,
          src: avatarUrl,
          width: 76,
          height: 76,
          borderRadius: 19,
          fontSize: 25,
        );
        if (constraints.maxWidth < 460) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [avatar, const SizedBox(height: 12), info],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            avatar,
            const SizedBox(width: 16),
            Expanded(child: info),
          ],
        );
      },
    );
    return _section(
      flat,
      title: '个人资料',
      desc: '更新头像与在聊天中展示的显示名称。',
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: flat.bgSurface2,
            border: Border.all(color: flat.borderSubtle),
            borderRadius: BorderRadius.circular(13),
          ),
          child: profileBlock,
        ),
        const SizedBox(height: 14),
        Align(
          alignment: Alignment.centerLeft,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: UiField(
              label: '显示名称',
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 40),
                child: TextField(
                  controller: _nameController,
                  enabled: !_profileBusy && !_avatarBusy,
                  onSubmitted: (_) {
                    if (!_profileBusy && !_avatarBusy) _saveName();
                  },
                  style: TextStyle(fontSize: 14, color: flat.textPrimary),
                  decoration: _inputDec(flat, '输入显示名称'),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            UiButton(
              label: _profileBusy ? '保存中…' : '保存资料',
              loading: _profileBusy,
              onPressed: (_profileBusy || _avatarBusy) ? null : _saveName,
            ),
          ],
        ),
        _banners(_profileInfo, _profileError),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // 安全设置
  // ---------------------------------------------------------------------------

  Widget _passwordSection(FlatColors flat) {
    final disabled = _passwordBusy;
    Widget field(
      String label,
      String hint,
      TextEditingController ctrl,
      bool obscure,
      VoidCallback toggle,
    ) {
      return UiField(
        label: label,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 40),
          child: TextField(
            controller: ctrl,
            enabled: !disabled,
            obscureText: obscure,
            style: TextStyle(fontSize: 14, color: flat.textPrimary),
            decoration: _inputDec(flat, hint, suffix: _eye(obscure, toggle)),
          ),
        ),
      );
    }

    return _section(
      flat,
      title: '安全设置',
      desc: '定期更新登录密码，有助于保护账号安全。',
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final twoCols = constraints.maxWidth >= 520;
              final w = twoCols
                  ? (constraints.maxWidth - 12) / 2
                  : constraints.maxWidth;
              return Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  SizedBox(
                    width: w,
                    child: field(
                      '当前密码',
                      '输入当前密码',
                      _curPassController,
                      _obscureCur,
                      () => setState(() => _obscureCur = !_obscureCur),
                    ),
                  ),
                  SizedBox(
                    width: w,
                    child: field(
                      '新密码',
                      '输入新密码（6-128 位）',
                      _newPassController,
                      _obscureNew,
                      () => setState(() => _obscureNew = !_obscureNew),
                    ),
                  ),
                  SizedBox(
                    width: w,
                    child: field(
                      '确认新密码',
                      '再次输入新密码',
                      _confirmPassController,
                      _obscureConfirm,
                      () => setState(() => _obscureConfirm = !_obscureConfirm),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            UiButton(
              label: _passwordBusy ? '更新中…' : '更新密码',
              loading: _passwordBusy,
              onPressed: _passwordBusy ? null : _changePassword,
            ),
          ],
        ),
        _banners(_passwordInfo, _passwordError),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // 按会话静音
  // ---------------------------------------------------------------------------

  Widget _muteSection(
    BuildContext context,
    FlatColors flat,
    AppController c,
    List<Room> rooms,
  ) {
    return _section(
      flat,
      title: '按会话静音管理',
      desc: '单独控制已加入会话的新消息提醒，仅影响本机通知。',
      children: [
        Theme(
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            initiallyExpanded: false,
            tilePadding: EdgeInsets.zero,
            childrenPadding: EdgeInsets.zero,
            shape: const Border(),
            collapsedShape: const Border(),
            backgroundColor: Colors.transparent,
            collapsedBackgroundColor: Colors.transparent,
            iconColor: flat.textSecondary,
            collapsedIconColor: flat.textSecondary,
            leading: Icon(
              Icons.volume_off_outlined,
              size: 20,
              color: flat.accent,
            ),
            title: Text(
              '已加入会话静音设置',
              style: TextStyle(
                color: flat.textPrimary,
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
            subtitle: Text(
              '共 ${rooms.length} 个会话',
              style: TextStyle(color: flat.textMuted, fontSize: 12.5),
            ),
            children: [
              if (rooms.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                    '暂无已加入的会话',
                    style: TextStyle(color: flat.textMuted, fontSize: 13),
                  ),
                )
              else
                for (var i = 0; i < rooms.length; i++)
                  _row(
                    flat,
                    first: i == 0,
                    title: rooms[i].title,
                    desc: rooms[i].subtitle,
                    trailing: UiSwitch(
                      value: c.isRoomMuted(rooms[i]),
                      semanticLabel: rooms[i].title,
                      onChanged: (_) {
                        c.toggleMute(rooms[i]);
                        setState(() {});
                      },
                    ),
                  ),
            ],
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // 本地缓存与聊天记录
  // ---------------------------------------------------------------------------

  static String _cacheRangeText(_CacheTimeRange range) {
    switch (range) {
      case _CacheTimeRange.all:
        return '全部时间';
      case _CacheTimeRange.day1:
        return '1天前';
      case _CacheTimeRange.day7:
        return '7天前';
      case _CacheTimeRange.day30:
        return '30天前';
      case _CacheTimeRange.custom:
        return '自定义日期';
    }
  }

  static String _two(int n) => n.toString().padLeft(2, '0');

  String _formatDate(DateTime d) => '${d.year}-${_two(d.month)}-${_two(d.day)}';

  String _formatDateTime(DateTime d) =>
      '${_formatDate(d)} ${_two(d.hour)}:${_two(d.minute)}';

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  DateTime? _cacheCutoff() {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    switch (_cacheRange) {
      case _CacheTimeRange.all:
        return null;
      case _CacheTimeRange.day1:
        return today.subtract(const Duration(days: 1));
      case _CacheTimeRange.day7:
        return today.subtract(const Duration(days: 7));
      case _CacheTimeRange.day30:
        return today.subtract(const Duration(days: 30));
      case _CacheTimeRange.custom:
        final d = _cacheCustomDate;
        return d == null ? null : DateTime(d.year, d.month, d.day);
    }
  }

  Future<void> _loadCacheOverview({bool initial = false}) async {
    if (!initial && mounted) {
      setState(() => _cacheStatsLoading = true);
    }
    try {
      final c = widget.controller;
      final stats = await c.getCacheStats();
      final rooms = await c.getCachedRoomInfos();
      if (!mounted) return;
      setState(() {
        final known = _cachedRooms.map((r) => r.roomKey).toSet();
        final keys = rooms.map((r) => r.roomKey).toSet();
        _cacheSelectedRooms = <String>{
          for (final key in keys)
            if (!known.contains(key) || _cacheSelectedRooms.contains(key)) key,
        };
        _cacheStats = stats;
        _cachedRooms = rooms;
        _cacheStatsLoading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _cacheStatsLoading = false);
    }
  }

  Future<void> _pickCacheCustomDate() async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    var initial = _cacheCustomDate ?? today;
    if (initial.isAfter(today)) initial = today;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(today.year - 5, today.month, today.day),
      lastDate: today,
      helpText: '选择清理截止日期',
      cancelText: '取消',
      confirmText: '确定',
    );
    if (picked == null || !mounted) return;
    setState(() {
      _cacheCustomDate = DateTime(picked.year, picked.month, picked.day);
      _cacheRange = _CacheTimeRange.custom;
    });
  }

  void _toggleAllCacheRooms() {
    if (_cacheClearing) return;
    final all = _cachedRooms.map((r) => r.roomKey).toSet();
    final allSelected =
        all.isNotEmpty && all.every(_cacheSelectedRooms.contains);
    setState(() {
      _cacheSelectedRooms = allSelected ? <String>{} : <String>{...all};
      _cacheInfo = '';
      _cacheError = '';
    });
  }

  Future<void> _confirmClearLocalCache() async {
    if (_cacheClearing) return;
    final messages = _cacheClearMessages;
    final files = _cacheClearFiles;
    final autoImages = _cacheClearAutoImages;
    final autoAudio = _cacheClearAutoAudio;
    final other = _cacheClearOther;
    if (!messages && !files && !autoImages && !autoAudio && !other) {
      setState(() {
        _cacheInfo = '';
        _cacheError = '请至少选择一项要清理的内容';
      });
      return;
    }
    final allTime = _cacheRange == _CacheTimeRange.all;
    final cutoff = _cacheCutoff();
    if (!allTime && cutoff == null) {
      setState(() {
        _cacheInfo = '';
        _cacheError = '请先选择自定义日期';
      });
      return;
    }
    final selectedRooms = _cachedRooms
        .where((r) => _cacheSelectedRooms.contains(r.roomKey))
        .map((r) => r.roomKey)
        .toSet();
    if (messages && _cachedRooms.isNotEmpty && selectedRooms.isEmpty) {
      setState(() {
        _cacheInfo = '';
        _cacheError = '请至少选择一个要清理的会话';
      });
      return;
    }
    final rangeText = allTime ? '全部时间' : '早于 ${_formatDate(cutoff!)}';
    final summary = <String>[
      if (messages)
        _cachedRooms.isEmpty
            ? '聊天记录（$rangeText）'
            : '聊天记录：${selectedRooms.length}/${_cachedRooms.length} 个会话（$rangeText）',
      if (autoImages) '自动缓存图片（${allTime ? '当前账号全部' : '当前账号 $rangeText'}）',
      if (autoAudio) '自动缓存音频（${allTime ? '当前账号全部' : '当前账号 $rangeText'}）',
      if (files) '手动下载文件（${allTime ? '当前账号全部' : '当前账号 $rangeText'}）',
      if (other) allTime ? '其他缓存：同步游标与启动快照' : '其他缓存：同步游标与启动快照（仅清理早于所选时间的同步进度）',
    ];
    final flat = FlatColors.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('清除本地缓存'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '将清理以下本机数据，清理后不可恢复：',
              style: TextStyle(
                color: flat.textSecondary,
                fontSize: 13.5,
                height: 1.55,
              ),
            ),
            const SizedBox(height: 10),
            for (final line in summary)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 5,
                      height: 5,
                      margin: const EdgeInsets.only(top: 7),
                      decoration: BoxDecoration(
                        color: flat.accent,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        line,
                        style: TextStyle(
                          color: flat.textPrimary,
                          fontSize: 13.5,
                          height: 1.5,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 4),
            Text(
              '缓存按账号隔离，仅清理当前账号：自动缓存的图片/音频在退出登录时清理，手动下载的文件保留到手动清理。',
              style: TextStyle(
                color: flat.textMuted,
                fontSize: 12.6,
                height: 1.5,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '服务器上的聊天记录不受影响。',
              style: TextStyle(
                color: flat.textMuted,
                fontSize: 12.5,
                height: 1.5,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: flat.dangerFill,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确认清除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _cacheClearing = true;
      _cacheInfo = '';
      _cacheError = '';
    });
    try {
      final removed = await widget.controller.clearLocalCache(
        messages: messages,
        files: files,
        autoImages: autoImages,
        autoAudio: autoAudio,
        otherCache: other,
        beforeIso: allTime ? null : cutoff!.toUtc().toIso8601String(),
        roomKeys: messages && _cachedRooms.isNotEmpty ? selectedRooms : null,
        allTime: allTime,
      );
      if (autoImages || autoAudio) {
        PaintingBinding.instance.imageCache.clear();
      }
      await _loadCacheOverview();
      if (!mounted) return;
      final info = removed > 0 ? '已清除 $removed 项本地缓存' : '所选范围内没有可清除的本地缓存';
      setState(() {
        _cacheClearing = false;
        _cacheInfo = info;
      });
      _snack(info);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _cacheClearing = false;
        _cacheInfo = '';
        _cacheError = '清除本地缓存失败：$e';
      });
    }
  }

  String _cachedRoomTitle(AppController c, String roomKey) {
    for (final r in c.rooms) {
      if (r.roomKey == roomKey) {
        final t = r.displayTitle.trim();
        if (t.isNotEmpty) return t;
      }
    }
    final parts = roomKey.split(':');
    if (parts.length >= 2) {
      final kindLabel = switch (parts[0]) {
        'dm' => '私信',
        'private' => '私有群组',
        'public' => '公开群组',
        _ => '会话',
      };
      return '$kindLabel #${parts[1]}';
    }
    return roomKey;
  }

  Widget _cacheRoomRow(
    FlatColors flat,
    AppController c,
    CachedRoomInfo info, {
    required bool first,
  }) {
    final selected = _cacheSelectedRooms.contains(info.roomKey);
    final latestRaw = info.latestCreatedAt;
    final latest = latestRaw == null
        ? null
        : DateTime.tryParse(latestRaw)?.toLocal();
    final subtitle = StringBuffer('${info.messageCount} 条消息');
    if (latest != null) subtitle.write(' · 最近 ${_formatDateTime(latest)}');
    void toggle() {
      if (_cacheClearing) return;
      setState(() {
        final next = <String>{..._cacheSelectedRooms};
        if (selected) {
          next.remove(info.roomKey);
        } else {
          next.add(info.roomKey);
        }
        _cacheSelectedRooms = next;
        _cacheInfo = '';
        _cacheError = '';
      });
    }

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: toggle,
        hoverColor: flat.bgHover,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(
                color: first ? Colors.transparent : flat.borderSubtle,
              ),
            ),
          ),
          child: Row(
            children: [
              SizedBox(
                width: 26,
                height: 26,
                child: Checkbox(
                  value: selected,
                  onChanged: _cacheClearing ? null : (_) => toggle(),
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _cachedRoomTitle(c, info.roomKey),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: selected ? flat.accent : flat.textPrimary,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        height: 1.35,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle.toString(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: flat.textMuted,
                        fontSize: 12,
                        height: 1.35,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _cacheSection(FlatColors flat, AppController c) {
    final stats = _cacheStats;
    final cutoff = _cacheCutoff();
    final rangeText = cutoff == null ? '全部时间' : '早于 ${_formatDate(cutoff)}';
    final allSelected =
        _cachedRooms.isNotEmpty &&
        _cachedRooms.every((r) => _cacheSelectedRooms.contains(r.roomKey));
    final selectedCount = _cachedRooms
        .where((r) => _cacheSelectedRooms.contains(r.roomKey))
        .length;
    final statsDesc = _cacheStatsLoading
        ? '正在统计本地缓存…'
        : '聊天记录 ${stats.messageCount} 条（${stats.roomCount} 个会话） · '
              '自动图片 ${stats.autoImageCount} 个（${_formatBytes(stats.autoImageBytes)}） · '
              '自动音频 ${stats.autoAudioCount} 个（${_formatBytes(stats.autoAudioBytes)}） · '
              '手动下载 ${stats.fileCount} 个（${_formatBytes(stats.fileBytes)}）';

    Widget contentCheck({
      required String title,
      required String desc,
      required bool value,
      required ValueChanged<bool> onChanged,
    }) {
      return _row(
        flat,
        title: title,
        desc: desc,
        trailing: SizedBox(
          width: 28,
          height: 28,
          child: Checkbox(
            value: value,
            onChanged: _cacheClearing
                ? null
                : (v) => setState(() {
                    onChanged(v ?? false);
                    _cacheInfo = '';
                    _cacheError = '';
                  }),
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        ),
      );
    }

    return _section(
      flat,
      title: '本地缓存与聊天记录',
      desc: '管理当前设备上保存的聊天记录、媒体文件与同步缓存；清理仅影响本机，不会删除服务器上的数据。',
      children: [
        _row(
          flat,
          first: true,
          title: '缓存占用',
          desc: statsDesc,
          trailing: UiButton(
            variant: UiButtonVariant.secondary,
            size: UiButtonSize.small,
            icon: Icons.refresh,
            label: '刷新',
            onPressed: _cacheStatsLoading || _cacheClearing
                ? null
                : () => _loadCacheOverview(),
          ),
        ),
        _row(
          flat,
          title: '时间范围',
          desc: cutoff == null
              ? '清理所选内容在本机的全部缓存。'
              : '仅清理 $rangeText 的数据，较新的本地缓存会保留。',
          trailing: Container(
            height: 34,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: flat.bgSurface,
              border: Border.all(color: flat.border),
              borderRadius: BorderRadius.circular(9),
            ),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<_CacheTimeRange>(
                value: _cacheRange,
                isDense: true,
                borderRadius: BorderRadius.circular(10),
                dropdownColor: flat.bgElevated,
                icon: Icon(Icons.expand_more, size: 18, color: flat.textMuted),
                style: TextStyle(
                  color: flat.textPrimary,
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                ),
                onChanged: _cacheClearing
                    ? null
                    : (v) {
                        if (v == null) return;
                        setState(() {
                          _cacheRange = v;
                          if (v == _CacheTimeRange.custom &&
                              _cacheCustomDate == null) {
                            final now = DateTime.now();
                            _cacheCustomDate = DateTime(
                              now.year,
                              now.month,
                              now.day,
                            );
                          }
                          _cacheInfo = '';
                          _cacheError = '';
                        });
                      },
                items: [
                  for (final r in _CacheTimeRange.values)
                    DropdownMenuItem<_CacheTimeRange>(
                      value: r,
                      child: Text(_cacheRangeText(r)),
                    ),
                ],
              ),
            ),
          ),
        ),
        if (_cacheRange == _CacheTimeRange.custom)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Row(
              children: [
                Text(
                  '清理早于',
                  style: TextStyle(color: flat.textMuted, fontSize: 12.5),
                ),
                const SizedBox(width: 8),
                UiButton(
                  variant: UiButtonVariant.secondary,
                  size: UiButtonSize.small,
                  icon: Icons.calendar_today_outlined,
                  label: _cacheCustomDate == null
                      ? '选择日期'
                      : '${_formatDate(_cacheCustomDate!)} 00:00',
                  onPressed: _cacheClearing ? null : _pickCacheCustomDate,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '按本地日期 00:00 计算',
                    style: TextStyle(color: flat.textMuted, fontSize: 12),
                  ),
                ),
              ],
            ),
          ),
        contentCheck(
          title: '聊天记录',
          desc: '本机保存的会话消息，可按上方时间范围与会话勾选清理。',
          value: _cacheClearMessages,
          onChanged: (v) => _cacheClearMessages = v,
        ),
        contentCheck(
          title: '自动缓存图片',
          desc:
              '头像与聊天图片自动缓存在本机（${stats.autoImageCount} 个，${_formatBytes(stats.autoImageBytes)}）。',
          value: _cacheClearAutoImages,
          onChanged: (v) => _cacheClearAutoImages = v,
        ),
        contentCheck(
          title: '自动缓存音频',
          desc:
              '音频附件自动缓存在本机（${stats.autoAudioCount} 个，${_formatBytes(stats.autoAudioBytes)}）。',
          value: _cacheClearAutoAudio,
          onChanged: (v) => _cacheClearAutoAudio = v,
        ),
        contentCheck(
          title: '手动下载文件',
          desc:
              '通过“另存为”显式下载并缓存的文件（${stats.fileCount} 个，${_formatBytes(stats.fileBytes)}）。',
          value: _cacheClearFiles,
          onChanged: (v) => _cacheClearFiles = v,
        ),
        contentCheck(
          title: '其他缓存',
          desc: '同步游标与启动快照缓存，清理后下次同步会重新拉取。',
          value: _cacheClearOther,
          onChanged: (v) => _cacheClearOther = v,
        ),
        if (_cacheClearMessages) ...[
          Container(
            padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
            decoration: BoxDecoration(
              color: flat.bgSurface2,
              border: Border.all(color: flat.borderSubtle),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    _cachedRooms.isEmpty
                        ? '选择要清理的会话'
                        : '选择要清理的会话（已选 $selectedCount/${_cachedRooms.length}）',
                    style: TextStyle(
                      color: flat.textPrimary,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (_cachedRooms.isNotEmpty)
                  TextButton(
                    onPressed: _cacheClearing ? null : _toggleAllCacheRooms,
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      minimumSize: const Size(0, 28),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: Text(allSelected ? '取消全选' : '全选'),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          if (_cacheStatsLoading && _cachedRooms.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
              child: Row(
                children: [
                  SizedBox(
                    width: 15,
                    height: 15,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: flat.accent,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    '正在读取本地会话缓存…',
                    style: TextStyle(color: flat.textMuted, fontSize: 12.5),
                  ),
                ],
              ),
            )
          else if (_cachedRooms.isEmpty)
            _note(flat, '暂无本地聊天记录')
          else
            Container(
              decoration: BoxDecoration(
                color: flat.bgSurface2,
                border: Border.all(color: flat.borderSubtle),
                borderRadius: BorderRadius.circular(10),
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  for (var i = 0; i < _cachedRooms.length; i++)
                    _cacheRoomRow(flat, c, _cachedRooms[i], first: i == 0),
                ],
              ),
            ),
        ],
        const SizedBox(height: 14),
        Row(
          children: [
            UiButton(
              variant: UiButtonVariant.destructive,
              icon: Icons.delete_sweep_outlined,
              label: _cacheClearing ? '正在清理…' : '清除所选缓存',
              loading: _cacheClearing,
              onPressed: _cacheClearing ? null : _confirmClearLocalCache,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                cutoff == null ? '将清理所选分类在本机的全部缓存。' : '将清理 $rangeText 的所选缓存。',
                style: TextStyle(
                  color: flat.textMuted,
                  fontSize: 12,
                  height: 1.45,
                ),
              ),
            ),
          ],
        ),
        _banners(_cacheInfo, _cacheError),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // 服务器
  // ---------------------------------------------------------------------------

  Widget _serverSection(FlatColors flat, AppController c) {
    return _section(
      flat,
      title: '服务器',
      desc: '当前连接的 $_siteName 服务器地址。',
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: flat.bgSurface2,
            border: Border.all(color: flat.borderSubtle),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: [
              Icon(Icons.dns_outlined, size: 18, color: flat.textMuted),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  c.serverUrl ?? '未设置服务器地址',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: flat.textSecondary,
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              UiButton(
                variant: UiButtonVariant.secondary,
                size: UiButtonSize.small,
                label: '切换服务器',
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) =>
                        ServerSetupPage(controller: c, isFirstSetup: false),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // 本机集成
  // ---------------------------------------------------------------------------

  Widget _localIntegrationSection(FlatColors flat, AppController c) {
    final rows = <Widget>[
      _row(
        flat,
        first: true,
        title: '开机自启',
        desc: '系统启动时自动运行 $_siteName。',
        trailing: UiSwitch(
          value: c.autoStart,
          semanticLabel: '开机自启',
          onChanged: _setAutoStart,
        ),
      ),
      if (_isDesktop) ...[
        _row(
          flat,
          title: '关闭窗口时最小化到托盘',
          desc: '点击窗口关闭按钮时隐藏到系统托盘，继续接收消息。',
          trailing: UiSwitch(
            value: c.minimizeOnClose,
            semanticLabel: '关闭窗口时最小化到托盘',
            onChanged: (v) async {
              await c.setMinimizeOnClose(v);
              if (mounted) setState(() {});
            },
          ),
        ),
        _row(
          flat,
          title: '启动时最小化到托盘',
          desc: '自启动或后台启动时隐藏主窗口到系统托盘。',
          trailing: UiSwitch(
            value: c.minimizeOnStart,
            semanticLabel: '启动时最小化到托盘',
            onChanged: (v) async {
              await c.setMinimizeOnStart(v);
              if (mounted) setState(() {});
            },
          ),
        ),
      ],
    ];
    return _section(
      flat,
      title: '本机集成',
      desc: '控制 $_siteName 在本机的启动与后台驻留方式。',
      children: [
        Column(children: rows),
        if (_isDesktop) ...[
          const SizedBox(height: 12),
          _note(flat, '应用启动后系统托盘图标常驻；关闭窗口默认最小化到托盘并继续接收消息，仅在托盘菜单选择“退出”才会完全退出。'),
        ],
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Android 后台常驻
  // ---------------------------------------------------------------------------

  Widget _androidSection(FlatColors flat) {
    return _section(
      flat,
      title: '后台常驻与保活引导',
      desc: '保持后台连接，避免系统深度休眠导致消息延迟。',
      children: [
        Column(
          children: [
            _row(
              flat,
              first: true,
              title: '后台常驻连接',
              desc: _serviceRunning ? '服务运行状态：正在运行' : '服务运行状态：未运行',
              trailing: UiSwitch(
                value: _bgEnabled,
                semanticLabel: '后台常驻连接',
                onChanged: _bgBusy ? null : _toggleBackgroundService,
              ),
            ),
            _row(
              flat,
              title: '电池优化白名单',
              desc: _ignoringBattery == true
                  ? '当前已忽略电池优化（用于避免系统深度休眠断开收件箱长连接）'
                  : '当前未忽略电池优化（用于避免系统深度休眠断开收件箱长连接）',
              trailing: UiButton(
                variant: UiButtonVariant.secondary,
                size: UiButtonSize.small,
                label: '设置忽略电池优化',
                onPressed: () async {
                  await PlatformBridge.instance
                      .requestIgnoreBatteryOptimizations();
                  await Future<void>.delayed(const Duration(milliseconds: 800));
                  await _refreshBattery();
                },
              ),
            ),
            _row(
              flat,
              title: '通知权限与系统通知设置',
              desc: '请确保通知权限已开启，否则后台收到消息时无法弹出系统通知。',
              trailing: Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  UiButton(
                    variant: UiButtonVariant.secondary,
                    size: UiButtonSize.small,
                    label: '请求权限',
                    onPressed: _requestNotificationPermission,
                  ),
                  UiButton(
                    variant: UiButtonVariant.secondary,
                    size: UiButtonSize.small,
                    label: '通知设置',
                    onPressed: () =>
                        PlatformBridge.instance.openNotificationSettings(),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: flat.bgSurface2,
            border: Border.all(color: flat.borderSubtle),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                _manufacturer.isEmpty ? '厂商后台管理指引' : '当前设备厂商：$_manufacturer',
                style: TextStyle(
                  color: flat.textPrimary,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                _oemGuide(),
                style: TextStyle(
                  color: flat.textSecondary,
                  fontSize: 12.5,
                  height: 1.6,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '若应用被系统或厂商强制停止，需用户重新打开应用或等待开机自启恢复连接；本应用不使用任何离线推送服务。',
                style: TextStyle(
                  color: flat.textMuted,
                  fontSize: 12,
                  height: 1.55,
                ),
              ),
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerLeft,
                child: UiButton(
                  variant: UiButtonVariant.secondary,
                  size: UiButtonSize.small,
                  icon: Icons.open_in_new,
                  label: '跳转自启动/后台管理设置',
                  onPressed: () =>
                      PlatformBridge.instance.openOemAutostartSettings(),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // 关于与更新
  // ---------------------------------------------------------------------------

  Widget _aboutSection(FlatColors flat) {
    return _section(
      flat,
      title: '关于与更新',
      desc: '检查当前版本是否为最新发布版本。',
      children: [
        _row(
          flat,
          first: true,
          title: '检查更新',
          desc: '从 GitHub Releases 获取最新版本信息。',
          trailing: UiButton(
            variant: UiButtonVariant.secondary,
            size: UiButtonSize.small,
            icon: Icons.system_update_alt,
            label: _updateChecking ? '检查中…' : '检查更新',
            loading: _updateChecking,
            onPressed: _updateChecking ? null : _checkForUpdate,
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // 账号与会话
  // ---------------------------------------------------------------------------

  Widget _accountSection(
    BuildContext context,
    FlatColors flat,
    AppController c,
    SessionInfo? session,
  ) {
    final showAdmin = session?.isAdmin == true && widget.onOpenAdmin != null;
    return _section(
      flat,
      title: '账号与会话',
      desc: '管理当前登录账号与后台入口。',
      children: [
        if (showAdmin) ...[
          MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.onOpenAdmin,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  vertical: 12,
                  horizontal: 2,
                ),
                decoration: BoxDecoration(
                  border: Border(bottom: BorderSide(color: flat.borderSubtle)),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.admin_panel_settings_outlined,
                      size: 20,
                      color: flat.accent,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        '进入管理后台',
                        style: TextStyle(
                          color: flat.textPrimary,
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Icon(Icons.chevron_right, size: 20, color: flat.textMuted),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 14),
        ],
        Row(
          children: [
            Expanded(
              child: UiButton(
                variant: UiButtonVariant.secondary,
                icon: Icons.chat_bubble_outline,
                label: '返回聊天',
                expanded: true,
                onPressed: () => Navigator.pop(context),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: UiButton(
                variant: UiButtonVariant.destructive,
                icon: Icons.logout,
                label: _logoutBusy ? '退出中…' : '退出登录',
                loading: _logoutBusy,
                expanded: true,
                onPressed: _logoutBusy ? null : _logout,
              ),
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final flat = FlatColors.of(context);
    return Scaffold(
      backgroundColor: flat.bgApp,
      body: SafeArea(
        child: AnimatedBuilder(
          animation: c,
          builder: (context, _) {
            final session = c.session;
            final avatarRaw = session?.avatarUrl ?? '';
            final avatarUrl = avatarRaw.isEmpty
                ? ''
                : (avatarRaw.startsWith('http')
                      ? avatarRaw
                      : c.api.absoluteUrl(avatarRaw));
            final memberRooms = c.rooms.where((r) => r.isMember).toList();
            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 28, 16, 64),
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 840),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _header(context, flat, c),
                        const SizedBox(height: 18),
                        _appearanceSection(flat, c),
                        const SizedBox(height: 18),
                        _notifySection(flat, c, session),
                        const SizedBox(height: 18),
                        _profileSection(flat, c, session, avatarUrl),
                        const SizedBox(height: 18),
                        _passwordSection(flat),
                        const SizedBox(height: 18),
                        _muteSection(context, flat, c, memberRooms),
                        const SizedBox(height: 18),
                        _cacheSection(flat, c),
                        const SizedBox(height: 18),
                        _serverSection(flat, c),
                        const SizedBox(height: 18),
                        _localIntegrationSection(flat, c),
                        if (Platform.isAndroid) ...[
                          const SizedBox(height: 18),
                          _androidSection(flat),
                        ],
                        const SizedBox(height: 18),
                        _aboutSection(flat),
                        const SizedBox(height: 18),
                        _accountSection(context, flat, c, session),
                      ],
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
