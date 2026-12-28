import 'models.dart';

/// 待发送附件托盘中的单个条目状态。
enum PendingAttachmentStatus { uploading, ready, failed }

/// 用户选中的原始文件（校验通过后进入待发送托盘）。
class PendingFileInput {
  const PendingFileInput({
    required this.path,
    required this.name,
    required this.size,
    required this.mime,
  });

  final String path;
  final String name;
  final int size;
  final String mime;
}

/// 加入托盘的结果：成功入队的条目 + 被拒绝的原因（逐条）。
class PendingAttachmentAddResult {
  const PendingAttachmentAddResult({
    required this.added,
    required this.rejected,
  });

  final List<PendingAttachment> added;
  final List<String> rejected;

  bool get hasAdded => added.isNotEmpty;
}

/// 托盘中的一个附件：上传中 / 已就绪（服务端返回 Attachment）/ 上传失败。
class PendingAttachment {
  const PendingAttachment({
    required this.id,
    required this.roomKey,
    required this.name,
    required this.path,
    required this.size,
    required this.mime,
    this.status = PendingAttachmentStatus.uploading,
    this.attachment,
    this.progress,
    this.error,
  });

  final String id;
  final String roomKey;
  final String name;
  final String path;
  final int size;
  final String mime;
  final PendingAttachmentStatus status;

  /// 上传成功后的服务端附件信息（仅 [PendingAttachmentStatus.ready]）。
  final Attachment? attachment;

  /// 0..1 的上传进度；null 表示未知（显示不确定进度）。
  final double? progress;

  /// 上传失败原因（仅 [PendingAttachmentStatus.failed]）。
  final String? error;

  bool get isUploading => status == PendingAttachmentStatus.uploading;
  bool get isReady =>
      status == PendingAttachmentStatus.ready && attachment != null;
  bool get isFailed => status == PendingAttachmentStatus.failed;

  PendingAttachment copyWith({
    PendingAttachmentStatus? status,
    Attachment? attachment,
    double? progress,
    bool clearProgress = false,
    String? error,
    bool clearError = false,
  }) =>
      PendingAttachment(
        id: id,
        roomKey: roomKey,
        name: name,
        path: path,
        size: size,
        mime: mime,
        status: status ?? this.status,
        attachment: attachment ?? this.attachment,
        progress: clearProgress ? null : (progress ?? this.progress),
        error: clearError ? null : (error ?? this.error),
      );
}

/// 待发送附件托盘（只属于一个房间；切换房间 / 登出时清空）。
class PendingAttachmentsState {
  const PendingAttachmentsState({this.roomKey = '', this.items = const []});

  static const PendingAttachmentsState idle = PendingAttachmentsState();

  /// 托盘所属房间的 roomKey（`kind:id`）；空表示托盘为空。
  final String roomKey;
  final List<PendingAttachment> items;

  bool get isEmpty => items.isEmpty;
  bool get isNotEmpty => items.isNotEmpty;

  int get uploadingCount => items.where((e) => e.isUploading).length;
  bool get hasUploading => uploadingCount > 0;

  int get failedCount => items.where((e) => e.isFailed).length;
  bool get hasFailed => failedCount > 0;

  bool get allReady => items.isNotEmpty && items.every((e) => e.isReady);
  int get readyCount => items.where((e) => e.isReady).length;

  /// 是否仍可继续添加文件（上传中不再接受新选择）。
  bool get canAdd => !hasUploading;

  /// 发送前置条件（与具体房间无关的部分）：
  /// - 上传中：阻塞（提示“附件上传中…”）
  /// - 存在失败项：阻塞（需重试或移除）
  /// - 全部就绪：允许发送
  bool get canSendAttachments => isNotEmpty && allReady;
  bool get blockedByUpload => hasUploading;
  bool get blockedByFailure => !hasUploading && hasFailed;

