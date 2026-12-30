enum AppEntrance {
  clientPortal, // /
  adminLogin, // /admin
  staffLogin, // /staff
  licensePortal, // /license
  publicBooking, // /book/:parlourId
}

enum TenantRole {
  developer,
  admin,
  staff,
  none,
}

class ParsedRoute {
  const ParsedRoute({
    required this.entrance,
    this.parlourId,
  });

  final AppEntrance entrance;
  final String? parlourId;
}

/// Parses both path (`/admin`) and hash (`/#/admin`) URLs consistently across
/// Web and mobile, preventing users from ever being dropped into the wrong panel.
class RouteGuard {
  RouteGuard._();

  static String _normalizeSegment(String raw) {
    var s = raw.trim().toLowerCase();
    if (s.startsWith('#')) s = s.substring(1);
    while (s.endsWith('/') && s.length > 1) {
      s = s.substring(0, s.length - 1);
    }
    if (!s.startsWith('/')) s = '/$s';
    return s;
  }

  static ParsedRoute parse({
    required String path,
    required String fragment,
  }) {
    final normFrag = fragment.trim().isEmpty ? '' : _normalizeSegment(fragment);
    final normPath = _normalizeSegment(path);

    // Prefer explicit hash fragment when present (Flutter default hash routing).
    final candidate =
        (normFrag.isNotEmpty && normFrag != '/') ? normFrag : normPath;

    if (candidate == '/license' || candidate.startsWith('/license/')) {
      return const ParsedRoute(entrance: AppEntrance.licensePortal);
    }
    if (candidate == '/admin' || candidate.startsWith('/admin/')) {
      return const ParsedRoute(entrance: AppEntrance.adminLogin);
    }
    if (candidate == '/staff' || candidate.startsWith('/staff/')) {
      return const ParsedRoute(entrance: AppEntrance.staffLogin);
    }
    if (candidate.startsWith('/book/')) {
      final rest = candidate.substring('/book/'.length).split('/').first.trim();
      if (rest.isNotEmpty) {
        return ParsedRoute(
          entrance: AppEntrance.publicBooking,
          parlourId: rest,
        );
      }
    }
    return const ParsedRoute(entrance: AppEntrance.clientPortal);
  }

  static ParsedRoute fromCurrentUrl() {
    return parse(
      path: Uri.base.path,
      fragment: Uri.base.fragment,
    );
  }

  /// Strictly checks whether a signed-in user's server-verified [role] may
  /// access the requested [entrance]. Never drops a user into the wrong panel.
  static bool canAccessEntrance({
    required TenantRole role,
    required AppEntrance entrance,
  }) {
    switch (entrance) {
      case AppEntrance.publicBooking:
        return true;
      case AppEntrance.licensePortal:
        return role == TenantRole.developer;
      case AppEntrance.adminLogin:
        return role == TenantRole.admin;
      case AppEntrance.staffLogin:
        return role == TenantRole.staff;
      case AppEntrance.clientPortal:
        return role == TenantRole.admin || role == TenantRole.staff;
    }
  }

  /// Returns a clear user-facing explanation when a signed-in user visits an
  /// entrance that does not match their server-verified role.
  static String deniedMessage({
    required TenantRole role,
    required AppEntrance entrance,
  }) {
    final target = switch (entrance) {
      AppEntrance.licensePortal => 'License Portal',
      AppEntrance.adminLogin => 'Admin Portal',
      AppEntrance.staffLogin => 'Staff Portal',
      AppEntrance.clientPortal => 'Parlour App',
      AppEntrance.publicBooking => 'Booking Page',
    };
    final roleName = switch (role) {
      TenantRole.developer => 'Developer',
      TenantRole.admin => 'Admin',
      TenantRole.staff => 'Staff',
      TenantRole.none => 'Unauthorized',
    };
    return 'Your account ($roleName) cannot access the $target. Please sign out and use the correct login URL.';
  }
}
