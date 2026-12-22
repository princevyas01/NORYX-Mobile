import 'package:permission_handler/permission_handler.dart';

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
}
