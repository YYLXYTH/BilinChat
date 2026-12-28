import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../core/models.dart';
import '../../state/app_controller.dart';
import '../common_widgets.dart';
import '../theme.dart';
import 'shell_widgets.dart';

/// Port of components/chat/GroupEditorModal.vue: edit group name, description,
/// avatar and announcement in one modal.
class GroupEditorModal extends StatefulWidget {
  const GroupEditorModal({
    super.key,
    required this.controller,
    required this.room,
  });

  final AppController controller;
  final Room room;

  static Future<bool?> show(
    BuildContext context,
    AppController controller,
    Room room,
  ) {
    return showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => GroupEditorModal(controller: controller, room: room),
    );
  }

  @override
  State<GroupEditorModal> createState() => _GroupEditorModalState();
}

class _GroupEditorModalState extends State<GroupEditorModal> {
  late final TextEditingController _nameCtrl =
      TextEditingController(text: widget.room.name);
  late final TextEditingController _descCtrl =
      TextEditingController(text: widget.room.description);
  late final TextEditingController _announceCtrl =
      TextEditingController(text: widget.room.announcement);

  String? _avatarKey;
  String _avatarPreview = '';
  bool _busy = false;
  bool _uploading = false;
  String _error = '';

  @override
  void dispose() {
    _nameCtrl.dispose();
    _descCtrl.dispose();
    _announceCtrl.dispose();
    super.dispose();
  }

  void _close() {
    if (_busy) return;
    Navigator.of(context).pop(false);
  }

  Future<void> _pickAvatar() async {
    if (_busy || _uploading) return;
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.image,
        withData: false,
        allowedExtensions: const ['jpg', 'jpeg', 'png', 'gif', 'webp'],
      );
      if (result == null || result.files.isEmpty || !mounted) return;
      final file = result.files.first;
      final path = file.path;
      if (path == null || path.isEmpty) return;
      setState(() {
        _uploading = true;
        _error = '';
      });
      final att = await widget.controller.uploadAttachment(
        path,
        file.name,
        purpose: 'avatar',
      );
      if (!mounted) return;
      if (att != null) {
        setState(() {
          _avatarKey = att.key;
          _avatarPreview = shellAbsUrl(
            widget.controller,
            att.url.isNotEmpty
                ? att.url
                : (att.key.isNotEmpty ? '/files/${att.key}' : ''),
          );
        });
      } else {
        setState(() => _error = '头像上传失败，请稍后重试。');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _error = shellErrText(e, fallback: '头像上传失败'));
      }
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  Future<void> _save() async {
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
      await widget.controller.editChannel(
        widget.room.id,
        name: name,
        description: _descCtrl.text.trim(),
        avatarKey: _avatarKey,
      );
      final nextAnnouncement = _announceCtrl.text.trim();
      if (nextAnnouncement != widget.room.announcement.trim()) {
        await widget.controller.updateAnnouncement(
          widget.room,
          nextAnnouncement,
        );
      }
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = shellErrText(e, fallback: '保存群资料失败');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final room = widget.room;
    final canEditAnnouncement = widget.controller.activeCanModerate ||
        room.canManage ||
        room.myRole == 'owner' ||
        room.myRole == 'admin';
    final previewUrl = _avatarPreview.isNotEmpty
        ? _avatarPreview
        : shellAbsUrl(widget.controller, room.avatarUrl);
    final fallback = _nameCtrl.text.trim().isNotEmpty
        ? _nameCtrl.text.trim()
        : (room.name.isNotEmpty ? room.name : '群');

    return ShellModalFrame(
      title: '编辑群资料',
      width: 480,
      onClose: _busy ? null : _close,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              UiAvatar.size(
                fallback,
                src: previewUrl,
                size: 62,
                radius: 16,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    UiButton(
                      label: _uploading
                          ? '上传中…'
                          : (_avatarKey != null ? '更换群头像' : '上传群头像'),
                      icon: Icons.add_photo_alternate_outlined,
                      variant: UiButtonVariant.secondary,
                      size: UiButtonSize.small,
                      loading: _uploading,
                      onPressed: _busy || _uploading ? null : _pickAvatar,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '建议使用正方形图片，支持 JPG、PNG、GIF、WebP。',
                      style: TextStyle(
                        fontSize: 11.5,
                        height: 1.5,
                        color: c.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          _EditorField(
            label: '群组名称',
            counter: '${_nameCtrl.text.length}/60',
            child: TextField(
              controller: _nameCtrl,
              enabled: !_busy,
              maxLength: 60,
              onChanged: (_) => setState(() {}),
              style: TextStyle(fontSize: 13.5, color: c.textPrimary),
              decoration: _editorDecoration(c, '输入群组名称'),
            ),
          ),
          const SizedBox(height: 12),
          _EditorField(
            label: '群简介',
            counter: '${_descCtrl.text.length}/500',
            child: TextField(
              controller: _descCtrl,
              enabled: !_busy,
              maxLength: 500,
              minLines: 2,
              maxLines: 4,
              onChanged: (_) => setState(() {}),
              style: TextStyle(
                fontSize: 13.5,
                height: 1.5,
                color: c.textPrimary,
              ),
              decoration: _editorDecoration(c, '介绍一下这个群组'),
            ),
          ),
          const SizedBox(height: 12),
          _EditorField(
            label: canEditAnnouncement ? '群公告' : '群公告（仅群主或管理员可编辑）',
            counter: '${_announceCtrl.text.length}/2000',
            child: TextField(
              controller: _announceCtrl,
              enabled: !_busy && canEditAnnouncement,
              maxLength: 2000,
              minLines: 3,
              maxLines: 6,
              onChanged: (_) => setState(() {}),
              style: TextStyle(
                fontSize: 13.5,
                height: 1.55,
                color: c.textPrimary,
              ),
              decoration: _editorDecoration(
                c,
                '填写新公告，留空则清空最新公告（历史公告会保留）',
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
            label: _busy ? '保存中…' : '保存',
            loading: _busy,
            onPressed: _busy || _uploading ? null : _save,
          ),
        ],
      ),
    );
  }
}

class _EditorField extends StatelessWidget {
  const _EditorField({
    required this.label,
    required this.child,
    this.counter,
  });

  final String label;
  final Widget child;
  final String? counter;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: c.textSecondary,
                ),
              ),
            ),
            if (counter != null)
              Text(
                counter!,
                style: TextStyle(fontSize: 11, color: c.textMuted),
              ),
          ],
        ),
        const SizedBox(height: 5),
        child,
      ],
    );
  }
}

InputDecoration _editorDecoration(FlatColors c, String hint) {
  final border = OutlineInputBorder(
    borderRadius: BorderRadius.circular(10),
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
      borderRadius: BorderRadius.circular(10),
      borderSide: BorderSide(color: c.accent, width: 1.4),
    ),
  );
}
