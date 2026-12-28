import 'package:flutter/material.dart';

import '../../core/models.dart';
import '../../state/app_controller.dart';
import '../common_widgets.dart';
import '../theme.dart';
import 'shell_widgets.dart';

/// Port of the "创建群组" modal from ConversationSidebar.vue.
class CreateGroupDialog extends StatefulWidget {
  const CreateGroupDialog({
    super.key,
    required this.controller,
    this.onClose,
  });

  final AppController controller;
  final VoidCallback? onClose;

  static Future<Room?> show(BuildContext context, AppController controller) {
    return showDialog<Room>(
      context: context,
      builder: (_) => CreateGroupDialog(controller: controller),
    );
  }

  @override
  State<CreateGroupDialog> createState() => _CreateGroupDialogState();
}

class _CreateGroupDialogState extends State<CreateGroupDialog> {
  final TextEditingController _nameCtrl = TextEditingController();
  final TextEditingController _descCtrl = TextEditingController();
  String _kind = 'public';
  final Set<int> _selectedIds = <int>{};
  bool _busy = false;
  String _error = '';

  @override
  void dispose() {
    _nameCtrl.dispose();
    _descCtrl.dispose();
    super.dispose();
  }

  void _close() {
    if (_busy) return;
    if (widget.onClose != null) {
      widget.onClose!();
    }
    Navigator.of(context).maybePop();
  }

  List<UserInfo> _candidates() {
    final selfId = widget.controller.session?.userId ?? 0;
    return widget.controller.users.where((u) => u.id != selfId).toList();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) {
      setState(() => _error = '请填写群组名称。');
      return;
    }
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      final room = await widget.controller.createGroup(
        name: name,
        description: _descCtrl.text.trim(),
        kind: _kind,
        memberIds: _selectedIds.toList(),
      );
      if (!mounted) return;
      if (room != null) {
        Navigator.of(context).pop(room);
      } else {
        setState(() {
          _busy = false;
          _error = '创建群组失败，请稍后重试。';
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = shellErrText(e, fallback: '创建群组失败，请稍后重试');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final candidates = _candidates();
    final canSubmit = !_busy && _nameCtrl.text.trim().isNotEmpty;
    return ShellModalFrame(
      title: '创建群组',
      width: 520,
      onClose: _busy ? null : _close,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _DialogField(
            label: '群组名称',
            child: TextField(
              controller: _nameCtrl,
              enabled: !_busy,
              maxLength: 60,
              autofocus: true,
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) {
                if (canSubmit) _submit();
              },
              style: TextStyle(fontSize: 13.5, color: c.textPrimary),
              decoration: _inputDecoration(c, '例如：设计讨论组'),
            ),
          ),
          const SizedBox(height: 14),
          _DialogField(
            label: '描述（选填）',
            child: TextField(
              controller: _descCtrl,
              enabled: !_busy,
              maxLength: 500,
              minLines: 2,
              maxLines: 3,
              style: TextStyle(fontSize: 13.5, color: c.textPrimary, height: 1.45),
              decoration: _inputDecoration(c, '这个群组用来讨论什么'),
            ),
          ),
          const SizedBox(height: 14),
          _DialogField(
            label: '可见性',
            child: Column(
              children: [
                _VisibilityOption(
                  selected: _kind == 'public',
                  title: '公开群组',
                  description: '所有成员可见，可自行加入',
                  onTap: _busy ? null : () => setState(() => _kind = 'public'),
                ),
                const SizedBox(height: 8),
                _VisibilityOption(
                  selected: _kind == 'private',
                  title: '私有群组',
                  description: '仅受邀成员可见',
                  onTap: _busy ? null : () => setState(() => _kind = 'private'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          _DialogField(
            label: '初始成员',
            child: candidates.isEmpty
                ? Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      '暂无其他可邀请的成员，创建后可在群组中添加。',
                      style: TextStyle(fontSize: 12.5, height: 1.5, color: c.textMuted),
                    ),
                  )
                : Container(
                    constraints: const BoxConstraints(maxHeight: 176),
                    decoration: BoxDecoration(
                      color: c.bgSurface,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: c.border),
                    ),
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(5),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final user in candidates)
                            _MemberCheckRow(
                              user: user,
                              checked: _selectedIds.contains(user.id),
                              onToggle: _busy
                                  ? null
                                  : () => setState(() {
                                        if (!_selectedIds.add(user.id)) {
                                          _selectedIds.remove(user.id);
                                        }
                                      }),
                            ),
                        ],
                      ),
                    ),
                  ),
          ),
          if (_error.isNotEmpty) ...[
            const SizedBox(height: 12),
            UiErrorText(_error),
          ],
        ],
      ),
      footer: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          UiButton(
            label: '取消',
            variant: UiButtonVariant.secondary,
            onPressed: _busy ? null : _close,
          ),
          const SizedBox(width: 8),
          UiButton(
            label: _busy ? '创建中…' : '创建群组',
            loading: _busy,
            onPressed: canSubmit ? _submit : null,
          ),
        ],
      ),
    );
  }
}

