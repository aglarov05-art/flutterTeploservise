import 'package:drift/native.dart';
import 'package:teploservice_flutter/database/database.dart';

/// The receiving device has its own ephemeral cache. It can never inherit a
/// writer's executor, file or queue, including after the writer restarts.
final class PeerDeviceDatabase extends AppDatabase {
  PeerDeviceDatabase() : super.forTesting(NativeDatabase.memory());

  @override
  Future<void> close() async {
    try {
      final databases = await customSelect('PRAGMA database_list').get();
      if (databases.any((row) => row.read<String>('file').isNotEmpty)) {
        throw StateError('The peer device must not use any on-disk database');
      }
      final check = await customSelect('PRAGMA integrity_check').get();
      if (check.length != 1 || check.single.data.values.single != 'ok') {
        throw StateError('Peer database integrity check failed');
      }
    } finally {
      await super.close();
    }
  }
}
