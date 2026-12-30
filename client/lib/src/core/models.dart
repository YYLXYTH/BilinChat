// Shared immutable data models aligned with BilinChat API v2 (CLIENT_API.md).
// Pure Dart: safe to import from unit tests without Flutter bindings.

enum MessageSendStatus { sent, sending, failed }

int _asInt(dynamic v, [int fallback = 0]) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  return int.tryParse('$v') ?? fallback;
}

bool _asBool(dynamic v, [bool fallback = false]) {
  if (v is bool) return v;
  if (v is num) return v != 0;
  if (v is String) return v == 'true' || v == '1';
  return fallback;
}

String _asStr(dynamic v, [String fallback = '']) => v == null ? fallback : '$v';

class RoomSettings {
  final String remark;
  final bool isPinned;
  final String notifyMode; // 'all' | 'mention' | 'mute'
  final int clearedBeforeMessageId;

  const RoomSettings({
    this.remark = '',
    this.isPinned = false,
    this.notifyMode = 'all',
    this.clearedBeforeMessageId = 0,
  });

  factory RoomSettings.fromJson(Map<String, dynamic>? j) {
    final rawMode = _asStr(j?['notifyMode'], 'all');
    final mode = (rawMode == 'all' || rawMode == 'mention' || rawMode == 'mute')
        ? rawMode
        : 'all';
    return RoomSettings(
      remark: _asStr(j?['remark']),
      isPinned: _asBool(j?['isPinned']),
      notifyMode: mode,
      clearedBeforeMessageId: _asInt(j?['clearedBeforeMessageId']),
    );
  }

  RoomSettings copyWith({
    String? remark,
    bool? isPinned,
    String? notifyMode,
    int? clearedBeforeMessageId,
  }) =>
      RoomSettings(
        remark: remark ?? this.remark,
        isPinned: isPinned ?? this.isPinned,
        notifyMode: notifyMode ?? this.notifyMode,
        clearedBeforeMessageId:
            clearedBeforeMessageId ?? this.clearedBeforeMessageId,
      );

  Map<String, dynamic> toJson() => {
        'remark': remark,
        'isPinned': isPinned,
        'notifyMode': notifyMode,
        'clearedBeforeMessageId': clearedBeforeMessageId,
      };
}

class UserInfo {
  final int id;
  final String username;
  final String displayName;
  final String avatarUrl;
  final String role;
  final bool isDisabled;
  final String nickname;
  final String globalDisplayName;
  final String title;
  final int level;
  final String joinedAt;

  const UserInfo({
    required this.id,
    required this.username,
    required this.displayName,
    this.avatarUrl = '',
    this.role = '',
    this.isDisabled = false,
    this.nickname = '',
    this.globalDisplayName = '',
    this.title = '',
    this.level = 0,
    this.joinedAt = '',
  });

  factory UserInfo.fromJson(Map<String, dynamic>? j) {
    if (j == null) return const UserInfo(id: 0, username: '', displayName: '');
    final rawDisplay = _asStr(j['displayName']);
    final globalName = _asStr(j['globalDisplayName']).isNotEmpty
        ? _asStr(j['globalDisplayName'])
        : rawDisplay;
    final name = rawDisplay.isEmpty
        ? (globalName.isNotEmpty ? globalName : _asStr(j['username']))
        : rawDisplay;
    return UserInfo(
      id: _asInt(j['id'] ?? j['userId']),
      username: _asStr(j['username']),
      displayName: name,
      avatarUrl: _asStr(j['avatarUrl']),
      role: _asStr(j['role']),
      isDisabled: _asBool(j['isDisabled']),
      nickname: _asStr(j['nickname']),
      globalDisplayName: globalName.isNotEmpty ? globalName : name,
      title: _asStr(j['title']),
      level: _asInt(j['level']),
      joinedAt: _asStr(j['joinedAt']),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'username': username,
        'displayName': displayName,
        'avatarUrl': avatarUrl,
        if (role.isNotEmpty) 'role': role,
        'isDisabled': isDisabled,
        if (nickname.isNotEmpty) 'nickname': nickname,
        if (globalDisplayName.isNotEmpty) 'globalDisplayName': globalDisplayName,
        if (title.isNotEmpty) 'title': title,
        if (level != 0) 'level': level,
        if (joinedAt.isNotEmpty) 'joinedAt': joinedAt,
      };

  UserInfo copyWith({
    String? displayName,
    String? avatarUrl,
    bool? isDisabled,
    String? role,
    String? nickname,
    String? globalDisplayName,
    String? title,
    int? level,
    String? joinedAt,
  }) =>
      UserInfo(
        id: id,
        username: username,
        displayName: displayName ?? this.displayName,
        avatarUrl: avatarUrl ?? this.avatarUrl,
        role: role ?? this.role,
        isDisabled: isDisabled ?? this.isDisabled,
        nickname: nickname ?? this.nickname,
        globalDisplayName: globalDisplayName ?? this.globalDisplayName,
        title: title ?? this.title,
        level: level ?? this.level,
        joinedAt: joinedAt ?? this.joinedAt,
      );
}

class Attachment {
  final String key;
  final String name;
  final String type;
  final int size;
  final int? width;
  final int? height;
  final String url;

