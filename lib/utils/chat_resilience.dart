import '../database/offline_identity.dart';
import 'package:universal_io/universal_io.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';
import 'platform_info.dart';

/// Постоянная локальная папка для вложений чатов, ожидающих отправки.
///
/// КРИТИЧНО: никогда не полагаемся на системный `/tmp` или кэш камеры — ОС
/// может очистить их в любой момент, пока телефон в офлайне.
Future<Directory> pendingChatAttachmentsDirectory() async {
  final docs = await getApplicationDocumentsDirectory();
  final dir = Directory(
    '${docs.path}${AppPlatform.pathSeparator}pending_chat_attachments${AppPlatform.pathSeparator}${OfflineIdentityNotifier.attachmentScope}',
  );
  if (!await dir.exists()) {
    await dir.create(recursive: true);
  }
  return dir;
}

/// Копирует выбранный файл/фото в постоянный локальный каталог приложения.
///
/// Возвращает путь к сохранённой постоянной копии.
Future<String> copyChatAttachmentToPermanentStorage(
  String sourcePath, {
  Directory? baseDir,
}) async {
  final dir = baseDir ?? await pendingChatAttachmentsDirectory();
  if (!await dir.exists()) {
    await dir.create(recursive: true);
  }
  final dotIdx = sourcePath.lastIndexOf('.');
  final slashIdx = sourcePath.lastIndexOf(RegExp(r'[/\\]'));
  final ext = (dotIdx > slashIdx && dotIdx >= 0)
      ? sourcePath.substring(dotIdx).toLowerCase()
      : '.bin';
  final targetPath =
      '${dir.path}${AppPlatform.pathSeparator}${const Uuid().v4()}$ext';
  final copied = await File(sourcePath).copy(targetPath);
  return copied.path;
}

/// Сохранение и восстановление черновика сообщения чата инцидента.
///
/// Изолировано по `(organizationId, incidentId)`, чтобы набранный текст
/// никогда не пропадал при переключении экранов или обрыве сети.
class ChatDraftStorage {
  ChatDraftStorage._();

  static String _key(int orgId, int incidentId) =>
      'chat_draft_org${orgId}_inc$incidentId';

  static Future<String> load({
    required int organizationId,
    required int incidentId,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString(_key(organizationId, incidentId)) ?? '';
    } catch (_) {
      return '';
    }
  }

  static Future<void> save({
    required int organizationId,
    required int incidentId,
    required String text,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final key = _key(organizationId, incidentId);
      if (text.trim().isEmpty) {
        await prefs.remove(key);
      } else {
        await prefs.setString(key, text);
      }
    } catch (_) {}
  }

  static Future<void> clear({
    required int organizationId,
    required int incidentId,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_key(organizationId, incidentId));
    } catch (_) {}
  }
}
