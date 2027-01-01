import 'package:opencord/core/model/permissions.dart';
import 'package:opencord/core/model/user.dart';
import 'package:opencord/core/providers/providers.dart';

/// What the current user may do with roles: whom they outrank and which
/// permissions they hold to give (Phase 1 plan §6.3).
class RoleRules {
  RoleRules(this.data) : _self = data.selfMember;

  final ServerData data;
  final Member? _self;

  PermissionContext? get _context =>
      _self == null ? null : data.contextFor(_self);

  /// @everyone included: the server wants a role above it.
  bool canManage(Role role) {
    if (role.pluginId != null) return false;
    final context = _context;
    if (context == null || !data.can(Permissions.manageRoles)) return false;
    return context.outranksRole(role.position);
  }

  /// Turning [bit] on or off both need holding it: the server checks every
  /// bit that changes.
  bool canChange(Permissions bit) {
    final context = _context;
    return context != null && canGrant(context.base, bit);
  }
}