  const Attachment({
    required this.key,
    required this.name,
    required this.type,
    required this.size,
    this.width,
    this.height,
    this.url = '',
  });

  bool get isImage => type.toLowerCase().startsWith('image/');

  factory Attachment.fromJson(Map<String, dynamic>? j) {
    if (j == null) return const Attachment(key: '', name: '', type: '', size: 0);
    final k = _asStr(j['key']);
    var u = _asStr(j['url']);
    if (u.isEmpty && k.isNotEmpty) u = '/files/${Uri.encodeComponent(k)}';
    return Attachment(
      key: k,
      name: _asStr(j['name']),
      type: _asStr(j['type']),
      size: _asInt(j['size']),
      width: j['width'] == null ? null : _asInt(j['width']),
      height: j['height'] == null ? null : _asInt(j['height']),
      url: u,
    );
  }

  Map<String, dynamic> toJson() => {
        'key': key,
        'name': name,
        'type': type,
        'size': size,
        'width': width,
        'height': height,
        'url': url,
      };
}

/// A single entry inside a merged-forward quote (`quote.kind == 'forward'`).
class ForwardedMessageItem {
  final String senderName;
  final String createdAt;
  final String content;
  final Attachment? attachment;

  const ForwardedMessageItem({
    this.senderName = '',
    this.createdAt = '',
    this.content = '',
    this.attachment,
  });

  factory ForwardedMessageItem.fromJson(Map<String, dynamic>? j) {
    final att = j?['attachment'];
    return ForwardedMessageItem(
      senderName: _asStr(j?['senderName']),
      createdAt: _asStr(j?['createdAt']),
      content: _asStr(j?['content']),
      attachment: att is Map
          ? Attachment.fromJson(Map<String, dynamic>.from(att))
          : null,
    );
  }

  Map<String, dynamic> toJson() => {
        'senderName': senderName,
        'createdAt': createdAt,
        'content': content,
        if (attachment != null) 'attachment': attachment!.toJson(),
      };

  /// Short single-line preview used in forwarded cards / lists.
  String get preview {
    final text = content.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (text.isNotEmpty) return text;
    final att = attachment;
    if (att != null) {
      final name = att.name.isNotEmpty ? att.name : '文件';
      return att.isImage ? '[图片] $name' : '[文件] $name';
    }
    return '（空消息）';
  }
}

/// Server-canonical quote attached to a message (reply or merged forward).
class MessageQuote {
  final String kind; // 'reply' | 'forward'
  final int? messageId; // reply target
  final int? channelId; // reply target room id
  final String senderName;
  final String content;
  final String attachmentName;
  final String attachmentType;
  final int attachmentSize;
  final String title;
  final List<ForwardedMessageItem> items;

  /// Server marks a reply quote as recalled when the referenced message was
  /// deleted (`quote.recalled == true`, with content/attachment stripped).
  /// Old cached quotes may still carry the original text, so nothing from a
  /// recalled quote is ever rendered beyond the placeholder.
  final bool recalled;

  /// Outgoing ids for merged forwards (local optimistic messages only; the
  /// canonical server quote does not echo them back).
  final List<int> messageIds;

  const MessageQuote({
    required this.kind,
    this.messageId,
    this.channelId,
    this.senderName = '',
    this.content = '',
    this.attachmentName = '',
    this.attachmentType = '',
    this.attachmentSize = 0,
    this.title = '',
    this.items = const <ForwardedMessageItem>[],
    this.recalled = false,
    this.messageIds = const <int>[],
  });

  bool get isReply => kind == 'reply';
  bool get isForward => kind == 'forward';
  bool get isRecalled => recalled;
  bool get hasAttachmentSummary =>
      !recalled && (attachmentName.isNotEmpty || attachmentType.isNotEmpty);

