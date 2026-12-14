import 'package:flutter/material.dart';

import '../core/utils/app_utils.dart';
import '../services/commerce_repository.dart';
import '../services/shop_repository.dart';

class PasswordRecoveryScreen extends StatefulWidget {
  const PasswordRecoveryScreen({
    super.key,
    required this.accountId,
    required this.onCompleted,
  });

  final String accountId;
  final VoidCallback onCompleted;

  @override
  State<PasswordRecoveryScreen> createState() => _PasswordRecoveryScreenState();
}

class _PasswordRecoveryScreenState extends State<PasswordRecoveryScreen> {
  final _form = GlobalKey<FormState>();
  final _password = TextEditingController();
  bool _busy = false;
  bool _saved = false;
  String? _error;

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _complete({required bool save}) async {
    if (_busy || (save && !_form.currentState!.validate())) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final account = ShopRepository.instance;
      if (account.user?.id != widget.accountId) {
        throw StateError('Sesi pemulihan sudah berakhir. Minta tautan baru.');
      }
      if (save) {
        await CommerceRepository.instance.updatePassword(_password.text);
        if (mounted) setState(() => _saved = true);
      } else {
        await account.signOut();
        if (mounted) widget.onCompleted();
      }
    } catch (error) {
      if (mounted) setState(() => _error = friendlyError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Pemulihan Kata Sandi')),
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 460),
                child: _saved
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const Text('Kata sandi berhasil diperbarui.'),
                          const SizedBox(height: 16),
                          FilledButton(
                            onPressed: widget.onCompleted,
                            child: const Text('Lanjut ke Beranda'),
                          ),
                        ],
                      )
                    : Form(
                        key: _form,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            TextFormField(
                              controller: _password,
                              enabled: !_busy,
                              obscureText: true,
                              autofillHints: const [AutofillHints.newPassword],
                              textInputAction: TextInputAction.next,
                              decoration: const InputDecoration(
                                labelText: 'Kata sandi baru',
                                helperText: 'Minimal 8 karakter',
                              ),
                              validator: (value) => (value ?? '').length < 8
                                  ? 'Masukkan minimal 8 karakter.'
                                  : null,
                            ),
                            const SizedBox(height: 12),
                            TextFormField(
                              enabled: !_busy,
                              obscureText: true,
                              decoration: const InputDecoration(labelText: 'Ulangi kata sandi baru'),
                              validator: (value) => value == _password.text
                                  ? null
                                  : 'Kata sandi belum sama.',
                              onFieldSubmitted: (_) => _complete(save: true),
                            ),
                            if (_error != null) ...[
                              const SizedBox(height: 12),
                              Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                            ],
                            const SizedBox(height: 16),
                            FilledButton(
                              onPressed: _busy ? null : () => _complete(save: true),
                              child: const Text('Simpan Kata Sandi'),
                            ),
                            TextButton(
                              onPressed: _busy ? null : () => _complete(save: false),
                              child: const Text('Batalkan Pemulihan'),
                            ),
                          ],
                        ),
                      ),
              ),
            ),
          ),
        ),
      );
}
