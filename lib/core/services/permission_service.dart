import 'package:permission_handler/permission_handler.dart';

class PermissionService {
  Future<Map<String, PermissionStatus>> statuses() async => {
        'contacts': await Permission.contacts.status,
        'notifications': await Permission.notification.status,
        'microphone': await Permission.microphone.status,
      };

  Future<PermissionStatus> requestContacts() => Permission.contacts.request();
  Future<PermissionStatus> requestNotifications() => Permission.notification.request();
  Future<PermissionStatus> requestMicrophone() => Permission.microphone.request();
  Future<bool> openSystemSettings() => openAppSettings();
}