  /// 撤回占位文案；未撤回时为 null。
  static const String recalledPlaceholder = '原消息已被撤回';

  /// Single-line snippet describing the quoted content (text or attachment).
  /// Recalled quotes always collapse to [recalledPlaceholder].
  String get snippet {
    if (recalled) return recalledPlaceholder;
    final text = content.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (text.isNotEmpty) return text;
    if (hasAttachmentSummary) {
      final name = attachmentName.isNotEmpty ? attachmentName : '文件';
      return attachmentType.toLowerCase().startsWith('image/')
          ? '[图片] $name'
          : '[文件] $name';
    }
    return '';
  }

  /// Returns a copy with the quoted payload stripped, used when the target
  /// message is recalled locally.
  MessageQuote asRecalled() => recalled && content.isEmpty && !hasAttachmentSummary
      ? this
      : MessageQuote(
          kind: kind,
          messageId: messageId,
          channelId: channelId,
          senderName: senderName,
          recalled: true,
          title: kind == 'forward' ? (title.isEmpty ? '聊天记录' : title) : '',
        );

  factory MessageQuote.fromJson(Map<String, dynamic>? j) {
    if (j == null) {
      return const MessageQuote(kind: 'reply');
    }
    final att = j['attachment'];
    final rawItems = j['items'];
    final items = rawItems is List
        ? rawItems
            .whereType<Map>()
            .map((m) => ForwardedMessageItem.fromJson(
                  Map<String, dynamic>.from(m),
                ))
            .toList()
        : const <ForwardedMessageItem>[];
    final rawIds = j['messageIds'];
    final ids = rawIds is List
        ? rawIds.map((v) => _asInt(v)).where((v) => v > 0).toList()
        : const <int>[];
    final rawKind = _asStr(j['kind']);
    final kind = rawKind == 'forward' ? 'forward' : 'reply';
    final recalled = _asBool(j['recalled']);
    if (recalled) {
      // Never retain quoted payload for recalled messages, even if an old
      // server includes it alongside recalled=true.
      return MessageQuote(
        kind: kind,
        messageId: j['messageId'] == null ? null : _asInt(j['messageId']),
        channelId: j['channelId'] == null ? null : _asInt(j['channelId']),
        senderName: _asStr(j['senderName']),
        recalled: true,
      );
    }
    return MessageQuote(
      kind: kind,
      messageId: j['messageId'] == null ? null : _asInt(j['messageId']),
      channelId: j['channelId'] == null ? null : _asInt(j['channelId']),
      senderName: _asStr(j['senderName']),
      content: _asStr(j['content']),
      attachmentName: att is Map ? _asStr(att['name']) : '',
      attachmentType: att is Map ? _asStr(att['type']) : '',
      attachmentSize: att is Map ? _asInt(att['size']) : 0,
      title: _asStr(j['title'], kind == 'forward' ? '聊天记录' : ''),
      items: items,
      messageIds: ids,
    );
  }

  Map<String, dynamic> toJson() => {
        'kind': kind,
        if (messageId != null) 'messageId': messageId,
        if (channelId != null) 'channelId': channelId,
        'senderName': senderName,
        if (recalled) 'recalled': true,
        if (!recalled) 'content': content,
        if (!recalled && hasAttachmentSummary)
          'attachment': {
            'name': attachmentName,
            'type': attachmentType,
            'size': attachmentSize,
          },
        if (!recalled && kind == 'forward')
          'title': title.isEmpty ? '聊天记录' : title,
        if (!recalled && kind == 'forward')
          'items': items.map((e) => e.toJson()).toList(),
        if (!recalled && messageIds.isNotEmpty) 'messageIds': messageIds,
      };

  /// Minimal payload accepted by `POST /api/messages`. Returns null when the
  /// quote lacks the ids the server needs to resolve it (or was recalled).
  Map<String, dynamic>? toRequestPayload() {
    if (recalled) return null;
    if (kind == 'reply') {
      final id = messageId ?? 0;
      if (id <= 0) return null;
      return <String, dynamic>{'kind': 'reply', 'messageId': id};
    }
    final ids = messageIds.where((id) => id > 0).toList();
    if (ids.isEmpty) return null;
    return <String, dynamic>{'kind': 'forward', 'messageIds': ids};
  }