  /// 针对某房间的视图：不属于该房间时视为空托盘。
  PendingAttachmentsState forRoom(String key) =>
      roomKey == key ? this : PendingAttachmentsState.idle;

  PendingAttachmentsState copyWith({
    String? roomKey,
    List<PendingAttachment>? items,
  }) {
    final nextItems = items ?? this.items;
    return PendingAttachmentsState(
      roomKey: nextItems.isEmpty ? '' : (roomKey ?? this.roomKey),
      items: List<PendingAttachment>.unmodifiable(nextItems),
    );
  }

  PendingAttachment? byId(String id) {
    for (final item in items) {
      if (item.id == id) return item;
    }
    return null;
  }

  // ---- Pure reducers -------------------------------------------------------

  PendingAttachmentsState added(String key, List<PendingAttachment> incoming) {
    if (incoming.isEmpty) return this;
    final base = roomKey == key ? items : const <PendingAttachment>[];
    return PendingAttachmentsState(
      roomKey: key,
      items: List<PendingAttachment>.unmodifiable(<PendingAttachment>[
        ...base,
        ...incoming,
      ]),
    );
  }

  PendingAttachmentsState updated(
    String id,
    PendingAttachment Function(PendingAttachment item) update,
  ) {
    var changed = false;
    final next = <PendingAttachment>[];
    for (final item in items) {
      if (item.id == id) {
        next.add(update(item));
        changed = true;
      } else {
        next.add(item);
      }
    }
    if (!changed) return this;
    return PendingAttachmentsState(
      roomKey: roomKey,
      items: List<PendingAttachment>.unmodifiable(next),
    );
  }

  PendingAttachmentsState removed(String id) {
    if (!items.any((e) => e.id == id)) return this;
    return copyWith(items: items.where((e) => e.id != id).toList());
  }

  /// 移除并返回第一个就绪项（按加入顺序），用于逐条发送。
  PendingAttachmentsState withoutFirstReady() {
    final idx = items.indexWhere((e) => e.isReady);
    if (idx < 0) return this;
    final next = <PendingAttachment>[...items]..removeAt(idx);
    return copyWith(items: next);
  }

  /// 只保留满足条件（例如仍为就绪）的条目。
  PendingAttachmentsState retaining(bool Function(PendingAttachment item) keep) {
    final next = items.where(keep).toList();
    if (next.length == items.length) return this;
    return copyWith(items: next);
  }

  /// 房间切换 / 登出时：把仍在进行的条目置为失败（防止迟到上传结果回填）。
  PendingAttachmentsState cancelled(String reason) {
    if (items.isEmpty) return PendingAttachmentsState.idle;
    final next = items.map((e) {
      if (e.isUploading) {
        return e.copyWith(
          status: PendingAttachmentStatus.failed,
          error: reason,
          clearProgress: true,
        );
      }
      return e;
    }).toList();
    return PendingAttachmentsState(roomKey: roomKey, items: next);
  }
}

/// 发送待发送附件的结果。
class PendingSendOutcome {
  const PendingSendOutcome({
    required this.sentCount,
    required this.total,
    this.error,
    this.skippedReason,
  });

  final int sentCount;
  final int total;

  /// 失败时的错误文本（可展示给用户）。
  final String? error;

  /// 未发送任何消息的原因：`uploading` / `failed` / `busy` / `empty` 等。
  final String? skippedReason;

  bool get allSent => total > 0 && sentCount == total && error == null;
  bool get anySent => sentCount > 0;
  bool get failed => error != null;
}

/// 附件大小的人类可读格式。
String formatPendingSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

/// 发送按钮被附件阻塞时的提示文案；可发送时返回空串。
String pendingSendBlockReason(PendingAttachmentsState state) {
  if (state.isNotEmpty && state.hasUploading) return '附件上传中…';
  if (state.isNotEmpty && state.hasFailed) return '请先重试或移除上传失败的附件';
  return '';
}
