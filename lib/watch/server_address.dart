import 'package:shared_preferences/shared_preferences.dart';

/// The owner's PC on Tailscale. It answers only to this name, not to its
/// number, and `network_security_config.xml` allows plain http for it.
const defaultServerAddress = 'http://noam-desktop:8797';

/// The Steam Deck served the app until 6 December 2026. The connection dialog
/// saves the address it shows, so a phone may still hold the Deck's.
const _retiredHost = '100.98.120.41';

/// The address saved on this device, or null when the default applies. An
/// empty one means that the owner switched the connection off.
String? savedServerAddress(SharedPreferences prefs) {
  final saved = prefs.getString('watch.address');
  if (saved == null || Uri.tryParse(saved)?.host == _retiredHost) return null;
  return saved;
}