  MessageQuote copyWith({
    String? kind,
    int? messageId,
    int? channelId,
    String? senderName,
    String? content,
    String? attachmentName,
    String? attachmentType,
    int? attachmentSize,
    String? title,
    List<ForwardedMessageItem>? items,
    bool? recalled,
    List<int>? messageIds,
  }) =>
      MessageQuote(
        kind: kind ?? this.kind,
        messageId: messageId ?? this.messageId,
        channelId: channelId ?? this.channelId,
        senderName: senderName ?? this.senderName,
        content: content ?? this.content,
        attachmentName: attachmentName ?? this.attachmentName,
        attachmentType: attachmentType ?? this.attachmentType,
        attachmentSize: attachmentSize ?? this.attachmentSize,
        title: title ?? this.title,
        items: items ?? this.items,
        recalled: recalled ?? this.recalled,
        messageIds: messageIds ?? this.messageIds,
      );
}

class Message {
  /// Server message id. Local optimistic messages use 0 (or negative sentinel)
  /// and are identified by [clientMsgId] / [localId].
  final int id;
  final String? clientMsgId;
  final int? roomId;
  final String content;
  final String createdAt;
  final UserInfo sender;
  final Attachment? attachment;
  final MessageQuote? quote;
  final MessageSendStatus status;
  final String? errorText;
  final bool mentionAll;
  final bool mentionMe;
  final List<int> mentionedUserIds;
  final bool isEssence;
  final String? essenceAddedAt;

  const Message({
    required this.id,
    this.clientMsgId,
    this.roomId,
    required this.content,
    required this.createdAt,
    required this.sender,
    this.attachment,
    this.quote,
    this.status = MessageSendStatus.sent,
    this.errorText,
    this.mentionAll = false,
    this.mentionMe = false,
    this.mentionedUserIds = const [],
    this.isEssence = false,
    this.essenceAddedAt,
  });

  bool get isLocal => status != MessageSendStatus.sent || id <= 0;

  /// Canonical deduplication/convergence key.
  String get mergeKey => (clientMsgId != null && clientMsgId!.isNotEmpty)
      ? 'c:$clientMsgId'
      : 'm:$id';

  String get localId => 'local-${clientMsgId ?? id}';

  factory Message.fromJson(
    Map<String, dynamic> j, {
    int? roomId,
    MessageSendStatus status = MessageSendStatus.sent,
    String? errorText,
  }) {
    final att = j['attachment'];
    return Message(
      id: _asInt(j['id']),
      clientMsgId: j['clientMsgId'] == null || '${j['clientMsgId']}'.isEmpty
          ? null
          : _asStr(j['clientMsgId']),
      roomId: j['roomId'] != null
          ? _asInt(j['roomId'])
          : (j['channelId'] != null
              ? _asInt(j['channelId'])
              : (j['room'] is Map ? _asInt(j['room']['id']) : roomId)),
      content: _asStr(j['content']),
      createdAt: _asStr(j['createdAt'], DateTime.now().toUtc().toIso8601String()),
      sender: UserInfo.fromJson(j['sender'] is Map<String, dynamic>
          ? j['sender'] as Map<String, dynamic>
          : j['sender'] is Map
              ? Map<String, dynamic>.from(j['sender'] as Map)
              : null),
      attachment: att is Map
          ? Attachment.fromJson(Map<String, dynamic>.from(att))
          : null,
      quote: j['quote'] is Map
          ? MessageQuote.fromJson(Map<String, dynamic>.from(j['quote'] as Map))
          : null,
      status: status,
      errorText: errorText,
      mentionAll: _asBool(j['mentionAll']),
      mentionMe: _asBool(j['mentionMe']),
      mentionedUserIds: j['mentionedUserIds'] is List
          ? (j['mentionedUserIds'] as List)
              .map((v) => _asInt(v))
              .where((v) => v > 0)
              .toList()
          : const <int>[],
      isEssence: _asBool(j['isEssence']),
      essenceAddedAt: j['essenceAddedAt'] == null ||
              _asStr(j['essenceAddedAt']).isEmpty
          ? null
          : _asStr(j['essenceAddedAt']),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        if (clientMsgId != null) 'clientMsgId': clientMsgId,
        if (roomId != null) 'roomId': roomId,
        'content': content,
        'createdAt': createdAt,
        'sender': sender.toJson(),
        if (attachment != null) 'attachment': attachment!.toJson(),
        if (quote != null) 'quote': quote!.toJson(),
        if (mentionAll) 'mentionAll': true,
        if (mentionMe) 'mentionMe': true,
        if (mentionedUserIds.isNotEmpty) 'mentionedUserIds': mentionedUserIds,
        if (isEssence) 'isEssence': true,
        if (essenceAddedAt != null) 'essenceAddedAt': essenceAddedAt,
      };

  Message copyWith({
    int? id,
    String? clientMsgId,
    int? roomId,
    String? content,
    String? createdAt,
    UserInfo? sender,
    Attachment? attachment,
    bool clearAttachment = false,
    MessageQuote? quote,
    bool clearQuote = false,
    MessageSendStatus? status,
    String? errorText,
    bool? mentionAll,
    bool? mentionMe,
    List<int>? mentionedUserIds,
    bool? isEssence,
    String? essenceAddedAt,
  }) =>
      Message(
        id: id ?? this.id,
        clientMsgId: clientMsgId ?? this.clientMsgId,
        roomId: roomId ?? this.roomId,
        content: content ?? this.content,
        createdAt: createdAt ?? this.createdAt,
        sender: sender ?? this.sender,
        attachment: clearAttachment ? null : (attachment ?? this.attachment),
        quote: clearQuote ? null : (quote ?? this.quote),
        status: status ?? this.status,
        errorText: errorText ?? this.errorText,
        mentionAll: mentionAll ?? this.mentionAll,
        mentionMe: mentionMe ?? this.mentionMe,
        mentionedUserIds: mentionedUserIds ?? this.mentionedUserIds,
        isEssence: isEssence ?? this.isEssence,
        essenceAddedAt: essenceAddedAt ?? this.essenceAddedAt,
      );
}

class Room {
  final int id;
  final String kind; // public | private | dm
  final String name;
  final String description;
  final String avatarKey;
  final String avatarUrl;
  final String ownerDisplayName;
  final bool isMember;
  final String myRole;
  final bool canManage;
  final int memberCount;
  final String? lastMessageAt;
  final Message? lastMessage;
  final int unreadCount;
  final UserInfo? otherUser;
  final String announcement;
  final String? announcementUpdatedAt;
  final int mentionCount;
  final String previewTag;
  final RoomSettings mySettings;
  final bool canModerate;
  final String myTitle;

