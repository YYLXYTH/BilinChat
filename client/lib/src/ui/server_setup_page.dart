import 'package:flutter/material.dart';

import '../state/app_controller.dart';
import 'common_widgets.dart';
import 'theme.dart';

class ServerSetupPage extends StatefulWidget {
  const ServerSetupPage({
    super.key,
    required this.controller,
    this.isFirstSetup = true,
  });

  final AppController controller;
  final bool isFirstSetup;

  @override
  State<ServerSetupPage> createState() => _ServerSetupPageState();
}

class _ServerSetupPageState extends State<ServerSetupPage> {
  late final TextEditingController _urlController;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _urlController = TextEditingController(
      text: widget.isFirstSetup ? '' : (widget.controller.serverUrl ?? ''),
    );
  }

  @override
  void dispose() {
    _urlController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final text = _urlController.text.trim();
    if (text.isEmpty || _busy) return;
    if (!widget.isFirstSetup) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('切换服务器'),
          content: const Text('切换服务器将清除当前登录状态、本地消息缓存与同步进度（保留本机设备 ID），确定切换吗？'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('确定切换'),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
    }
    setState(() => _busy = true);
    try {
      final ok = widget.isFirstSetup
          ? await widget.controller.saveServerUrl(text)
          : await widget.controller.switchServer(text);
      if (!mounted) return;
      if (ok && Navigator.canPop(context)) {
        Navigator.pop(context);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('操作失败：$e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _blob(double size, Color color) => IgnorePointer(
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final flat = FlatColors.of(context);
    final rawSiteName = widget.controller.site.siteName.trim();
    final siteName = rawSiteName.isEmpty ? 'BilinChat' : rawSiteName;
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
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 28),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 480),
                  child: AnimatedBuilder(
                    animation: widget.controller,
                    builder: (context, _) {
                      final error = widget.controller.serverUrlError ?? '';
                      return Container(
                        width: double.infinity,
                        padding: const EdgeInsets.fromLTRB(28, 24, 28, 24),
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
                            if (!widget.isFirstSetup) ...[
                              Align(
                                alignment: Alignment.centerLeft,
                                child: UiButton(
                                  variant: UiButtonVariant.ghost,
                                  size: UiButtonSize.small,
                                  icon: Icons.arrow_back,
                                  label: '返回',
                                  onPressed: _busy
                                      ? null
                                      : () => Navigator.pop(context),
                                ),
                              ),
                              const SizedBox(height: 12),
                            ],
                            Column(
                              children: [
                                Container(
                                  width: 58,
                                  height: 58,
                                  decoration: BoxDecoration(
                                    color: flat.accentSoft,
                                    borderRadius: BorderRadius.circular(17),
                                    border:
                                        Border.all(color: flat.avatarRing),
                                  ),
                                  alignment: Alignment.center,
                                  child: Icon(
                                    Icons.dns_outlined,
                                    size: 26,
                                    color: flat.accent,
                                  ),
                                ),
                                const SizedBox(height: 10),
                                Container(
                                  height: 24,
                                  padding:
                                      const EdgeInsets.symmetric(horizontal: 10),
                                  decoration: BoxDecoration(
                                    color: flat.accentSoft,
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  alignment: Alignment.center,
                                  child: Text(
                                    '服务器设置',
                                    style: TextStyle(
                                      color: flat.accent,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      height: 1,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  '设置服务器',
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
                                Text(
                                  '请输入 $siteName 的 Web 访问地址，例如 https://chat.example.com 或本地调试 http://127.0.0.1:8799',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: flat.textMuted,
                                    fontSize: 13.5,
                                    height: 1.6,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 22),
                            UiField(
                              label: '服务器地址',
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(minHeight: 44),
                                child: TextField(
                                  controller: _urlController,
                                  enabled: !_busy,
                                  autofocus: true,
                                  keyboardType: TextInputType.url,
                                  textInputAction: TextInputAction.done,
                                  onSubmitted: (_) => _submit(),
                                  style: TextStyle(
                                    fontSize: 14,
                                    color: flat.textPrimary,
                                  ),
                                  decoration: InputDecoration(
                                    hintText: 'https://chat.example.com',
                                    prefixIcon: Icon(
                                      Icons.link,
                                      size: 18,
                                      color: flat.textMuted,
                                    ),
                                    prefixIconConstraints: const BoxConstraints(
                                      minWidth: 40,
                                      minHeight: 40,
                                    ),
                                    isDense: true,
                                    contentPadding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 12,
                                    ),
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(11),
                                      borderSide:
                                          BorderSide(color: flat.border),
                                    ),
                                    enabledBorder: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(11),
                                      borderSide:
                                          BorderSide(color: flat.border),
                                    ),
                                    focusedBorder: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(11),
                                      borderSide: BorderSide(
                                        color: flat.accent,
                                        width: 1.5,
                                      ),
                                    ),
                                    disabledBorder: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(11),
                                      borderSide:
                                          BorderSide(color: flat.border),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(height: 10),
                            Text(
                              '支持带或不带 https://，会自动去除末尾斜杠与多余路径。仅首次使用或主动切换服务器时需要设置。',
                              style: TextStyle(
                                fontSize: 12,
                                color: flat.textMuted,
                                height: 1.5,
                              ),
                            ),
                            if (error.isNotEmpty) ...[
                              const SizedBox(height: 14),
                              UiErrorText(error),
                            ],
                            const SizedBox(height: 22),
                            UiButton(
                              label: _busy
                                  ? '验证中…'
                                  : (widget.isFirstSetup
                                      ? '验证并继续'
                                      : '验证并切换服务器'),
                              expanded: true,
                              height: 44,
                              borderRadius: 11,
                              fontSize: 14.5,
                              loading: _busy,
                              onPressed: _busy ? null : _submit,
                            ),
                            Container(
                              margin: const EdgeInsets.only(top: 20),
                              padding: const EdgeInsets.only(top: 14),
                              decoration: BoxDecoration(
                                border: Border(
                                  top: BorderSide(color: flat.borderSubtle),
                                ),
                              ),
                              alignment: Alignment.center,
                              child: Text(
                                '$siteName · 团队沟通',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: flat.textMuted,
                                  height: 1.4,
                                ),
                              ),
                            ),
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
