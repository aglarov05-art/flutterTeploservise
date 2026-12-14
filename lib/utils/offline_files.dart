import '../database/offline_identity.dart';
import 'package:universal_io/universal_io.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Каталог фото, снятых без сети и ждущих загрузки.
///
/// В документах приложения, а не во временном каталоге: временные файлы
/// камеры ОС вправе удалить до того, как появится связь.
Future<Directory> pendingPhotosDirectory() async {
  final docs = await getApplicationDocumentsDirectory();
  return Directory(p.join(docs.path, 'pending_photos', OfflineIdentityNotifier.attachmentScope));
}