/// Port of the "发起私信" modal from ConversationSidebar.vue.
class StartDmDialog extends StatefulWidget {
  const StartDmDialog({
    super.key,
    required this.controller,
    this.onClose,
  });

  final AppController controller;
  final VoidCallback? onClose;

  static Future<Room?> show(BuildContext context, AppController controller) {
    return showDialog<Room>(
      context: context,
      builder: (_) => StartDmDialog(controller: controller),
    );
  }

  @override
  State<StartDmDialog> createState() => _StartDmDialogState();
}

class _StartDmDialogState extends State<StartDmDialog> {
  final TextEditingController _queryCtrl = TextEditingController();
  String _busyUserIdKey = '';
  String _error = '';

  bool get _busy => _busyUserIdKey.isNotEmpty;

  @override
  void dispose() {
    _queryCtrl.dispose();
    super.dispose();
  }

  void _close() {
    if (_busy) return;
    if (widget.onClose != null) {
      widget.onClose!();
    }
    Navigator.of(context).maybePop();
  }

  List<UserInfo> _users() {
    final q = _queryCtrl.text.trim().toLowerCase();
    final selfId = widget.controller.session?.userId ?? 0;
    return widget.controller.users.where((u) {
      if (u.id == selfId) return false;
      if (q.isEmpty) return true;
      return '${u.displayName} ${u.username}'.toLowerCase().contains(q);
    }).toList();
  }

  Room? _existingDm(int userId) {
    for (final r in widget.controller.rooms) {
      if (r.kind == 'dm' && r.otherUser?.id == userId) return r;
    }
    return null;
  }

  Future<void> _open(UserInfo user) async {
    if (_busy) return;
    final existing = _existingDm(user.id);
    if (existing != null) {
      Navigator.of(context).pop(existing);
      return;
    }
    setState(() {
      _busyUserIdKey = '${user.id}';
      _error = '';
    });
    try {
      final room = await widget.controller.openDm(user.id);
      if (!mounted) return;
      if (room != null) {
        Navigator.of(context).pop(room);
      } else {
        setState(() {
          _busyUserIdKey = '';
          _error = '无法打开私信会话，请稍后重试。';
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busyUserIdKey = '';
        _error = shellErrText(e, fallback: '发起私信失败');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final users = _users();
    return ShellModalFrame(
      title: '发起私信',
      width: 420,
      onClose: _busy ? null : _close,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _DialogField(
            label: '选择联系人',
            child: ShellSearchField(
              controller: _queryCtrl,
              hint: '搜索姓名或用户名',
              autofocus: true,
              showClear: _queryCtrl.text.isNotEmpty,
              onClear: () {
                _queryCtrl.clear();
                setState(() {});
              },
              onChanged: (_) => setState(() {}),
            ),
          ),
          const SizedBox(height: 10),
          if (users.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 18),
              child: Text(
                widget.controller.users.length <= 1
                    ? '暂无其他用户。'
                    : '没有匹配的用户。',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12.5, color: c.textMuted),
              ),
            )
          else
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 300),
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final user in users)
                      _DmUserRow(
                        controller: widget.controller,
                        user: user,
                        hasExistingDm: _existingDm(user.id) != null,
                        busy: _busyUserIdKey == '${user.id}',
                        disabled: _busy,
                        onTap: () => _open(user),
                      ),
                  ],
                ),
              ),
            ),
          if (_error.isNotEmpty) ...[
            const SizedBox(height: 12),
            UiErrorText(_error),
          ],
        ],
      ),
    );
  }
}