  const Room({
    required this.id,
    required this.kind,
    required this.name,
    this.description = '',
    this.avatarKey = '',
    this.avatarUrl = '',
    this.ownerDisplayName = '',
    this.isMember = true,
    this.myRole = '',
    this.canManage = false,
    this.memberCount = 0,
    this.lastMessageAt,
    this.lastMessage,
    this.unreadCount = 0,
    this.otherUser,
    this.announcement = '',
    this.announcementUpdatedAt,
    this.mentionCount = 0,
    this.previewTag = '',
    this.mySettings = const RoomSettings(),
    this.canModerate = false,
    this.myTitle = '',
  });

  String get title {
    if (kind == 'dm') {
      return otherUser?.displayName.isNotEmpty == true
          ? otherUser!.displayName
          : (name.isNotEmpty ? name : '私信');
    }
    return name;
  }

  String get displayTitle {
    final r = mySettings.remark.trim();
    return r.isNotEmpty ? r : title;
  }

  bool get isMutedByPrefs => mySettings.notifyMode == 'mute';

  String get effectiveAvatarUrl => kind == 'dm'
      ? (otherUser?.avatarUrl.isNotEmpty == true ? otherUser!.avatarUrl : avatarUrl)
      : avatarUrl;

  String get roomKey => '$kind:$id';
  String get subtitle => kind == 'dm'
      ? '私信'
      : (kind == 'private' ? '私有群组' : '公开群组');

