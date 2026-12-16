import 'package:cloud_firestore/cloud_firestore.dart';

class HomeProvider {
  final FirebaseFirestore firebaseFirestore;

  HomeProvider({required this.firebaseFirestore});

  Future<void> updateDataFirestore(String collectionPath, String path, Map<String, dynamic> dataNeedUpdate) {
    return firebaseFirestore.collection(collectionPath).doc(path).update(dataNeedUpdate);
  }

  Stream<QuerySnapshot> getStreamFireStore(String pathCollection, int limit, String? textSearch) {
    return firebaseFirestore.collection(pathCollection).limit(limit).snapshots();
  }

  Future<QuerySnapshot> getUsersOnce(String pathCollection, int limit, String textSearch) {
    Query query = firebaseFirestore.collection(pathCollection);
    final q = textSearch.trim();
    if (q.isNotEmpty) {
      query = query
          .orderBy('nickname')
          .startAt([q])
          .endAt(['$q\uf8ff']);
    }
    return query.limit(limit).get();
  }
}
