import '../db/raw_executor.dart';

class ContinueQueries {
  ContinueQueries(this._db);

  final RawExecutor _db;

  Future<bool> isLibraryEmpty() =>
      _db.selectGenerated((db) => db.libraryIsEmpty().getSingle());

  Future<bool> hasCompletedItems() =>
      _db.selectGenerated((db) => db.hasCompletedItems().getSingle());
}