  factory Room.fromJson(Map<String, dynamic> j) {
    final lm = j['lastMessage'];
    final rawSettings = j['mySettings'] is Map ? j['mySettings'] : j['settings'];
    return Room(
      id: _asInt(j['id']),
      kind: _asStr(j['kind'], 'public'),
      name: _asStr(j['name']),
      description: _asStr(j['description']),
      avatarKey: _asStr(j['avatarKey']),
      avatarUrl: _asStr(j['avatarUrl']),
      ownerDisplayName: _asStr(j['ownerDisplayName']),
      isMember: j['isMember'] == null ? true : _asBool(j['isMember']),
      myRole: _asStr(j['myRole']),
      canManage: _asBool(j['canManage']),
      memberCount: _asInt(j['memberCount']),
      lastMessageAt: j['lastMessageAt'] == null || _asStr(j['lastMessageAt']).isEmpty
          ? null
          : _asStr(j['lastMessageAt']),
      lastMessage: lm is Map
          ? Message.fromJson(Map<String, dynamic>.from(lm))
          : null,
      unreadCount: _asInt(j['unreadCount']),
      otherUser: j['otherUser'] is Map
          ? UserInfo.fromJson(Map<String, dynamic>.from(j['otherUser'] as Map))
          : null,
      announcement: _asStr(j['announcement']),
      announcementUpdatedAt:
          j['announcementUpdatedAt'] == null ||
                  _asStr(j['announcementUpdatedAt']).isEmpty
              ? null
              : _asStr(j['announcementUpdatedAt']),
      mentionCount: _asInt(j['mentionCount']),
      previewTag: _asStr(j['previewTag']),
      mySettings: RoomSettings.fromJson(
        rawSettings is Map ? Map<String, dynamic>.from(rawSettings) : null,
      ),
      canModerate: _asBool(j['canModerate']),
      myTitle: _asStr(j['myTitle']),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'kind': kind,
        'name': name,
        'description': description,
        'avatarKey': avatarKey,
        'avatarUrl': avatarUrl,
        'ownerDisplayName': ownerDisplayName,
        'isMember': isMember,
        'myRole': myRole,
        'canManage': canManage,
        'memberCount': memberCount,
        'lastMessageAt': lastMessageAt,
        'lastMessage': lastMessage?.toJson(),
        'unreadCount': unreadCount,
        'otherUser': otherUser?.toJson(),
        'announcement': announcement,
        'announcementUpdatedAt': announcementUpdatedAt,
        'mentionCount': mentionCount,
        'previewTag': previewTag,
        'mySettings': mySettings.toJson(),
        'canModerate': canModerate,
        'myTitle': myTitle,
      };

  Room copyWith({
    String? name,
    String? description,
    String? avatarKey,
    String? avatarUrl,
    bool? isMember,
    String? myRole,
    bool? canManage,
    int? memberCount,
    String? lastMessageAt,
    bool clearLastMessageAt = false,
    Message? lastMessage,
    bool clearLastMessage = false,
    int? unreadCount,
    UserInfo? otherUser,
    String? announcement,
    String? announcementUpdatedAt,
    bool clearAnnouncementUpdatedAt = false,
    int? mentionCount,
    String? previewTag,
    RoomSettings? mySettings,
    bool? canModerate,
    String? myTitle,
  }) =>
      Room(
        id: id,
        kind: kind,
        name: name ?? this.name,
        description: description ?? this.description,
        avatarKey: avatarKey ?? this.avatarKey,
        avatarUrl: avatarUrl ?? this.avatarUrl,
        ownerDisplayName: ownerDisplayName,
        isMember: isMember ?? this.isMember,
        myRole: myRole ?? this.myRole,
        canManage: canManage ?? this.canManage,
        memberCount: memberCount ?? this.memberCount,
        lastMessageAt: clearLastMessageAt
            ? null
            : (lastMessageAt ?? this.lastMessageAt),
        lastMessage: clearLastMessage ? null : (lastMessage ?? this.lastMessage),
        unreadCount: unreadCount ?? this.unreadCount,
        otherUser: otherUser ?? this.otherUser,
        announcement: announcement ?? this.announcement,
        announcementUpdatedAt: clearAnnouncementUpdatedAt
            ? null
            : (announcementUpdatedAt ?? this.announcementUpdatedAt),
        mentionCount: mentionCount ?? this.mentionCount,
        previewTag: previewTag ?? this.previewTag,
        mySettings: mySettings ?? this.mySettings,
        canModerate: canModerate ?? this.canModerate,
        myTitle: myTitle ?? this.myTitle,
      );
}

/// One entry in a group's announcement history (`/api/channels/:id/announcements`).
class ChannelAnnouncement {
  final int id;
  final int channelId;
  final String content;
  final int createdBy;
  final String creatorName;
  final DateTime? createdAt;

  const ChannelAnnouncement({
    this.id = 0,
    this.channelId = 0,
    this.content = '',
    this.createdBy = 0,
    this.creatorName = '',
    this.createdAt,
  });

  factory ChannelAnnouncement.fromJson(Map<String, dynamic> j) {
    final rawTime = j['createdAt'];
    final rawId = j['channelId'] ?? j['channel_id'];
    final rawCreator = j['createdBy'] ?? j['created_by'];
    return ChannelAnnouncement(
      id: _asInt(j['id']),
      channelId: rawId == null ? 0 : _asInt(rawId),
      content: _asStr(j['content']),
      createdBy: rawCreator == null ? 0 : _asInt(rawCreator),
      creatorName: _asStr(j['creatorName'] ?? j['creator_name']),
      createdAt: rawTime == null || '$rawTime'.trim().isEmpty
          ? null
          : DateTime.tryParse('$rawTime'),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'channelId': channelId,
        'content': content,
        'createdBy': createdBy,
        'creatorName': creatorName,
        'createdAt': createdAt?.toIso8601String(),
      };
}

class SiteFeatures {
  final int apiVersion;
  final bool uploads;
  final int maxMessageLength;
  final int maxUploadBytes;
  final int retentionDays;

