import 'package:cloud_firestore/cloud_firestore.dart';

/// Reads [query] now and then every [every]. Use instead of `snapshots()` on
/// collections that are large and shared, so each write by any user does not
/// re-read the whole collection for every open screen.
Stream<QuerySnapshot<Map<String, dynamic>>> pollQuery(
    Query<Map<String, dynamic>> query, Duration every) async* {
  while (true) {
    yield await query.get();
    await Future.delayed(every);
  }
}

/// Igual que [pollQuery], pero reconstruye la consulta en cada lectura
/// (útil cuando depende de la hora actual, como un corte por updatedAt).
Stream<QuerySnapshot<Map<String, dynamic>>> pollQueryBuilder(
    Query<Map<String, dynamic>> Function() build, Duration every) async* {
  while (true) {
    yield await build().get();
    await Future.delayed(every);
  }
}
