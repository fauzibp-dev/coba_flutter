import 'package:flutter/foundation.dart';

class SupabaseConfig {
  static const url = String.fromEnvironment(
    'SUPABASE_URL',
    defaultValue: 'https://upciaiqtbinvchdmvkek.supabase.co',
  );

  static const publishableKey = String.fromEnvironment(
    'SUPABASE_PUBLISHABLE_KEY',
    defaultValue: 'sb_publishable_8WcXLNJ9kxnOvJogE4UXag_OTMzTJ5M',
  );

  static String? get passwordRecoveryRedirect {
    if (kIsWeb) return null;
    return switch (defaultTargetPlatform) {
      TargetPlatform.android || TargetPlatform.iOS =>
        'com.fauzibondanp.shopmart://auth-callback',
      _ => null,
    };
  }

  const SupabaseConfig._();
}