  /// Comma separated MIME prefixes / extension tokens allowed for uploads
  /// (e.g. `image/,application/pdf,.jar`). Empty means "allow all".
  final String allowedFileTypes;

  const SiteFeatures({
    this.apiVersion = 2,
    this.uploads = true,
    this.maxMessageLength = 4000,
    this.maxUploadBytes = 20971520,
    this.retentionDays = 7,
    this.allowedFileTypes = '',
  });

  factory SiteFeatures.fromJson(Map<String, dynamic>? j) => SiteFeatures(
        apiVersion: _asInt(j?['apiVersion'], 2),
        uploads: j?['uploads'] == null ? true : _asBool(j?['uploads']),
        maxMessageLength: _asInt(j?['maxMessageLength'], 4000),
        maxUploadBytes: _asInt(j?['maxUploadBytes'], 20971520),
        retentionDays: _asInt(j?['retentionDays'], 7),
        allowedFileTypes: _asStr(j?['allowedFileTypes']),
      );

  Map<String, dynamic> toJson() => {
        'apiVersion': apiVersion,
        'uploads': uploads,
        'maxMessageLength': maxMessageLength,
        'maxUploadBytes': maxUploadBytes,
        'retentionDays': retentionDays,
        'allowedFileTypes': allowedFileTypes,
      };

  SiteFeatures copyWith({
    int? apiVersion,
    bool? uploads,
    int? maxMessageLength,
    int? maxUploadBytes,
    int? retentionDays,
    String? allowedFileTypes,
  }) =>
      SiteFeatures(
        apiVersion: apiVersion ?? this.apiVersion,
        uploads: uploads ?? this.uploads,
        maxMessageLength: maxMessageLength ?? this.maxMessageLength,
        maxUploadBytes: maxUploadBytes ?? this.maxUploadBytes,
        retentionDays: retentionDays ?? this.retentionDays,
        allowedFileTypes: allowedFileTypes ?? this.allowedFileTypes,
      );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SiteFeatures &&
          other.apiVersion == apiVersion &&
          other.uploads == uploads &&
          other.maxMessageLength == maxMessageLength &&
          other.maxUploadBytes == maxUploadBytes &&
          other.retentionDays == retentionDays &&
          other.allowedFileTypes == allowedFileTypes;

  @override
  int get hashCode => Object.hash(
        apiVersion,
        uploads,
        maxMessageLength,
        maxUploadBytes,
        retentionDays,
        allowedFileTypes,
      );
}

class SiteInfo {
  final String siteName;
  final String siteIconUrl;
  final bool allowPublicRegister;
  final SiteFeatures features;

  const SiteInfo({
    this.siteName = 'BilinChat',
    this.siteIconUrl = '',
    this.allowPublicRegister = false,
    this.features = const SiteFeatures(),
  });

  factory SiteInfo.fromJson(Map<String, dynamic>? j) {
    final s = (j?['site'] is Map) ? Map<String, dynamic>.from(j!['site'] as Map) : (j ?? const <String, dynamic>{});
    return SiteInfo(
      siteName: _asStr(s['siteName'], 'BilinChat'),
      siteIconUrl: _asStr(s['siteIconUrl']),
      allowPublicRegister: _asBool(s['allowPublicRegister']),
      features: SiteFeatures.fromJson(
          s['features'] is Map ? Map<String, dynamic>.from(s['features'] as Map) : null),
    );
  }

  Map<String, dynamic> toJson() => {
        'site': {
          'siteName': siteName,
          'siteIconUrl': siteIconUrl,
          'allowPublicRegister': allowPublicRegister,
          'features': features.toJson(),
        }
      };
}

class SessionInfo {
  final String token;
  final int userId;
  final String username;
  final String displayName;
  final String avatarUrl;
  final bool isAdmin;
  final bool pushIncludePreview;

  const SessionInfo({
    required this.token,
    required this.userId,
    required this.username,
    required this.displayName,
    this.avatarUrl = '',
    this.isAdmin = false,
    this.pushIncludePreview = true,
  });

