import 'package:firebase_core/firebase_core.dart' show FirebaseOptions;
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, TargetPlatform;

/// Default Firebase configuration for project `furni-d0a48`.
/// You can regenerate this anytime with `flutterfire configure`.
class DefaultFirebaseOptions {
  static FirebaseOptions get currentPlatform {
    if (kIsWeb) {
      return web;
    }
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        return android;
      default:
        return web;
    }
  }

  static const FirebaseOptions web = FirebaseOptions(
    apiKey: String.fromEnvironment(
      'FIREBASE_API_KEY',
      defaultValue: 'AIzaSyARDiFSonOtjXEAjz4mfhRbF0e9PoqBW6g',
    ),
    appId: String.fromEnvironment(
      'FIREBASE_WEB_APP_ID',
      defaultValue: '1:817834154794:web:3f7b213277f449b67cdc53',
    ),
    messagingSenderId: '817834154794',
    projectId: 'furni-d0a48',
    authDomain: 'furni-d0a48.firebaseapp.com',
    databaseURL: 'https://furni-d0a48-default-rtdb.firebaseio.com',
    storageBucket: 'furni-d0a48.firebasestorage.app',
    measurementId: 'G-40PGTNK4EB',
  );

  static const FirebaseOptions android = FirebaseOptions(
    apiKey: String.fromEnvironment(
      'FIREBASE_API_KEY',
      defaultValue: 'AIzaSyCeWgJsGF8f-DpeuOgsSh5L41wZ1Fvbhy4',
    ),
    appId: '1:817834154794:android:c1f3fc005bdd05967cdc53',
    messagingSenderId: '817834154794',
    projectId: 'furni-d0a48',
    storageBucket: 'furni-d0a48.firebasestorage.app',
  );
}
