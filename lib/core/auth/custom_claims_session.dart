import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../../app/route_guard.dart';

/// Server-verified session built strictly from Firebase Auth custom claims
/// (`role`, `parlourId`) and `parlours/{parlourId}/members/{uid}`.
class CustomClaimsSession {
  const CustomClaimsSession({
    required this.uid,
    required this.email,
    required this.role,
    required this.parlourId,
    this.displayName = '',
    this.mustChangePassword = false,
  });

  final String uid;
  final String email;
  final TenantRole role;
  final String parlourId;
  final String displayName;
  final bool mustChangePassword;

  bool get isDeveloper => role == TenantRole.developer;
  bool get isAdmin => role == TenantRole.admin;
  bool get isStaff => role == TenantRole.staff;
  bool get isAuthorized => role != TenantRole.none;
}

class CustomClaimsAuthService {
  CustomClaimsAuthService({
    FirebaseAuth? auth,
    FirebaseFirestore? firestore,
  })  : _auth = auth ?? FirebaseAuth.instance,
        _firestore = firestore ?? FirebaseFirestore.instance;

  final FirebaseAuth _auth;
  final FirebaseFirestore _firestore;

  User? get currentUser => _auth.currentUser;

  Future<UserCredential> signInWithEmail({
    required String email,
    required String password,
  }) {
    return _auth.signInWithEmailAndPassword(
      email: email.trim(),
      password: password,
    );
  }

  Future<void> sendPasswordResetEmail(String email) {
    return _auth.sendPasswordResetEmail(email: email.trim());
  }

  Future<void> signOut() => _auth.signOut();

  /// Resolves the signed-in user's role strictly from Firebase Auth custom claims.
  /// Returns `TenantRole.none` if claims are missing or member is deactivated.
  Future<CustomClaimsSession?> resolveSession({
    bool forceRefresh = true,
  }) async {
    final user = _auth.currentUser;
    if (user == null) return null;

    final token = await user.getIdTokenResult(forceRefresh);
    final claims = token.claims ?? const <String, dynamic>{};
    final claimRole = (claims['role'] as String? ?? '').toLowerCase();
    final isDev = claimRole == 'developer' || claims['developer'] == true;

    if (isDev) {
      return CustomClaimsSession(
        uid: user.uid,
        email: user.email ?? '',
        role: TenantRole.developer,
        parlourId: '',
        displayName: user.displayName ?? 'Developer',
        mustChangePassword: claims['mustChangePassword'] == true,
      );
    }

    final parlourId = (claims['parlourId'] as String? ?? '').trim();
    if (parlourId.isEmpty) {
      return CustomClaimsSession(
        uid: user.uid,
        email: user.email ?? '',
        role: TenantRole.none,
        parlourId: '',
        displayName: user.displayName ?? '',
      );
    }

    final memberSnap = await _firestore
        .collection('parlours')
        .doc(parlourId)
        .collection('members')
        .doc(user.uid)
        .get();

    if (!memberSnap.exists) {
      return CustomClaimsSession(
        uid: user.uid,
        email: user.email ?? '',
        role: TenantRole.none,
        parlourId: parlourId,
        displayName: user.displayName ?? '',
      );
    }

    final data = memberSnap.data() ?? const <String, dynamic>{};
    final active = data['active'] == true;
    final memberRole = (data['role'] as String? ?? '').toLowerCase();
    final role = !active
        ? TenantRole.none
        : (memberRole == 'admin' && claimRole == 'admin')
            ? TenantRole.admin
            : (memberRole == 'staff' && claimRole == 'staff')
                ? TenantRole.staff
                : TenantRole.none;

    return CustomClaimsSession(
      uid: user.uid,
      email: (data['email'] as String?) ?? user.email ?? '',
      role: role,
      parlourId: parlourId,
      displayName: (data['displayName'] as String?) ?? user.displayName ?? '',
      mustChangePassword: data['mustChangePassword'] == true ||
          claims['mustChangePassword'] == true,
    );
  }

  /// Replaces a temporary password on first login and clears `mustChangePassword`.
  Future<void> completeFirstLoginPasswordChange({
    required CustomClaimsSession session,
    required String newPassword,
  }) async {
    final user = _auth.currentUser;
    if (user == null) {
      throw StateError('No signed-in user.');
    }
    await user.updatePassword(newPassword);
    if (session.parlourId.isNotEmpty) {
      await _firestore
          .collection('parlours')
          .doc(session.parlourId)
          .collection('members')
          .doc(user.uid)
          .set({'mustChangePassword': false}, SetOptions(merge: true));
    }
  }
}
