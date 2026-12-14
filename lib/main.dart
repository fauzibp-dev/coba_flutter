import 'dart:async';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'app.dart';
import 'core/config/backend_config.dart';
import 'core/config/neon_http_client.dart';
import 'core/config/supabase_config.dart';
import 'services/client_error_reporter.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    ClientErrorReporter.instance.record(details.exception,
        trace: details.stack, source: 'flutter_framework',
        screen: details.context?.toString() ?? '');
  };
  PlatformDispatcher.instance.onError = (error, trace) {
    ClientErrorReporter.instance.record(error,
        trace: trace, source: 'platform_uncaught');
    return true;
  };
  ErrorWidget.builder = (details) => Material(
    color: const Color(0xFFFFF5F5),
    child: Center(child: Padding(
      padding: const EdgeInsets.all(20),
      child: Text('Tampilan mengalami kendala. Silakan kembali dan buka lagi.\n'
          '${details.exceptionAsString()}',
          textAlign: TextAlign.center,
          maxLines: 6, overflow: TextOverflow.ellipsis),
    )),
  );
  // Orders and chat use Indonesian date symbols in DateFormat.
  await initializeDateFormatting('id_ID');
  await Supabase.initialize(
    url: SupabaseConfig.url,
    publishableKey: SupabaseConfig.publishableKey,
    authOptions: const FlutterAuthClientOptions(authFlowType: AuthFlowType.pkce),
    httpClient: NeonHttpClient(
      authProject: Uri.parse(SupabaseConfig.url),
      gateway: BackendConfig.gateway,
      publishableKey: SupabaseConfig.publishableKey,
    ),
  );
  final recoveryAccount = ValueNotifier<String?>(null);
  Supabase.instance.client.auth.onAuthStateChange.listen(
    (state) {
      final accountId = state.session?.user.id;
      if (state.event == AuthChangeEvent.passwordRecovery && accountId != null) {
        recoveryAccount.value = accountId;
      } else if (state.event == AuthChangeEvent.signedOut ||
          (accountId != null && recoveryAccount.value != accountId)) {
        recoveryAccount.value = null;
      }
      if (state.session != null) unawaited(ClientErrorReporter.instance.flush());
    },
    onError: (Object _, StackTrace _) {
      ClientErrorReporter.instance.record(
        StateError('Sesi autentikasi gagal diperbarui.'),
        source: 'auth_session',
      );
    },
  );
  unawaited(ClientErrorReporter.instance.flush());
  runApp(ShopMartApp(recoveryAccount: recoveryAccount));
}
