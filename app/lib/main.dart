import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app.dart';

/// Entry point.
///
/// Deliberately thin: no business logic, no permissions prompts at startup. Android requires
/// microphone/Bluetooth grants at the moment of use, so asking on launch would be both
/// non-compliant and confusing.
void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ProviderScope(child: JarvisApp()));
}
