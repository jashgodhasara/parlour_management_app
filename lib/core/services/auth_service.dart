import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

import '../../firebase_options.dart';

enum ServerRole { admin, staff, developer, none }

class AuthSession {
  const AuthSession({
    required this.uid,
    required this.email,
    required this.parlourId,
    required this.role,
    this.displayName = '',
  });

  final String uid;
  final String email;
  final String parlourId;
  final ServerRole role;
  final String displayName;
}

/// Real Firebase Authentication service (Phase 2).
/// - Each owner and each staff member signs in with their own Firebase Auth account.
/// - Roles are resolved strictly from server-side custom claims or
///   `parlours/{parlourId}/members/{uid}` (never from client-only flags).
class AuthService {
  AuthService({
    FirebaseAuth? auth,
    FirebaseFirestore? firestore,
  })  : _authOverride = auth,
        _firestoreOverride = firestore;

  final FirebaseAuth? _authOverride;
  final FirebaseFirestore? _firestoreOverride;

  FirebaseAuth get _auth => _authOverride ?? FirebaseAuth.instance;
  FirebaseFirestore get _firestore =>
      _firestoreOverride ?? FirebaseFirestore.instance;

  User? get currentUser => _auth.currentUser;

  Stream<User?> authStateChanges() => _auth.authStateChanges();

  Future<UserCredential> signInWithEmail({
    required String email,
    required String password,
  }) async {
    await _ensureFirebaseInitialized();
    return _auth.signInWithEmailAndPassword(
      email: email.trim(),
      password: password,
    );
  }

  Future<void> _ensureFirebaseInitialized() async {
    if (Firebase.apps.isEmpty) {
      await Firebase.initializeApp(
        options: DefaultFirebaseOptions.currentPlatform,
      );
    }
  }

  /// Signs in using Google via Firebase Authentication (Web popup / mobile OAuth provider).
  Future<UserCredential> signInWithGoogle() async {
    await _ensureFirebaseInitialized();
    final provider = GoogleAuthProvider()
      ..addScope('email')
      ..addScope('profile');
    if (kIsWeb) {
      return _auth.signInWithPopup(provider);
    }
    return _auth.signInWithProvider(provider);
  }

  /// Signs in using Facebook via Firebase Authentication (Web popup / mobile OAuth provider).
  Future<UserCredential> signInWithFacebook() async {
    await _ensureFirebaseInitialized();
    final provider = FacebookAuthProvider()
      ..addScope('email')
      ..addScope('public_profile');
    if (kIsWeb) {
      return _auth.signInWithPopup(provider);
    }
    return _auth.signInWithProvider(provider);
  }

  Future<void> sendPasswordResetEmail(String email) {
    return _auth.sendPasswordResetEmail(email: email.trim());
  }

  Future<void> signOut() => _auth.signOut();

  /// Resolves the signed-in user's server-verified role.
  Future<AuthSession?> resolveSession({String? parlourId}) async {
    final user = _auth.currentUser;
    if (user == null) return null;

    final token = await user.getIdTokenResult(true);
    final claims = token.claims ?? const <String, dynamic>{};

    // Developer claim (no standing access to customer PII enforced in firestore.rules)
    if (claims['developer'] == true) {
      return AuthSession(
        uid: user.uid,
        email: user.email ?? '',
        parlourId: '',
        role: ServerRole.developer,
        displayName: user.displayName ?? 'Developer',
      );
    }

    final resolvedParlourId =
        (parlourId ?? (claims['parlourId'] as String?) ?? '').trim();
    if (resolvedParlourId.isEmpty) {
      return AuthSession(
        uid: user.uid,
        email: user.email ?? '',
        parlourId: '',
        role: ServerRole.none,
        displayName: user.displayName ?? '',
      );
    }

    final memberSnap = await _firestore
        .collection('parlours')
        .doc(resolvedParlourId)
        .collection('members')
        .doc(user.uid)
        .get();

    if (!memberSnap.exists) {
      return AuthSession(
        uid: user.uid,
        email: user.email ?? '',
        parlourId: resolvedParlourId,
        role: ServerRole.none,
        displayName: user.displayName ?? '',
      );
    }

    final data = memberSnap.data() ?? const <String, dynamic>{};
    final active = data['active'] == true;
    final roleStr = (data['role'] as String? ?? '').toLowerCase();
    final role = !active
        ? ServerRole.none
        : roleStr == 'admin'
            ? ServerRole.admin
            : roleStr == 'staff'
                ? ServerRole.staff
                : ServerRole.none;

    return AuthSession(
      uid: user.uid,
      email: (data['email'] as String?) ?? user.email ?? '',
      parlourId: resolvedParlourId,
      role: role,
      displayName: (data['displayName'] as String?) ?? user.displayName ?? '',
    );
  }
}