class _DialogField extends StatelessWidget {
  const _DialogField({required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color: c.textSecondary,
          ),
        ),
        const SizedBox(height: 5),
        child,
      ],
    );
  }
}

InputDecoration _inputDecoration(FlatColors c, String hint) {
  final border = OutlineInputBorder(
    borderRadius: BorderRadius.circular(9),
    borderSide: BorderSide(color: c.border),
  );
  return InputDecoration(
    hintText: hint,
    hintStyle: TextStyle(fontSize: 13.5, color: c.textMuted),
    counterText: '',
    filled: true,
    fillColor: c.bgInput,
    isDense: true,
    contentPadding: const EdgeInsets.symmetric(horizontal: 11, vertical: 10),
    border: border,
    enabledBorder: border,
    disabledBorder: border,
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(9),
      borderSide: BorderSide(color: c.accent, width: 1.4),
    ),
  );
}

class _VisibilityOption extends StatelessWidget {
  const _VisibilityOption({
    required this.selected,
    required this.title,
    required this.description,
    required this.onTap,
  });

  final bool selected;
  final String title;
  final String description;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return MouseRegion(
      cursor: onTap == null ? SystemMouseCursors.basic : SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          decoration: BoxDecoration(
            color: selected ? c.accentSoft : c.bgSurface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: selected ? c.accent : c.border, width: 1),
          ),
          child: Row(
            children: [
              Icon(
                selected
                    ? Icons.radio_button_checked
                    : Icons.radio_button_unchecked,
                size: 18,
                color: selected ? c.accent : c.textMuted,
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: selected ? c.accent : c.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      description,
                      style: TextStyle(fontSize: 11.5, color: c.textMuted),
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
}

class _MemberCheckRow extends StatelessWidget {
  const _MemberCheckRow({
    required this.user,
    required this.checked,
    required this.onToggle,
  });

  final UserInfo user;
  final bool checked;
  final VoidCallback? onToggle;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final name = user.displayName.isNotEmpty ? user.displayName : user.username;
    return InkWell(
      onTap: onToggle,
      borderRadius: BorderRadius.circular(7),
      hoverColor: c.bgHover,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
        decoration: BoxDecoration(
          color: checked ? c.accentSoft : Colors.transparent,
          borderRadius: BorderRadius.circular(7),
        ),
        child: Row(
          children: [
            SizedBox(
              width: 24,
              height: 24,
              child: Checkbox(
                value: checked,
                onChanged: onToggle == null ? null : (_) => onToggle!(),
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
            const SizedBox(width: 7),
            Expanded(
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: checked ? c.accent : c.textPrimary,
                ),
              ),
            ),
            const SizedBox(width: 6),
            Text(
              '@${user.username}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11.5, color: c.textMuted),
            ),
          ],
        ),
      ),
    );
  }
}

class _DmUserRow extends StatefulWidget {
  const _DmUserRow({
    required this.controller,
    required this.user,
    required this.hasExistingDm,
    required this.busy,
    required this.disabled,
    required this.onTap,
  });

  final AppController controller;
  final UserInfo user;
  final bool hasExistingDm;
  final bool busy;
  final bool disabled;
  final VoidCallback onTap;

  @override
  State<_DmUserRow> createState() => _DmUserRowState();
}

class _DmUserRowState extends State<_DmUserRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final user = widget.user;
    final name = user.displayName.isNotEmpty ? user.displayName : user.username;
    return MouseRegion(
      cursor: widget.disabled
          ? SystemMouseCursors.basic
          : SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.disabled ? null : widget.onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          decoration: BoxDecoration(
            color: _hover && !widget.disabled ? c.bgHover : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            children: [
              UiAvatar.size(
                name,
                src: shellAbsUrl(widget.controller, user.avatarUrl),
                size: 32,
                radius: 9,
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: c.textPrimary,
                        height: 1.3,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      '@${user.username}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: c.textMuted,
                        height: 1.3,
                      ),
                    ),
                  ],
                ),
              ),
              if (widget.busy)
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2, color: c.accent),
                )
              else if (widget.hasExistingDm)
                Text(
                  '已有私信',
                  style: TextStyle(fontSize: 11, color: c.textMuted),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
