import 'package:drift/drift.dart';

import '../database/database.dart';

/// The house and boiler-house cards observe Drift directly. A pending upload
/// must therefore use the same table, transaction and stream as the real photo.
class BuildingPhotoProjection {
  static const house = 'house_photo';
  static const boiler = 'boiler_photo';
  static bool handles(String type) => type == house || type == boiler;

  final AppDatabase _db;
  final String type;

  BuildingPhotoProjection(this._db, this.type);

  Future<Map<String, dynamic>?> get(int id) async {
    if (type == house) {
      final row = await (_db.select(
        _db.housePhotos,
      )..where((t) => t.backendId.equals(id))).getSingleOrNull();
      if (row == null) return null;
      return {
        'id': id,
        'location_id': row.houseId,
        'url': row.url,
        'thumbnail_url': row.thumbnailUrl,
        'created_at': row.createdAt.toIso8601String(),
        'file_name': row.fileName,
      };
    }
    final row = await (_db.select(
      _db.boilerPhotos,
    )..where((t) => t.backendId.equals(id))).getSingleOrNull();
    if (row == null) return null;
    return {
      'id': id,
      'boiler_house_id': row.boilerHouseId,
      'url': row.url,
      'thumbnail_url': row.thumbnailUrl,
      'created_at': row.createdAt?.toIso8601String(),
      'file_name': row.fileName,
    };
  }

  Future<void> write(int id, Map<String, dynamic>? data) async {
    if (data == null) {
      if (type == house) {
        await (_db.delete(
          _db.housePhotos,
        )..where((t) => t.backendId.equals(id))).go();
      } else {
        await (_db.delete(
          _db.boilerPhotos,
        )..where((t) => t.backendId.equals(id))).go();
      }
      return;
    }
    final name = data['file_name'] as String? ?? 'photo.jpg';
    final date = DateTime.tryParse('${data['created_at']}') ?? DateTime.now();
    final url = data['url'] as String;
    final thumb = data['thumbnail_url'] as String?;
    if (type == house) {
      await _db
          .into(_db.housePhotos)
          .insertOnConflictUpdate(
            HousePhotosCompanion.insert(
              backendId: Value(id),
              houseId: Value(data['location_id'] as int),
              id: '$id',
              fileName: name,
              createdAt: date,
              sha256: '',
              url: Value(url),
              thumbnailUrl: Value(thumb),
            ),
          );
    } else {
      await _db
          .into(_db.boilerPhotos)
          .insertOnConflictUpdate(
            BoilerPhotosCompanion.insert(
              backendId: Value(id),
              boilerHouseId: Value(data['boiler_house_id'] as int),
              id: '$id',
              fileName: name,
              createdAt: Value(date),
              url: Value(url),
              thumbnailUrl: Value(thumb),
            ),
          );
    }
  }
}