  factory SessionInfo.fromJson(Map<String, dynamic> j, [String? tokenOverride]) {
    final s = j['session'] is Map
        ? Map<String, dynamic>.from(j['session'] as Map)
        : j;
    return SessionInfo(
      token: tokenOverride ?? _asStr(s['token'] ?? j['token']),
      userId: _asInt(s['userId'] ?? s['id']),
      username: _asStr(s['username']),
      displayName: _asStr(s['displayName'] ?? s['username']),
      avatarUrl: _asStr(s['avatarUrl']),
      isAdmin: _asBool(s['isAdmin']),
      pushIncludePreview: _asBool(s['pushIncludePreview'], true),
    );
  }

  Map<String, dynamic> toJson() => {
        'token': token,
        'userId': userId,
        'username': username,
        'displayName': displayName,
        'avatarUrl': avatarUrl,
        'isAdmin': isAdmin,
        'pushIncludePreview': pushIncludePreview,
      };

  SessionInfo copyWith({
    String? displayName,
    String? avatarUrl,
    bool? isAdmin,
    bool? pushIncludePreview,
  }) =>
      SessionInfo(
        token: token,
        userId: userId,
        username: username,
        displayName: displayName ?? this.displayName,
        avatarUrl: avatarUrl ?? this.avatarUrl,
        isAdmin: isAdmin ?? this.isAdmin,
        pushIncludePreview: pushIncludePreview ?? this.pushIncludePreview,
      );
}

class RoomFile {
  final int messageId;
  final String key;
  final String name;
  final String type;
  final String url;
  final String createdAt;
  final int size;
  final int? width;
  final int? height;
  final UserInfo sender;

  const RoomFile({
    this.messageId = 0,
    this.key = '',
    this.name = '',
    this.type = '',
    this.url = '',
    this.createdAt = '',
    this.size = 0,
    this.width,
    this.height,
    this.sender = const UserInfo(id: 0, username: '', displayName: ''),
  });

  bool get isImage => type.toLowerCase().startsWith('image/');

  factory RoomFile.fromJson(Map<String, dynamic> j) => RoomFile(
        messageId: _asInt(j['messageId'] ?? j['message_id']),
        key: _asStr(j['key']),
        name: _asStr(j['name'], 'file'),
        type: _asStr(j['type']),
        url: _asStr(j['url']),
        createdAt: _asStr(j['createdAt']),
        size: _asInt(j['size']),
        width: j['width'] == null ? null : _asInt(j['width']),
        height: j['height'] == null ? null : _asInt(j['height']),
        sender: UserInfo.fromJson(j['sender'] is Map
            ? Map<String, dynamic>.from(j['sender'] as Map)
            : null),
      );
}

class RoomFileList {
  final List<RoomFile> files;
  final bool hasMore;

  const RoomFileList({required this.files, required this.hasMore});
}

class RoomEssenceList {
  final List<Message> essences;
  final bool hasMore;

  const RoomEssenceList({required this.essences, required this.hasMore});
}

class MessageSearchHit {
  final Message message;
  final int roomId;
  final String roomKind;
  final String roomName;

  const MessageSearchHit({
    required this.message,
    required this.roomId,
    required this.roomKind,
    required this.roomName,
  });

  factory MessageSearchHit.fromJson(Map<String, dynamic> j) {
    final room = j['room'] is Map
        ? Map<String, dynamic>.from(j['room'] as Map)
        : const <String, dynamic>{};
    final roomId = _asInt(room['id'] ?? j['roomId'] ?? j['channelId']);
    final rawKind = _asStr(room['kind'] ?? j['roomKind'] ?? j['kind'], 'public');
    final kind = rawKind.isEmpty ? 'public' : rawKind;
    var name = _asStr(room['name'] ?? j['roomName']);
    if (name.isEmpty && kind == 'dm') name = '私信';
    return MessageSearchHit(
      message: Message.fromJson(j, roomId: roomId > 0 ? roomId : null),
      roomId: roomId,
      roomKind: kind,
      roomName: name,
    );
  }
}

class MessageSearchResults {
  final List<MessageSearchHit> hits;
  final bool hasMore;

  const MessageSearchResults({required this.hits, required this.hasMore});
}

class MessageContext {
  final List<Message> messages;
  final bool hasMoreBefore;
  final bool hasMoreAfter;

  const MessageContext({
    required this.messages,
    required this.hasMoreBefore,
    required this.hasMoreAfter,
  });
}
