import 'package:permission_handler/permission_handler.dart';

import 'android_bridge.dart';

class PermissionService {
  Future<Map<String, PermissionStatus>> statuses() async => {
        'contacts': await Permission.contacts.status,
        'phone': await Permission.phone.status,
        'notifications': await Permission.notification.status,
        'microphone': await Permission.microphone.status,
        'camera': await Permission.camera.status,
      };

  Future<PermissionStatus> requestContacts() => Permission.contacts.request();
  Future<PermissionStatus> requestPhone() => Permission.phone.request();
  Future<PermissionStatus> requestNotifications() => Permission.notification.request();
  Future<PermissionStatus> requestMicrophone() => Permission.microphone.request();
  Future<PermissionStatus> requestCamera() => Permission.camera.request();
  Future<bool> openSystemSettings() => openAppSettings();

  /// Requests every missing runtime permission in one sequential flow and then
  /// launches the direct system Allow dialog for unrestricted background activity
  /// (battery optimization) if still restricted. Returns updated statuses.
  Future<Map<String, PermissionStatus>> requestAllNeeded({AndroidBridge? bridge}) async {
    final permissions = <Permission>[
      Permission.microphone,
      Permission.notification,
      Permission.phone,
      Permission.camera,
      Permission.contacts,
    ];
    for (final perm in permissions) {
      final st = await perm.status;
      if (!st.isGranted && !st.isPermanentlyDenied) {
        await perm.request();
      }
    }
    final b = bridge ?? AndroidBridge();
    try {
      final readiness = await b.getBackgroundReadiness();
      if (!readiness.canDrawOverlays) {
        await b.openOverlaySettings();
      } else if (!readiness.ignoringBatteryOptimizations) {
        await b.openBatterySettings();
      } else if (!readiness.canUseFullScreenIntent) {
        await b.openFullScreenIntentSettings();
      } else if (!readiness.canScheduleExactAlarms) {
        await b.openExactAlarmSettings();
      }
    } catch (_) {}
    return statuses();
  }
}
