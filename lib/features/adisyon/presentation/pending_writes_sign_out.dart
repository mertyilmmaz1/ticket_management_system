import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';
import '../application/pending_order_writes.dart';

/// "Çıkış Yap" onayının sonucu.
enum SignOutDecision {
  /// Vazgeçildi.
  cancel,

  /// Çıkılsın (yazılmakta olan ürün yok ya da bitmesi beklendi).
  proceed,

  /// Yazılmakta olan ürünler varken "Yine de çık" denildi.
  proceedAnyway,
}

/// Çıkış onayı. Bekleyen yazımlar kaydında ([PendingOrderWrites]) YAZILMAKTA
/// olan ürün varsa (ör. "Yine de çık" ile kapanan adisyon ekranının yeniden
/// denediği "Ayran") ürün adlarıyla uyarır: oturum kapanınca denemeler
/// kimliksiz gider ve sunucu reddeder; ürün kaydedilmeyebilir.
/// Seçenekler: "Vazgeç", "Bekle ve çık" (yazımlar bitince çıkılır) ve
/// "Yine de çık".
///
/// Yazılmış (onay bekleyen) ve doğrulanamamış girdiler sayılmaz: yazılmış
/// olan zaten sunucudadır; doğrulanamamış için çıkış bir şey değiştirmez.
Future<SignOutDecision> confirmSignOutWithPendingWrites(
  BuildContext context,
  PendingOrderWrites? writes,
) async {
  final running = writes?.running ?? const <PendingWrite>[];
  if (writes == null || running.isEmpty) {
    final ok = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: const Text('Çıkış yapılsın mı?'),
            content: const Text(
              'Bu cihazdaki oturum kapanır ve kayıtlı işletme seçimi silinir.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Vazgeç'),
              ),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.error,
                  foregroundColor: AppColors.white,
                ),
                onPressed: () => Navigator.pop(ctx, true),
                icon: const Icon(Icons.logout),
                label: const Text('Çıkış Yap'),
              ),
            ],
          ),
    );
    return ok == true ? SignOutDecision.proceed : SignOutDecision.cancel;
  }

  final choice = await showDialog<SignOutDecision>(
    context: context,
    builder:
        (ctx) => AlertDialog(
          title: const Text('Çıkış yapılsın mı?'),
          content: Text(
            'Kaydı süren ürünler var: ${pendingWriteLabels(running)}. Şimdi '
            'çıkarsanız kaydedilmeyebilir.\n\nBu cihazdaki oturum kapanır ve '
            'kayıtlı işletme seçimi silinir.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, SignOutDecision.cancel),
              child: const Text('Vazgeç'),
            ),
            TextButton(
              style: TextButton.styleFrom(foregroundColor: AppColors.error),
              onPressed:
                  () => Navigator.pop(ctx, SignOutDecision.proceedAnyway),
              child: const Text('Yine de çık'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, SignOutDecision.proceed),
              child: const Text('Bekle ve çık'),
            ),
          ],
        ),
  );
  if (choice != SignOutDecision.proceed) {
    return choice ?? SignOutDecision.cancel;
  }
  if (!context.mounted) return SignOutDecision.cancel;
  final done = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _WaitForWritesDialog(writes: writes),
  );
  return done == true ? SignOutDecision.proceed : SignOutDecision.cancel;
}

/// '"Ayran" ×1, "Kola" ×2' (kayıt sırasıyla).
String pendingWriteLabels(Iterable<PendingWrite> writes) =>
    writes.map((w) => w.label).join(', ');

/// Yazılmakta olan ürünler bitene kadar "Kaydediliyor…" gösterir; bitince
/// kendiliğinden kapanır (true). "Vazgeç": false.
class _WaitForWritesDialog extends StatefulWidget {
  const _WaitForWritesDialog({required this.writes});

  final PendingOrderWrites writes;

  @override
  State<_WaitForWritesDialog> createState() => _WaitForWritesDialogState();
}

class _WaitForWritesDialogState extends State<_WaitForWritesDialog> {
  bool _closed = false;

  @override
  void initState() {
    super.initState();
    widget.writes.addListener(_onChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => _onChanged());
  }

  @override
  void dispose() {
    widget.writes.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (!mounted || _closed) return;
    if (widget.writes.running.isEmpty) {
      _close(true);
    } else {
      setState(() {});
    }
  }

  void _close(bool done) {
    if (_closed) return;
    _closed = true;
    Navigator.of(context).pop(done);
  }

  @override
  Widget build(BuildContext context) {
    final running = widget.writes.running;
    return AlertDialog(
      title: const Text('Kaydediliyor…'),
      content: Row(
        children: [
          const SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(strokeWidth: 2.5),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Text(
              running.isEmpty
                  ? 'Kayıtlar tamamlandı.'
                  : '${pendingWriteLabels(running)} kaydediliyor. Kayıt '
                      'bitince çıkış yapılacak.',
            ),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => _close(false), child: const Text('Vazgeç')),
      ],
    );
  }
}
