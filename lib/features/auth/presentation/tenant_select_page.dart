import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/constants.dart';
import '../../../core/errors/user_message.dart';
import '../../../core/providers/app_providers.dart';
import '../../../core/responsive/responsive.dart';
import '../../../core/router/app_router.dart';
import '../../../core/shell/app_shell.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/models/tenant.dart';

/// İşletme (şube) seçim ekranı. Birden fazla şube destekler; yeni şube
/// eklendiğinde varsayılan masa + menü seed'i TenantRepository içinde çalışır.
///
/// Seçim cihazda hatırlanır ([TenantSelectionStore]). Bu sayfa doğrudan
/// açıldığında (ör. web'de /products yenilendiğinde) kayıtlı şube hâlâ
/// geçerliyse kullanıcıya tekrar sorulmadan ana sayfaya geçilir.
class TenantSelectPage extends ConsumerStatefulWidget {
  const TenantSelectPage({super.key});

  @override
  ConsumerState<TenantSelectPage> createState() => _TenantSelectPageState();
}

class _TenantSelectPageState extends ConsumerState<TenantSelectPage> {
  bool _restoreChecked = false;
  bool _restoring = false;
  bool _creating = false;

  /// Splash denemediyse (doğrudan bu sayfaya gelindiyse) ve henüz seçili
  /// işletme yoksa kayıtlı seçimi bir kez geri yüklemeyi dene.
  void _maybeRestore() {
    if (_restoreChecked) return;
    _restoreChecked = true;
    if (TenantSelectionStore.restoreAttempted) return;
    if (ref.read(tenantIdProvider) != null) return;
    _restoring = true;
    unawaited(_restore());
  }

  Future<void> _restore() async {
    final tenant = await TenantSelectionStore.restore(
      ref.read(tenantRepositoryProvider),
    );
    if (!mounted) return;
    if (tenant != null) {
      _applySelection(tenant, persist: false);
      return;
    }
    setState(() => _restoring = false);
  }

  void _applySelection(Tenant t, {bool persist = true}) {
    ref.read(tenantIdProvider.notifier).state = t.id;
    ref.read(tenantNameProvider.notifier).state = t.name;
    if (persist) unawaited(TenantSelectionStore.save(t));
    context.go(AppRouter.home);
  }

  Future<void> _showAddTenantDialog() async {
    if (_creating) return;
    final name = await showDialog<String>(
      context: context,
      builder: (_) => const _AddTenantDialog(),
    );
    if (name == null || name.isEmpty || !mounted) return;

    setState(() => _creating = true);
    try {
      final tenant = await ref.read(tenantRepositoryProvider).addTenant(name);
      if (!mounted) return;
      _applySelection(tenant);
    } catch (e) {
      if (!mounted) return;
      setState(() => _creating = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('İşletme eklenemedi: ${userMessage(e)}')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = ref.watch(currentUserProvider);
    if (auth.isLoading) {
      return const _CenteredStatus();
    }
    if (auth.valueOrNull == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) context.go(AppRouter.login);
      });
      return const Scaffold(body: SizedBox.shrink());
    }

    _maybeRestore();
    if (_restoring) {
      return const _CenteredStatus(message: 'Son kullanılan işletme açılıyor…');
    }
    if (_creating) {
      return const _CenteredStatus(message: 'İşletme oluşturuluyor…');
    }

    final tenantsAsync = ref.watch(_tenantsStreamProvider);
    final tenants = [...?tenantsAsync.valueOrNull]
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

    final Widget body;
    if (tenantsAsync.hasError && !tenantsAsync.hasValue) {
      body = _ErrorBody(
        message: userMessage(tenantsAsync.error!),
        onRetry: () => ref.invalidate(_tenantsStreamProvider),
      );
    } else if (!tenantsAsync.hasValue) {
      // Yüklenirken "Henüz işletme yok" yanıp sönmesin.
      body = const Center(child: CircularProgressIndicator());
    } else if (tenants.isEmpty) {
      body = _EmptyTenantListBody(onAddTenant: _showAddTenantDialog);
    } else {
      // En az bir şube varken "Yeni işletme" yalnızca AppBar aksiyonunda:
      // garson tabletinde listedeki büyük kart yanlışlıkla şube açtırmasın.
      body = _TenantList(tenants: tenants, onSelect: _applySelection);
    }

