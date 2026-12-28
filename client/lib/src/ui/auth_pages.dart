import 'dart:async';

import 'package:flutter/material.dart';

import '../state/app_controller.dart';
import 'chat/shell_widgets.dart';
import 'common_widgets.dart';
import 'server_setup_page.dart';
import 'theme.dart';

/// Flat Web-v3 auth page: login + public register + invite register in one card.
class LoginPage extends StatefulWidget {
  const LoginPage({super.key, required this.controller});

  final AppController controller;

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  late final TextEditingController _loginUser;
  late final TextEditingController _loginPass;
  late final TextEditingController _pubUser;
  late final TextEditingController _pubName;
  late final TextEditingController _pubPass;
  late final TextEditingController _pubPass2;
  late final TextEditingController _inviteToken;
  late final TextEditingController _invUser;
  late final TextEditingController _invName;
  late final TextEditingController _invPass;
  late final TextEditingController _invPass2;

  late int _tab;
  bool _obscureLogin = true;
  bool _obscurePub = true;
  bool _obscurePub2 = true;
  bool _obscureInv = true;
  bool _obscureInv2 = true;
  bool _inviteChecking = false;
  bool _rememberMe = true;
  String _localError = '';
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    final c = widget.controller;
    _loginUser = TextEditingController();
    _loginPass = TextEditingController();
    _pubUser = TextEditingController();
    _pubName = TextEditingController();
    _pubPass = TextEditingController();
    _pubPass2 = TextEditingController();
    final initialToken = c.inviteInfo == null
        ? ''
        : '${c.inviteInfo!['token'] ?? ''}';
    _inviteToken = TextEditingController(text: initialToken);
    _invUser = TextEditingController();
    _invName = TextEditingController();
    _invPass = TextEditingController();
    _invPass2 = TextEditingController();
    _tab = c.inviteInfo != null ? 2 : 0;
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && c.retryAfterSeconds > 0) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _loginUser.dispose();
    _loginPass.dispose();
    _pubUser.dispose();
    _pubName.dispose();
    _pubPass.dispose();
    _pubPass2.dispose();
    _inviteToken.dispose();
    _invUser.dispose();
    _invName.dispose();
    _invPass.dispose();
    _invPass2.dispose();
    super.dispose();
  }

  String _extractToken(String raw) {
    final text = raw.trim();
    final match = RegExp(r'(?:register|invite)/([^/?#\s]+)').firstMatch(text);
    if (match != null) return Uri.decodeComponent(match.group(1)!);
    final uri = Uri.tryParse(text);
    if (uri != null && uri.pathSegments.isNotEmpty && !text.contains(' ')) {
      return uri.pathSegments.last;
    }
    return text;
  }

  Future<void> _run(Future<bool> Function() action) async {
    if (widget.controller.authBusy) return;
    setState(() => _localError = '');
    try {
      await action();
    } catch (e) {
      if (mounted) setState(() => _localError = '$e');
    } finally {
      if (mounted) setState(() {});
    }
  }

  void _login() {
    final u = _loginUser.text.trim();
    final p = _loginPass.text;
    if (u.isEmpty || p.isEmpty) {
      setState(() => _localError = '请输入用户名和密码');
      return;
    }
    widget.controller.clearAuthError();
    _run(() => widget.controller.login(u, p, rememberMe: _rememberMe));
  }

  String? _validateRegister(
    TextEditingController user,
    TextEditingController name,
    TextEditingController pass,
    TextEditingController pass2,
  ) {
    if (user.text.trim().isEmpty) return '请输入用户名';
    if (name.text.trim().isEmpty) return '请输入显示名称';
    if (pass.text.isEmpty) return '请输入密码';
    if (pass.text.length < 6 || pass.text.length > 128) {
      return '密码长度需为 6-128 个字符';
    }
    if (pass2.text.isEmpty) return '请再次输入密码以确认';
    if (pass.text != pass2.text) return '两次输入的密码不一致';
    return null;
  }

  void _registerPublic() {
    final err = _validateRegister(_pubUser, _pubName, _pubPass, _pubPass2);
    if (err != null) {
      setState(() => _localError = err);
      return;
    }
    widget.controller.clearAuthError();
    _run(
      () => widget.controller.registerPublic(
        _pubUser.text.trim(),
        _pubPass.text,
        _pubName.text.trim(),
      ),
    );
  }

  Future<void> _checkInvite() async {
    final token = _extractToken(_inviteToken.text);
    if (token.isEmpty) {
      setState(() => _localError = '请输入邀请链接或邀请 token');
      return;
    }
    setState(() {
      _inviteChecking = true;
      _localError = '';
    });
    try {
      await widget.controller.checkInvite(token);
    } catch (e) {
      if (mounted) setState(() => _localError = '$e');
    } finally {
      if (mounted) setState(() => _inviteChecking = false);
    }
  }

  void _registerInvite() {
    final token = _extractToken(_inviteToken.text);
    if (token.isEmpty) {
      setState(() => _localError = '请输入邀请链接或邀请 token');
      return;
    }
    final err = _validateRegister(_invUser, _invName, _invPass, _invPass2);
    if (err != null) {
      setState(() => _localError = err);
      return;
    }
    widget.controller.clearAuthError();
    _run(
      () => widget.controller.registerInvite(
        token,
        _invUser.text.trim(),
        _invPass.text,
        _invName.text.trim(),
      ),
    );
  }

  String _inviteNote(AppController c) {
    final info = c.inviteInfo;
    if (info == null) return '';
    final inv = info['invite'];
    final raw = inv is Map ? inv['note'] : info['note'];
    return '${raw ?? ''}'.trim();
  }

  InputDecoration _dec(FlatColors flat, String hint, {Widget? suffix}) {
    OutlineInputBorder border(Color color, [double width = 1]) =>
        OutlineInputBorder(
          borderRadius: BorderRadius.circular(11),
          borderSide: BorderSide(color: color, width: width),
        );
    return InputDecoration(
      hintText: hint,
      suffixIcon: suffix,
      suffixIconConstraints: const BoxConstraints(minWidth: 40, minHeight: 40),
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      border: border(flat.border),
      enabledBorder: border(flat.border),
      focusedBorder: border(flat.accent, 1.5),
      disabledBorder: border(flat.border),
      errorBorder: border(flat.danger),
      focusedErrorBorder: border(flat.danger, 1.5),
    );
  }

  Widget _input({
    required FlatColors flat,
    required TextEditingController controller,
    required String hint,
    bool enabled = true,
    bool obscure = false,
    Widget? suffix,
    TextInputAction? textInputAction,
    ValueChanged<String>? onSubmitted,
    Iterable<String>? autofillHints,
  }) {
    return SizedBox(
      height: 42,
      child: TextField(
        controller: controller,
        enabled: enabled,
        obscureText: obscure,
        textInputAction: textInputAction,
        onSubmitted: onSubmitted,
        autofillHints: autofillHints,
        style: TextStyle(fontSize: 14, color: flat.textPrimary),
        decoration: _dec(flat, hint, suffix: suffix),
      ),
    );
  }

  Widget _eye(bool obscure, VoidCallback onTap) => IconButton(
    tooltip: obscure ? '显示密码' : '隐藏密码',
    onPressed: onTap,
    padding: EdgeInsets.zero,
    iconSize: 18,
    visualDensity: VisualDensity.compact,
    constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
    icon: Icon(
      obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined,
    ),
  );

  Widget _blob(double size, Color color) => IgnorePointer(
    child: Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    ),
  );

  Widget _brand(FlatColors flat, int tab) {
    final c = widget.controller;
    final siteName = c.site.siteName.trim().isEmpty
        ? 'Edgechat'
        : c.site.siteName.trim();
    // Empty values and SVG icons fall back to the bundled brand logo, so always
    // render through ShellBrandMark.
    final siteIconUrl = shellSiteIconUrl(c, c.site.siteIconUrl);
    final kicker = tab == 1 ? '公开注册' : (tab == 2 ? '邀请注册' : '');
    final subtitle = tab == 0
        ? '登录后继续与团队协作，消息与进展一目了然。'
        : (tab == 1 ? '创建自己的账号，加入团队协作。' : '通过管理员生成的一次性注册链接创建自己的账号。');
    return Column(
      children: [
        Container(
          width: 62,
          height: 62,
          decoration: BoxDecoration(
            color: flat.accentSoft,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: flat.avatarRing),
          ),
          clipBehavior: Clip.antiAlias,
          alignment: Alignment.center,
          child: ShellBrandMark(
            iconUrl: siteIconUrl,
            fallbackName: siteName,
            size: 62,
            radius: 18,
            background: flat.accentSoft,
          ),
        ),
        if (kicker.isNotEmpty) ...[
          const SizedBox(height: 10),
          Container(
            height: 24,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: flat.accentSoft,
              borderRadius: BorderRadius.circular(999),
            ),
            alignment: Alignment.center,
            child: Text(
              kicker,
              style: TextStyle(
                color: flat.accent,
                fontSize: 12,
                fontWeight: FontWeight.w600,
                height: 1,
              ),
            ),
          ),
        ],
        const SizedBox(height: 8),
        Text(
          siteName,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: flat.textPrimary,
            fontSize: 23,
            fontWeight: FontWeight.w700,
            height: 1.3,
            letterSpacing: -0.2,
          ),
        ),
        const SizedBox(height: 6),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 320),
          child: Text(
            subtitle,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: flat.textMuted,
              fontSize: 13.5,
              height: 1.6,
            ),
          ),
        ),
      ],
    );
  }

  Widget _serverBar(FlatColors flat, AppController c) {
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 4, 4, 4),
      decoration: BoxDecoration(
        color: flat.bgSurface2,
        border: Border.all(color: flat.borderSubtle),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Icon(Icons.dns_outlined, size: 16, color: flat.textMuted),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              c.serverUrl ?? '',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: flat.textSecondary),
            ),
          ),
          const SizedBox(width: 6),
          UiButton(
            variant: UiButtonVariant.ghost,
            size: UiButtonSize.small,
            label: '切换服务器',
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) =>
                      ServerSetupPage(controller: c, isFirstSetup: false),
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _tabButton(
    FlatColors flat,
    int index,
    String label,
    IconData icon,
    bool active,
  ) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => setState(() {
          _tab = index;
          _localError = '';
        }),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          height: 34,
          decoration: BoxDecoration(
            color: active ? flat.bgSurface : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: active ? flat.border : Colors.transparent,
            ),
          ),
          alignment: Alignment.center,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 15,
                color: active ? flat.accent : flat.textSecondary,
              ),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: active ? flat.accent : flat.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _tabs(FlatColors flat, int active, bool allowPublic) {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: flat.bgInput,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: flat.borderSubtle),
      ),
      child: Row(
        children: [
          Expanded(
            child: _tabButton(flat, 0, '登录', Icons.login_outlined, active == 0),
          ),
          if (allowPublic)
            Expanded(
              child: _tabButton(
                flat,
                1,
                '公开注册',
                Icons.person_add_alt_1_outlined,
                active == 1,
              ),
            ),
          Expanded(
            child: _tabButton(
              flat,
              2,
              '邀请注册',
              Icons.link_outlined,
              active == 2,
            ),
          ),
        ],
      ),
    );
  }

  Widget _footer(FlatColors flat) {
    return Container(
      margin: const EdgeInsets.only(top: 20),
      padding: const EdgeInsets.only(top: 14),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: flat.borderSubtle)),
      ),
      alignment: Alignment.center,
      child: Text(
        'Edgechat · 团队沟通',
        style: TextStyle(fontSize: 12, color: flat.textMuted, height: 1.4),
      ),
    );
  }

  List<Widget> _loginFields(FlatColors flat, AppController c, String error) {
    final busy = c.authBusy;
    final retry = c.retryAfterSeconds;
    final allowPublic = c.site.allowPublicRegister;
    return [
      UiField(
        label: '用户名',
        labelSize: 12.5,
        child: _input(
          flat: flat,
          controller: _loginUser,
          hint: '输入用户名',
          enabled: !busy,
          textInputAction: TextInputAction.next,
          autofillHints: const [AutofillHints.username],
        ),
      ),
      const SizedBox(height: 14),
      UiField(
        label: '密码',
        labelSize: 12.5,
        child: _input(
          flat: flat,
          controller: _loginPass,
          hint: '输入密码',
          enabled: !busy,
          obscure: _obscureLogin,
          textInputAction: TextInputAction.done,
          autofillHints: const [AutofillHints.password],
          onSubmitted: (_) {
            if (!busy && retry <= 0) _login();
          },
          suffix: _eye(
            _obscureLogin,
            () => setState(() => _obscureLogin = !_obscureLogin),
          ),
        ),
      ),
      if (error.isNotEmpty) ...[const SizedBox(height: 14), UiErrorText(error)],
      if (retry > 0) ...[
        const SizedBox(height: 10),
        UiErrorText('请在 $retry 秒后重试'),
      ],
      const SizedBox(height: 14),
      Align(
        alignment: Alignment.centerLeft,
        child: Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            TextButton(
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                minimumSize: const Size(0, 32),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: busy
                  ? null
                  : () => setState(() {
                      _tab = 2;
                      _localError = '';
                    }),
              child: const Text('使用邀请链接注册'),
            ),
          ],
        ),
      ),
      const SizedBox(height: 2),
      Align(
        alignment: Alignment.centerLeft,
        child: MouseRegion(
          cursor: busy ? SystemMouseCursors.basic : SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: busy
                ? null
                : () => setState(() => _rememberMe = !_rememberMe),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 24,
                    height: 24,
                    child: Checkbox(
                      value: _rememberMe,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      visualDensity: VisualDensity.compact,
                      onChanged: busy
                          ? null
                          : (v) => setState(() => _rememberMe = v ?? false),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    '保持我的登录状态',
                    style: TextStyle(
                      fontSize: 13,
                      color: busy ? flat.textMuted : flat.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      const SizedBox(height: 10),
      UiButton(
        label: busy ? '登录中…' : '登录',
        expanded: true,
        height: 42,
        borderRadius: 11,
        fontSize: 14.5,
        loading: busy,
        onPressed: (busy || retry > 0) ? null : _login,
      ),
      if (allowPublic) ...[
        const SizedBox(height: 14),
        UiButton(
          label: '注册账号',
          variant: UiButtonVariant.secondary,
          expanded: true,
          height: 42,
          borderRadius: 11,
          fontSize: 14.5,
          onPressed: busy
              ? null
              : () => setState(() {
                  _tab = 1;
                  _localError = '';
                }),
        ),
      ],
    ];
  }

  List<Widget> _registerFields({
    required FlatColors flat,
    required AppController c,
    required String error,
    required TextEditingController user,
    required TextEditingController name,
    required TextEditingController pass,
    required TextEditingController pass2,
    required bool obscurePass,
    required bool obscurePass2,
    required VoidCallback togglePass,
    required VoidCallback togglePass2,
    required VoidCallback onSubmit,
    required String submitLabel,
  }) {
    final busy = c.authBusy || c.retryAfterSeconds > 0;
    return [
      UiField(
        label: '用户名',
        labelSize: 12.5,
        child: _input(
          flat: flat,
          controller: user,
          hint: '登录用户名',
          enabled: !c.authBusy,
          textInputAction: TextInputAction.next,
          autofillHints: const [AutofillHints.username],
        ),
      ),
      const SizedBox(height: 14),
      UiField(
        label: '显示名称',
        labelSize: 12.5,
        child: _input(
          flat: flat,
          controller: name,
          hint: '聊天中显示的名称',
          enabled: !c.authBusy,
          textInputAction: TextInputAction.next,
          autofillHints: const [AutofillHints.nickname],
        ),
      ),
      const SizedBox(height: 14),
      UiField(
        label: '密码',
        labelSize: 12.5,
        child: _input(
          flat: flat,
          controller: pass,
          hint: '设置登录密码（6-128 位）',
          enabled: !c.authBusy,
          obscure: obscurePass,
          textInputAction: TextInputAction.next,
          autofillHints: const [AutofillHints.newPassword],
          suffix: _eye(obscurePass, togglePass),
        ),
      ),
      const SizedBox(height: 14),
      UiField(
        label: '确认密码',
        labelSize: 12.5,
        child: _input(
          flat: flat,
          controller: pass2,
          hint: '再次输入密码',
          enabled: !c.authBusy,
          obscure: obscurePass2,
          textInputAction: TextInputAction.done,
          autofillHints: const [AutofillHints.newPassword],
          onSubmitted: (_) {
            if (!busy) onSubmit();
          },
          suffix: _eye(obscurePass2, togglePass2),
        ),
      ),
      if (error.isNotEmpty) ...[const SizedBox(height: 14), UiErrorText(error)],
      if (c.retryAfterSeconds > 0) ...[
        const SizedBox(height: 10),
        UiErrorText('请在 ${c.retryAfterSeconds} 秒后重试'),
      ],
      const SizedBox(height: 14),
      UiButton(
        label: submitLabel,
        expanded: true,
        height: 42,
        borderRadius: 11,
        fontSize: 14.5,
        loading: c.authBusy,
        onPressed: busy ? null : onSubmit,
      ),
    ];
  }

  List<Widget> _publicFields(FlatColors flat, AppController c, String error) {
    return _registerFields(
      flat: flat,
      c: c,
      error: error,
      user: _pubUser,
      name: _pubName,
      pass: _pubPass,
      pass2: _pubPass2,
      obscurePass: _obscurePub,
      obscurePass2: _obscurePub2,
      togglePass: () => setState(() => _obscurePub = !_obscurePub),
      togglePass2: () => setState(() => _obscurePub2 = !_obscurePub2),
      onSubmit: _registerPublic,
      submitLabel: c.authBusy ? '注册中…' : '完成注册',
    );
  }

  List<Widget> _inviteFields(FlatColors flat, AppController c, String error) {
    final note = _inviteNote(c);
    final inviteError = c.inviteError?.trim() ?? '';
    return [
      UiField(
        label: '邀请链接或 token',
        labelSize: 12.5,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: _input(
                flat: flat,
                controller: _inviteToken,
                hint: '粘贴邀请链接或邀请 token',
                enabled: !c.authBusy && !_inviteChecking,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _checkInvite(),
              ),
            ),
            const SizedBox(width: 8),
            UiButton(
              label: '校验',
              variant: UiButtonVariant.secondary,
              height: 42,
              borderRadius: 11,
              fontSize: 13.5,
              loading: _inviteChecking,
              onPressed: _inviteChecking ? null : _checkInvite,
            ),
          ],
        ),
      ),
      if (inviteError.isNotEmpty) ...[
        const SizedBox(height: 12),
        UiErrorText(inviteError),
      ],
      if (note.isNotEmpty) ...[
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: flat.bgSurface2,
            border: Border(left: BorderSide(color: flat.accent, width: 3)),
            borderRadius: const BorderRadius.horizontal(
              right: Radius.circular(10),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '邀请说明',
                style: TextStyle(fontSize: 12, color: flat.textMuted),
              ),
              const SizedBox(height: 3),
              Text(
                note,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.55,
                  fontWeight: FontWeight.w500,
                  color: flat.textPrimary,
                ),
              ),
            ],
          ),
        ),
      ],
      const SizedBox(height: 14),
      ..._registerFields(
        flat: flat,
        c: c,
        error: error,
        user: _invUser,
        name: _invName,
        pass: _invPass,
        pass2: _invPass2,
        obscurePass: _obscureInv,
        obscurePass2: _obscureInv2,
        togglePass: () => setState(() => _obscureInv = !_obscureInv),
        togglePass2: () => setState(() => _obscureInv2 = !_obscureInv2),
        onSubmit: _registerInvite,
        submitLabel: c.authBusy ? '注册中…' : '完成注册',
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final flat = FlatColors.of(context);
    return Scaffold(
      backgroundColor: flat.bgApp,
      body: Stack(
        children: [
          Positioned(top: -150, left: -130, child: _blob(360, flat.accentSoft)),
          Positioned(
            right: -170,
            bottom: -190,
            child: _blob(420, flat.violetSoft),
          ),
          SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 28,
                ),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 424),
                  child: AnimatedBuilder(
                    animation: c,
                    builder: (context, _) {
                      final allowPublic = c.site.allowPublicRegister;
                      final effectiveTab = (!allowPublic && _tab == 1)
                          ? 0
                          : _tab;
                      final error = _localError.isNotEmpty
                          ? _localError
                          : (c.authError ?? '');
                      return Container(
                        width: double.infinity,
                        padding: const EdgeInsets.fromLTRB(28, 32, 28, 22),
                        decoration: BoxDecoration(
                          color: flat.bgSurface,
                          border: Border.all(color: flat.border),
                          borderRadius: BorderRadius.circular(20),
                          boxShadow: [
                            BoxShadow(
                              color: flat.shadowFloat,
                              blurRadius: 20,
                              offset: const Offset(0, 6),
                            ),
                          ],
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _brand(flat, effectiveTab),
                            const SizedBox(height: 18),
                            _serverBar(flat, c),
                            const SizedBox(height: 16),
                            _tabs(flat, effectiveTab, allowPublic),
                            const SizedBox(height: 18),
                            if (effectiveTab == 0)
                              ..._loginFields(flat, c, error)
                            else if (effectiveTab == 1)
                              ..._publicFields(flat, c, error)
                            else
                              ..._inviteFields(flat, c, error),
                            _footer(flat),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
