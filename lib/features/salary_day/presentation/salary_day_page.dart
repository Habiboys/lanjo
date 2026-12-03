import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../app/theme/app_theme.dart';
import '../../../core/database/app_database.dart';
import '../../../core/money/money_formatter.dart';
import '../../../core/providers/core_providers.dart';
import '../../../core/providers/service_providers.dart';
import '../../../core/utils/date_utils.dart';
import '../../../core/widgets/lanjo_ui.dart';
import '../../bills/domain/bill_service.dart';

/// Unified Recurring Salary Settings & Connected Monthly Flow (`/plans/salary-day`).
class SalaryDayPage extends ConsumerStatefulWidget {
  const SalaryDayPage({
    super.key,
    this.initialAmount,
    this.sourceTransactionId,
  });

  final int? initialAmount;
  final String? sourceTransactionId;

  @override
  ConsumerState<SalaryDayPage> createState() => _SalaryDayPageState();
}

class _SalaryDayPageState extends ConsumerState<SalaryDayPage> {
  late final TextEditingController _salaryCtrl;
  int? _paydayDay;
  String? _walletId;
  bool _autoCredit = true;
  bool _recordThisPeriod = false;
  bool _initializedFromSettings = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final settings = ref.read(appSettingsProvider).valueOrNull;
    final wallets = ref.read(activeWalletsProvider);
    _salaryCtrl = TextEditingController(
      text: (widget.initialAmount ?? settings?.monthlySalary ?? '').toString(),
    );
    _syncLocalFields(settings, wallets);
  }

  void _syncLocalFields(
    AppSettingRecord? settings,
    List<AccountRecord> wallets,
  ) {
    if (_initializedFromSettings || settings == null) return;
    _initializedFromSettings = true;
    _paydayDay = settings.paydayDay;
    _autoCredit = settings.autoCreditSalary;
    if ((_salaryCtrl.text.trim().isEmpty || widget.initialAmount == null) &&
        settings.monthlySalary != null) {
      _salaryCtrl.text = settings.monthlySalary.toString();
    }
    if (settings.defaultWalletId != null &&
        wallets.any((w) => w.id == settings.defaultWalletId)) {
      _walletId = settings.defaultWalletId;
    } else if (wallets.isNotEmpty) {
      _walletId = wallets.first.id;
    }
  }

  @override
  void dispose() {
    _salaryCtrl.dispose();
    super.dispose();
  }

  Future<void> _saveSalarySettings() async {
    if (_saving) return;
    final salary = int.tryParse(_salaryCtrl.text.trim());
    if (salary == null || salary <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Masukkan nominal gaji bulanan yang valid.')),
      );
      return;
    }
    setState(() => _saving = true);
    try {
      final db = ref.read(appDatabaseProvider);
      if (_walletId != null) {
        await (db.update(db.appSettings)..where((s) => s.id.equals('default')))
            .write(
          AppSettingsCompanion(
            defaultWalletId: Value(_walletId),
            updatedAt: Value(DateTime.now()),
          ),
        );
      }

      await ref.read(billServiceProvider).syncSalarySchedule(
            paydayDay: _paydayDay,
            monthlySalary: salary,
            walletId: _walletId,
            autoCreditSalary: _autoCredit,
            recordCurrentPeriodNow: _recordThisPeriod,
          );
      await ref
          .read(budgetServiceProvider)
          .realignMonthlyBudgetsToPayday(paydayDay: _paydayDay);

      ref.invalidate(budgetProgressesProvider);
      ref.invalidate(upcomingIncomeSchedulesProvider);
      ref.invalidate(safeToSpendProvider);

      if (!mounted) return;
      setState(() => _recordThisPeriod = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _autoCredit
                ? 'Pengaturan gaji disimpan! Masuk otomatis dijadwalkan setiap ${_paydayDay != null ? 'tgl $_paydayDay' : 'akhir bulan'}.'
                : 'Pengaturan gaji disimpan (mode catat manual).',
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _confirmIncomeReceived(BillOccurrenceView item) async {
    final amtCtrl =
        TextEditingController(text: item.remainingAmount.toString());
    final accepted = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Terima ${item.bill.name}'),
        content: TextField(
          controller: amtCtrl,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(
            labelText: 'Nominal gaji diterima (Rp)',
            helperText: 'Otomatis menambah saldo dompet & menjadwalkan bulan depan.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Batal'),
          ),
          FilledButton(
            onPressed: () {
              final amt = int.tryParse(amtCtrl.text.trim()) ?? 0;
              if (amt > 0) Navigator.pop(ctx, amt);
            },
            child: const Text('Konfirmasi Terima'),
          ),
        ],
      ),
    );
    amtCtrl.dispose();
    if (accepted == null || !mounted) return;

    await ref.read(billServiceProvider).confirmPayment(
          occurrenceId: item.occurrence.id,
          actualAmount: accepted,
          allowNegativeBalance: true,
        );
    ref.invalidate(upcomingIncomeSchedulesProvider);
    ref.invalidate(safeToSpendProvider);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Pemasukan ${item.bill.name} (+${MoneyFormatter.format(accepted)}) tercatat ke dompet!',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final settings = ref.watch(appSettingsProvider).valueOrNull;
    final wallets = ref.watch(activeWalletsProvider);
    _syncLocalFields(settings, wallets);

    final incomeSchedules =
        ref.watch(upcomingIncomeSchedulesProvider).valueOrNull ?? const [];
    final sts = ref.watch(safeToSpendProvider).valueOrNull;
    final budgets = ref.watch(budgetProgressesProvider).valueOrNull ?? const [];
    final totalBudgeted =
        budgets.fold<int>(0, (s, b) => s + b.effectiveLimit);

    final effectiveWallet = (_walletId != null &&
            wallets.any((w) => w.id == _walletId))
        ? _walletId
        : (wallets.isNotEmpty ? wallets.first.id : null);

    return Scaffold(
      appBar: AppBar(title: const Text('Gaji Rutin & Jadwal')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
        children: [
          for (final item in incomeSchedules) ...[
            Card(
              color: ArusColors.income.withValues(alpha: 0.1),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(
                          LucideIcons.banknote,
                          color: ArusColors.income,
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            item.bill.name,
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 16,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        Text(
                          '+${MoneyFormatter.format(item.remainingAmount)}',
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            color: ArusColors.income,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Jadwal: ${ArusDateUtils.formatShortDate(item.occurrence.dueDate)} • Dompet: ${item.wallet?.name ?? '-'} • '
                      '${(settings?.autoCreditSalary ?? true) ? 'Masuk Otomatis' : 'Manual'}',
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        FilledButton.icon(
                          onPressed: () => _confirmIncomeReceived(item),
                          icon: const Icon(LucideIcons.checkCircle2, size: 17),
                          label: const Text('Catat Masuk Sekarang'),
                        ),
                        TextButton(
                          onPressed: () async {
                            await ref
                                .read(billServiceProvider)
                                .skipOccurrence(item.occurrence.id);
                            ref.invalidate(upcomingIncomeSchedulesProvider);
                          },
                          child: const Text('Lewati'),
                        ),
                        IconButton(
                          tooltip: 'Hapus jadwal gaji',
                          icon: const Icon(LucideIcons.trash2, size: 18),
                          onPressed: () async {
                            await ref
                                .read(billServiceProvider)
                                .cancelBill(item.bill.id);
                            ref.invalidate(upcomingIncomeSchedulesProvider);
                          },
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
          ],

          // Editable Salary Configuration
          LanjoSurface(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Atur / Edit Gaji Bulanan',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Ubah kapan saja saat naik gaji atau pindah kerja. Periode anggaran dan jadwal pemasukan otomatis menyesuaikan.',
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: _salaryCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Nominal Gaji Bulanan (Rp)',
                    hintText: 'Contoh: 5000000',
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<int?>(
                  isExpanded: true,
                  value: _paydayDay,
                  decoration: const InputDecoration(
                    labelText: 'Tanggal Gajian Tiap Bulan',
                  ),
                  items: [
                    const DropdownMenuItem<int?>(
                      value: null,
                      child: Text('Akhir bulan kalender'),
                    ),
                    for (var d = 1; d <= 31; d++)
                      DropdownMenuItem<int?>(
                        value: d,
                        child: Text('Setiap tanggal $d'),
                      ),
                  ],
                  onChanged: (v) => setState(() => _paydayDay = v),
                ),
                if (wallets.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String?>(
                    isExpanded: true,
                    value: effectiveWallet,
                    decoration: const InputDecoration(
                      labelText: 'Dompet Tujuan Gaji',
                    ),
                    items: [
                      for (final w in wallets)
                        DropdownMenuItem<String?>(
                          value: w.id,
                          child: Text(w.name, overflow: TextOverflow.ellipsis),
                        ),
                    ],
                    onChanged: (v) => setState(() => _walletId = v),
                  ),
                ],
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Otomatis catat pemasukan saat gajian'),
                  subtitle: const Text(
                    'Saldo dompet & pemasukan bulan ini otomatis bertambah saat tanggal gajian tiba.',
                  ),
                  value: _autoCredit,
                  onChanged: (v) => setState(() => _autoCredit = v),
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text('Catat gaji periode ini sekarang juga'),
                  subtitle: const Text(
                    'Centang hanya jika gaji bulan berjalan belum masuk ke saldo dompet.',
                  ),
                  value: _recordThisPeriod,
                  onChanged: (v) =>
                      setState(() => _recordThisPeriod = v ?? false),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: _saving ? null : _saveSalarySettings,
                    icon: const Icon(LucideIcons.save, size: 17),
                    label: Text(
                      _saving ? 'Menyimpan...' : 'Simpan Pengaturan Gaji',
                    ),
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 16),

          // Unified Connected Flow (no duplicate 50/30/20 boxes)
          LanjoSurface(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Alur Pengelolaan Gaji Terhubung',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Semua pembagian gaji langsung terhubung ke modul aslinya tanpa input ganda:',
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                _ConnectedFlowTile(
                  icon: LucideIcons.calendarClock,
                  color: ArusColors.warning,
                  title: '1. Tagihan Tetap Periode Ini',
                  subtitle: 'Langsung dikunci dari dana likuid sebelum jajan',
                  value: MoneyFormatter.format(sts?.unpaidBillsCommitment ?? 0),
                  onTap: () => context.push('/plans/bills'),
                ),
                const Divider(),
                _ConnectedFlowTile(
                  icon: LucideIcons.piggyBank,
                  color: ArusColors.income,
                  title: '2. Komitmen Target Tabungan',
                  subtitle: 'Setoran bulanan otomatis mengurangi Safe-to-Spend',
                  value: MoneyFormatter.format(sts?.pendingGoalSavings ?? 0),
                  onTap: () => context.push('/plans/goals'),
                ),
                const Divider(),
                _ConnectedFlowTile(
                  icon: LucideIcons.pieChart,
                  color: context.lanjoPrimary,
                  title: '3. Anggaran Kategori & Overview',
                  subtitle: '${budgets.length} anggaran aktif • Donut chart & AI Auto-Budget',
                  value: MoneyFormatter.format(totalBudgeted),
                  onTap: () => context.push('/plans/budgets'),
                ),
                const Divider(),
                _ConnectedFlowTile(
                  icon: LucideIcons.shieldCheck,
                  color: ArusColors.transfer,
                  title: '4. Sisa Aman Dibelanjakan / Hari',
                  subtitle:
                      '${sts?.remainingDays ?? 1} hari tersisa • Bebas ${MoneyFormatter.formatCompact(sts?.freeFunds ?? 0)}',
                  value:
                      '${MoneyFormatter.formatCompact(sts?.dailySafeSpend ?? 0)}/hr',
                  onTap: () => context.push('/plans/budgets'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ConnectedFlowTile extends StatelessWidget {
  const _ConnectedFlowTile({
    required this.icon,
    required this.color,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onTap,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String subtitle;
  final String value;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            LanjoIconBox(icon: icon, color: color, size: 38, iconSize: 18),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(subtitle, style: theme.textTheme.bodySmall),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  value,
                  style: lanjoMoneyStyle(context, fontSize: 13.5, color: color),
                ),
                Icon(
                  LucideIcons.chevronRight,
                  size: 14,
                  color: context.lanjoSubtle,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