    return Scaffold(
      appBar: AppBar(
        shape: const Border(bottom: BorderSide(color: AppColors.outlineSoft)),
        title: const Row(
          children: [
            BrandMark(size: 34, showWordmark: false),
            SizedBox(width: 12),
            Flexible(
              child: Text(
                'İşletme Seçin',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        actions: [
          if (tenants.isNotEmpty)
            IconButton(
              tooltip: 'Yeni işletme',
              icon: const Icon(Icons.add_business_outlined),
              onPressed: _showAddTenantDialog,
            ),
          IconButton(
            tooltip: 'Çıkış',
            icon: const Icon(Icons.logout_rounded),
            onPressed: () => confirmSignOut(context, ref),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: SafeArea(child: body),
      bottomNavigationBar: const SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.fromLTRB(16, 6, 16, 10),
          child: AppVersionText(),
        ),
      ),
    );
  }
}

final _tenantsStreamProvider = StreamProvider.autoDispose<List<Tenant>>((ref) {
  final user = ref.watch(currentUserProvider).value;
  if (user == null) return const Stream.empty();
  return ref.read(tenantRepositoryProvider).streamTenants();
});

/// Telefonda tam genişlik liste satırları; tablet/masaüstünde en az ~260 px
/// genişlikli kartlardan oluşan ızgara. İsimler en fazla 2 satır, kelime
/// sınırından kırılır, sığmazsa "…" ile kesilir.
class _TenantList extends StatelessWidget {
  const _TenantList({required this.tenants, required this.onSelect});

  final List<Tenant> tenants;
  final ValueChanged<Tenant> onSelect;

  static const double _minCardWidth = 260;
  static const double _spacing = 16;
  static const double _maxContentWidth = 1120;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final isPhone = screenClassForWidth(constraints.maxWidth).isPhone;

        if (isPhone) {
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
            children: [
              const _Intro(),
              const SizedBox(height: 14),
              for (var i = 0; i < tenants.length; i++) ...[
                if (i > 0) const SizedBox(height: 12),
                _TenantListTile(
                  tenant: tenants[i],
                  onTap: () => onSelect(tenants[i]),
                ),
              ],
            ],
          );
        }

        const padding = AppConstants.screenPadding;
        final contentWidth = math.min(
          constraints.maxWidth - padding * 2,
          _maxContentWidth,
        );
        final crossCount = math.max(
          1,
          ((contentWidth + _spacing) / (_minCardWidth + _spacing)).floor(),
        );

        return Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: _maxContentWidth + padding * 2,
            ),
            child: CustomScrollView(
              slivers: [
                const SliverPadding(
                  padding: EdgeInsets.fromLTRB(padding, padding, padding, 16),
                  sliver: SliverToBoxAdapter(child: _Intro()),
                ),
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(
                    padding,
                    0,
                    padding,
                    padding,
                  ),
                  sliver: SliverGrid(
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: crossCount,
                      mainAxisSpacing: _spacing,
                      crossAxisSpacing: _spacing,
                      mainAxisExtent: 184,
                    ),
                    delegate: SliverChildBuilderDelegate((context, i) {
                      final t = tenants[i];
                      return _TenantCard(tenant: t, onTap: () => onSelect(t));
                    }, childCount: tenants.length),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _Intro extends StatelessWidget {
  const _Intro();

  @override
  Widget build(BuildContext context) {
    return Text(
      'Çalışmak istediğiniz şubeyi seçin.',
      style: Theme.of(context).textTheme.bodyLarge?.copyWith(
        color: AppColors.textSecondary,
        fontWeight: FontWeight.w600,
      ),
    );
  }
}

/// Şube ikonu: turuncu karo içinde siyah mağaza ikonu.
class _BranchIcon extends StatelessWidget {
  const _BranchIcon({this.size = 48});

  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: AppColors.brandOrange,
        borderRadius: BorderRadius.circular(size * 0.28),
      ),
      child: Icon(Icons.storefront, color: AppColors.ink, size: size * 0.54),
    );
  }
}

String _displayName(Tenant t) =>
    t.name.trim().isEmpty ? 'İsimsiz işletme' : t.name;

class _TenantListTile extends StatelessWidget {
  const _TenantListTile({required this.tenant, required this.onTap});

  final Tenant tenant;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 76),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Row(
              children: [
                const _BranchIcon(size: 48),
                const SizedBox(width: 14),
                Expanded(
                  child: Text(
                    _displayName(tenant),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    softWrap: true,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      color: AppColors.textPrimary,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                const Icon(Icons.chevron_right, color: AppColors.textMuted),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TenantCard extends StatelessWidget {
  const _TenantCard({required this.tenant, required this.onTap});

  final Tenant tenant;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const _BranchIcon(size: 56),
              const SizedBox(height: 14),
              Flexible(
                child: Text(
                  _displayName(tenant),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  softWrap: true,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                    color: AppColors.textPrimary,
                    fontSize: 20,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EmptyTenantListBody extends StatelessWidget {
  const _EmptyTenantListBody({required this.onAddTenant});

  final VoidCallback onAddTenant;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(AppConstants.screenPadding),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const _BranchIcon(size: 64),
              const SizedBox(height: 16),
              Text(
                'Henüz işletme yok.',
                style: theme.textTheme.titleLarge,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 6),
              Text(
                'Başlamak için yeni bir işletme oluşturun.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: AppColors.textSecondary,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 24),
              SizedBox(
                width: double.infinity,
                height: AppConstants.minTouchTarget,
                child: ElevatedButton.icon(
                  onPressed: onAddTenant,
                  icon: const Icon(Icons.add_business_outlined),
                  label: const Text('Yeni işletme ekle'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ErrorBody extends StatelessWidget {
  const _ErrorBody({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(AppConstants.screenPadding),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.cloud_off_outlined,
                size: 48,
                color: AppColors.error,
              ),
              const SizedBox(height: 12),
              Text(
                'İşletmeler yüklenemedi',
                style: Theme.of(context).textTheme.titleLarge,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 6),
              Text(
                message,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
              const SizedBox(height: 20),
              ElevatedButton.icon(
                onPressed: onRetry,
                icon: const Icon(Icons.refresh),
                label: const Text('Tekrar Dene'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Ortada spinner + isteğe bağlı açıklama (geri yükleme / oluşturma).
class _CenteredStatus extends StatelessWidget {
  const _CenteredStatus({this.message});

  final String? message;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            if (message != null) ...[
              const SizedBox(height: 16),
              Text(
                message!,
                textAlign: TextAlign.center,
                style: Theme.of(
                  context,
                ).textTheme.bodyLarge?.copyWith(color: AppColors.textSecondary),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Yeni işletme adı. Controller dialog'un kendi state'inde yaşar (kapanış
/// animasyonu sırasında dispose edilmiş controller hatası olmasın).
class _AddTenantDialog extends StatefulWidget {
  const _AddTenantDialog();

  @override
  State<_AddTenantDialog> createState() => _AddTenantDialogState();
}

class _AddTenantDialogState extends State<_AddTenantDialog> {
  final _controller = TextEditingController();

  bool get _valid => _controller.text.trim().isNotEmpty;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    if (!_valid) return;
    Navigator.pop(context, _controller.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Yeni İşletme'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _controller,
            autofocus: true,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(
              labelText: 'İşletme adı',
              hintText: 'örn. Tantunici · Şube 1',
            ),
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _submit(),
          ),
          const SizedBox(height: 10),
          Text(
            'Eklenince varsayılan masalar ve örnek menü otomatik oluşturulur.',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              fontSize: 13,
              color: AppColors.textSecondary,
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('İptal'),
        ),
        FilledButton(
          onPressed: _valid ? _submit : null,
          child: const Text('Oluştur'),
        ),
      ],
    );
  }
}
