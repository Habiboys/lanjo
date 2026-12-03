import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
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
import '../../../core/widgets/empty_state_card.dart';
import '../../../core/widgets/lanjo_ui.dart';
import '../../../core/widgets/swipe_action_card.dart';
import '../../ai_assistant/domain/ai_finance_service.dart';
import '../../safe_to_spend/domain/safe_to_spend_service.dart';
import '../domain/budget_service.dart';

/// Budget management page with Donut Allocation Overview, AI Auto-Budget,
/// explicit active period dates, automatic month rollover, and swipe edit/delete (FR-08).
class BudgetsPage extends ConsumerWidget {
  const BudgetsPage({super.key});

  String _periodLabel(String periodType) {
    return switch (periodType) {
      'daily' => 'Harian',
      'weekly' => 'Mingguan',
      'custom' => 'Kustom',
      _ => 'Bulanan',
    };
  }

  Future<void> _showBudgetFormDialog(
    BuildContext context,
    WidgetRef ref, {
    BudgetRecord? existing,
  }) async {
    final cats = (ref.read(categoriesProvider).valueOrNull ?? const [])
        .where((c) => !c.isArchived && c.kind == 'expense')
        .toList();
    if (cats.isEmpty) return;

    final settings = ref.read(appSettingsProvider).valueOrNull;
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final limitCtrl = TextEditingController(
      text: existing != null ? existing.limitAmount.toString() : '',
    );
    String? categoryId = existing != null
        ? (existing.categoryId != null && cats.any((c) => c.id == existing.categoryId)
            ? existing.categoryId
            : null)
        : cats.first.id;
    String periodType = existing?.periodType ?? 'monthly';
    bool rollover = existing?.rolloverEnabled ?? false;
    int? recommended;
    final isEditing = existing != null;

    final now = DateTime.now();
    final initialBounds = isEditing
        ? (start: existing.startDate, end: existing.endDate)
        : BudgetService.resolvePeriodBounds(
            periodType: periodType,
            anchor: now,
            paydayDay: settings?.paydayDay,
          );
    DateTime customStart = initialBounds.start;
    DateTime customEnd = initialBounds.end;

    ({DateTime start, DateTime end}) currentBounds() {
      if (periodType == 'custom') {
        final s = DateTime(customStart.year, customStart.month, customStart.day);
        final e = DateTime(customEnd.year, customEnd.month, customEnd.day, 23, 59, 59);
        return (start: s, end: e.isBefore(s) ? s.add(const Duration(hours: 23, minutes: 59, seconds: 59)) : e);
      }
      if (isEditing && existing.periodType == periodType && !now.isAfter(existing.endDate)) {
        return (start: existing.startDate, end: existing.endDate);
      }
      return BudgetService.resolvePeriodBounds(
        periodType: periodType,
        anchor: now,
        paydayDay: settings?.paydayDay,
      );
    }

    Future<void> loadRec(String? catId, void Function(void Function()) setState) async {
      if (catId == null) return;
      final rec = await ref.read(budgetServiceProvider).recommendMonthlyBudget(catId);
      setState(() => recommended = rec > 0 ? rec : null);
    }

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) {
          final previewBounds = currentBounds();
          return AlertDialog(
            title: Text(isEditing ? 'Edit Anggaran' : 'Buat Anggaran'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  DropdownButtonFormField<String?>(
                    isExpanded: true,
                    value: categoryId,
                    decoration: const InputDecoration(labelText: 'Kategori'),
                    items: [
                      const DropdownMenuItem<String?>(
                        value: null,
                        child: Text('Semua Kategori'),
                      ),
                      for (final c in cats)
                        DropdownMenuItem<String?>(
                          value: c.id,
                          child: Text(c.name, overflow: TextOverflow.ellipsis),
                        ),
                    ],
                    onChanged: (v) {
                      setState(() {
                        categoryId = v;
                        if (nameCtrl.text.isEmpty && v != null) {
                          nameCtrl.text = cats.firstWhere((c) => c.id == v).name;
                        }
                      });
                      loadRec(v, setState);
                    },
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Nama anggaran',
                      hintText: 'Contoh: Makanan Bulanan',
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: limitCtrl,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: 'Batas anggaran (Rp)',
                      helperText: recommended != null
                          ? 'Saran historis: ${MoneyFormatter.format(recommended!)}'
                          : null,
                    ),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    isExpanded: true,
                    value: periodType,
                    decoration: const InputDecoration(labelText: 'Periode'),
                    items: const [
                      DropdownMenuItem(
                        value: 'monthly',
                        child: Text('Bulanan (Otomatis reset periode baru)'),
                      ),
                      DropdownMenuItem(value: 'weekly', child: Text('Mingguan')),
                      DropdownMenuItem(value: 'daily', child: Text('Harian')),
                      DropdownMenuItem(value: 'custom', child: Text('Rentang Kustom')),
                    ],
                    onChanged: (v) {
                      if (v != null) setState(() => periodType = v);
                    },
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Berlaku: ${ArusDateUtils.formatShortDate(previewBounds.start)} – ${ArusDateUtils.formatShortDate(previewBounds.end)}',
                    style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                          color: Theme.of(ctx).colorScheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                  ),
                  if (periodType == 'custom') ...[
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () async {
                              final picked = await showDatePicker(
                                context: ctx,
                                initialDate: customStart,
                                firstDate: DateTime(2020),
                                lastDate: DateTime(2035),
                              );
                              if (picked != null) {
                                setState(() {
                                  customStart = picked;
                                  if (customEnd.isBefore(customStart)) {
                                    customEnd = customStart;
                                  }
                                });
                              }
                            },
                            child: Text(
                              'Mulai: ${ArusDateUtils.formatShortDate(customStart)}',
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () async {
                              final picked = await showDatePicker(
                                context: ctx,
                                initialDate: customEnd.isBefore(customStart)
                                    ? customStart
                                    : customEnd,
                                firstDate: customStart,
                                lastDate: DateTime(2035),
                              );
                              if (picked != null) {
                                setState(() => customEnd = picked);
                              }
                            },
                            child: Text(
                              'Selesai: ${ArusDateUtils.formatShortDate(customEnd)}',
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                  if (periodType != 'custom')
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Aktifkan rollover sisa anggaran'),
                      subtitle: const Text(
                        'Sisa anggaran yang tidak terpakai diteruskan ke periode berikutnya.',
                      ),
                      value: rollover,
                      onChanged: (v) => setState(() => rollover = v),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Batal'),
              ),
              FilledButton(
                onPressed: () async {
                  final limit = int.tryParse(limitCtrl.text.trim()) ?? 0;
                  if (limit <= 0) return;
                  final bounds = currentBounds();

                  final name = nameCtrl.text.trim().isNotEmpty
                      ? nameCtrl.text.trim()
                      : (categoryId == null
                          ? 'Anggaran Umum'
                          : cats.firstWhere((c) => c.id == categoryId).name);

                  final svc = ref.read(budgetServiceProvider);
                  if (isEditing) {
                    await svc.updateBudget(
                      budgetId: existing.id,
                      name: name,
                      categoryId: categoryId,
                      limitAmount: limit,
                      periodType: periodType,
                      startDate: bounds.start,
                      endDate: bounds.end,
                      rolloverEnabled: rollover,
                    );
                  } else {
                    await svc.createBudget(
                      name: name,
                      categoryId: categoryId,
                      limitAmount: limit,
                      periodType: periodType,
                      startDate: bounds.start,
                      endDate: bounds.end,
                      rolloverEnabled: rollover,
                    );
                  }
                  ref.invalidate(budgetProgressesProvider);
                  if (ctx.mounted) Navigator.pop(ctx);
                },
                child: Text(isEditing ? 'Simpan Perubahan' : 'Simpan'),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _showAutoBudgetSheet(
    BuildContext context,
    WidgetRef ref, {
    required SafeToSpendBreakdown? sts,
    required int? monthlySalary,
    required int? paydayDay,
    required bool aiEnabled,
  }) async {
    final liquidBasis = sts?.spendableLiquidBalance ?? 0;
    final defaultBasis = (monthlySalary != null && monthlySalary > 0)
        ? monthlySalary
        : (liquidBasis > 0 ? liquidBasis : 3000000);

    final basisCtrl = TextEditingController(text: defaultBasis.toString());
    final prefCtrl = TextEditingController();
    final List<TextEditingController> itemAmtCtrls = [];
    AiAutoBudgetPlanResult? plan;
    String? errorMsg;
    bool loading = false;
    bool replaceExisting = true;

    void rebuildControllers(AiAutoBudgetPlanResult result) {
      for (final c in itemAmtCtrls) {
        c.dispose();
      }
      itemAmtCtrls.clear();
      for (final item in result.items) {
        itemAmtCtrls.add(TextEditingController(text: item.amount.toString()));
      }
    }

    Future<void> runGenerate({
      required bool preferAi,
      required void Function(void Function()) setModalState,
    }) async {
      final totalFunds = int.tryParse(basisCtrl.text.trim()) ?? 0;
      if (totalFunds <= 0) {
        setModalState(() => errorMsg = 'Masukkan nominal total dana yang valid.');
        return;
      }
      setModalState(() {
        loading = true;
        errorMsg = null;
      });
      try {
        final generated = await ref.read(aiFinanceServiceProvider).generateAutoBudgetPlan(
              totalFunds: totalFunds,
              userPreference: prefCtrl.text.trim(),
              preferAi: preferAi,
            );
        rebuildControllers(generated);
        setModalState(() {
          plan = generated;
          loading = false;
        });
      } catch (e) {
        setModalState(() {
          loading = false;
          errorMsg = '$e';
        });
      }
    }

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetCtx) => StatefulBuilder(
        builder: (sheetCtx, setModalState) {
          final plannedSum = plan == null
              ? 0
              : [
                  for (var i = 0; i < plan!.items.length; i++)
                    if (plan!.items[i].selected)
                      int.tryParse(itemAmtCtrls[i].text.trim()) ?? 0,
                ].fold<int>(0, (s, v) => s + v);

          return Padding(
            padding: EdgeInsets.fromLTRB(
              18,
              16,
              18,
              MediaQuery.of(sheetCtx).viewInsets.bottom + 18,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const LanjoIconBox(
                        icon: LucideIcons.sparkles,
                        color: ArusColors.primary,
                        size: 38,
                        iconSize: 18,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'AI Auto-Budget Bulanan',
                              style: Theme.of(sheetCtx)
                                  .textTheme
                                  .titleMedium
                                  ?.copyWith(fontWeight: FontWeight.w800),
                            ),
                            Text(
                              'Otomatis menghitung di luar Tagihan & Tabungan agar tidak bentrok.',
                              style: Theme.of(sheetCtx).textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.pop(sheetCtx),
                        icon: const Icon(LucideIcons.x, size: 18),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: basisCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Basis Total Dana / Gaji Per Bulan (Rp)',
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      if (monthlySalary != null && monthlySalary > 0)
                        ActionChip(
                          label: Text(
                            'Gaji ${MoneyFormatter.formatCompact(monthlySalary)}',
                          ),
                          onPressed: () => setModalState(
                            () => basisCtrl.text = monthlySalary.toString(),
                          ),
                        ),
                      if (liquidBasis > 0)
                        ActionChip(
                          label: Text(
                            'Dana Likuid ${MoneyFormatter.formatCompact(liquidBasis)}',
                          ),
                          onPressed: () => setModalState(
                            () => basisCtrl.text = liquidBasis.toString(),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: prefCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Catatan gaya hidup (opsional)',
                      hintText: 'Mis. anak kos, bawa bekal, fokus hemat',
                    ),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        onPressed: loading
                            ? null
                            : () => runGenerate(
                                  preferAi: aiEnabled,
                                  setModalState: setModalState,
                                ),
                        icon: loading
                            ? const SizedBox(
                                width: 15,
                                height: 15,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(LucideIcons.sparkles, size: 16),
                        label: Text(
                          aiEnabled
                              ? 'Buat Otomatis dengan AI'
                              : 'Buat Saran Anggaran Otomatis',
                        ),
                      ),
                      if (aiEnabled)
                        OutlinedButton(
                          onPressed: loading
                              ? null
                              : () => runGenerate(
                                    preferAi: false,
                                    setModalState: setModalState,
                                  ),
                          child: const Text('Mode Lokal (Offline)'),
                        ),
                    ],
                  ),
                  if (errorMsg != null) ...[
                    const SizedBox(height: 10),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: ArusColors.expense.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            errorMsg!,
                            style: const TextStyle(
                              fontSize: 12,
                              color: ArusColors.expense,
                            ),
                          ),
                          if (aiEnabled) ...[
                            const SizedBox(height: 6),
                            TextButton(
                              onPressed: () => runGenerate(
                                preferAi: false,
                                setModalState: setModalState,
                              ),
                              child: const Text('Gunakan Rekomendasi Lokal'),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                  if (plan != null) ...[
                    const SizedBox(height: 14),
                    LanjoSurface(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            plan!.usedAi
                                ? 'Hasil Rekomendasi AI'
                                : 'Hasil Rekomendasi Pintar',
                            style: Theme.of(sheetCtx)
                                .textTheme
                                .titleSmall
                                ?.copyWith(fontWeight: FontWeight.w700),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            plan!.strategyNote,
                            style: Theme.of(sheetCtx).textTheme.bodySmall,
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'Tagihan (-${MoneyFormatter.formatCompact(plan!.billsReserved)}) • '
                            'Tabungan (-${MoneyFormatter.formatCompact(plan!.savingsReserved)}) • '
                            'Sisa fleksibel: ${MoneyFormatter.format(plan!.flexiblePool)}',
                            style: Theme.of(sheetCtx).textTheme.labelSmall,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                    for (var i = 0; i < plan!.items.length; i++)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Row(
                          children: [
                            Checkbox(
                              value: plan!.items[i].selected,
                              onChanged: (v) => setModalState(
                                () => plan!.items[i].selected = v ?? false,
                              ),
                            ),
                            Expanded(
                              flex: 3,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    plan!.items[i].name,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w600,
                                      fontSize: 13,
                                    ),
                                  ),
                                  Text(
                                    plan!.items[i].reason,
                                    style: Theme.of(sheetCtx).textTheme.bodySmall,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            SizedBox(
                              width: 108,
                              child: TextField(
                                controller: itemAmtCtrls[i],
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(
                                  isDense: true,
                                  labelText: 'Rp',
                                ),
                                onChanged: (_) => setModalState(() {}),
                              ),
                            ),
                          ],
                        ),
                      ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Ganti anggaran bulanan lama periode ini'),
                      value: replaceExisting,
                      onChanged: (v) =>
                          setModalState(() => replaceExisting = v),
                    ),
                    const SizedBox(height: 8),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: plannedSum <= 0
                            ? null
                            : () async {
                                final itemsToSave = [
                                  for (var i = 0; i < plan!.items.length; i++)
                                    if (plan!.items[i].selected)
                                      (
                                        name: plan!.items[i].name,
                                        categoryId: plan!.items[i].categoryId,
                                        limitAmount: int.tryParse(
                                              itemAmtCtrls[i].text.trim(),
                                            ) ??
                                            0,
                                      ),
                                ];
                                await ref
                                    .read(budgetServiceProvider)
                                    .applyMonthlyCategoryBudgets(
                                      items: itemsToSave,
                                      paydayDay: paydayDay,
                                      replaceExistingMonthly: replaceExisting,
                                    );
                                ref.invalidate(budgetProgressesProvider);
                                if (sheetCtx.mounted) Navigator.pop(sheetCtx);
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        '${itemsToSave.length} anggaran bulanan diterapkan (total ${MoneyFormatter.format(plannedSum)}).',
                                      ),
                                    ),
                                  );
                                }
                              },
                        icon: const Icon(LucideIcons.check, size: 17),
                        label: Text(
                          'Terapkan (${MoneyFormatter.format(plannedSum)})',
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          );
        },
      ),
    );
    basisCtrl.dispose();
    prefCtrl.dispose();
    for (final c in itemAmtCtrls) {
      c.dispose();
    }
  }

  Future<void> _confirmDeleteBudget(
    BuildContext context,
    WidgetRef ref,
    BudgetRecord budget,
  ) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Hapus Anggaran?'),
        content: Text(
          'Anggaran "${budget.name}" akan dihapus. Transaksi pengeluaran yang sudah tercatat tidak ikut terhapus.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Batal'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: ArusColors.expense),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Hapus'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await ref.read(budgetServiceProvider).deleteBudget(budget.id);
    ref.invalidate(budgetProgressesProvider);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final budgetsAsync = ref.watch(budgetProgressesProvider);
    final sts = ref.watch(safeToSpendProvider).valueOrNull;
    final settings = ref.watch(appSettingsProvider).valueOrNull;
    final activePeriod = ArusDateUtils.currentFinancialPeriod(
      paydayDay: settings?.paydayDay,
    );
    final periodEndDisplay = activePeriod.endExclusive.subtract(
      const Duration(seconds: 1),
    );

    return Scaffold(
      appBar: AppBar(
        title: const Text('Anggaran & Overview'),
        actions: [
          IconButton(
            tooltip: 'AI Auto-Budget',
            icon: const Icon(LucideIcons.sparkles, size: 19),
            onPressed: () => _showAutoBudgetSheet(
              context,
              ref,
              sts: sts,
              monthlySalary: settings?.monthlySalary,
              paydayDay: settings?.paydayDay,
              aiEnabled: settings?.aiEnabled ?? false,
            ),
          ),
          IconButton(
            tooltip: 'Duplikasi bulan lalu',
            icon: const Icon(LucideIcons.copy, size: 19),
            onPressed: () async {
              final count = await ref
                  .read(budgetServiceProvider)
                  .duplicatePreviousMonthBudgets(paydayDay: settings?.paydayDay);
              ref.invalidate(budgetProgressesProvider);
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      count > 0
                          ? '$count anggaran berhasil diduplikasi.'
                          : 'Semua anggaran bulanan sudah otomatis mengikuti periode aktif.',
                    ),
                  ),
                );
              }
            },
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _showBudgetFormDialog(context, ref),
        icon: const Icon(LucideIcons.plus, size: 18),
        label: const Text('Buat Anggaran'),
      ),
      body: budgetsAsync.when(
        data: (list) {
          final overview = sts == null
              ? null
              : ref.read(budgetServiceProvider).buildAllocationOverview(
                    sts: sts,
                    progresses: list,
                    monthlySalary: settings?.monthlySalary,
                  );

          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 92),
            children: [
              // Active Period Banner + Quick Actions
              LanjoSurface(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 11,
                ),
                child: Row(
                  children: [
                    Icon(
                      LucideIcons.calendarRange,
                      size: 18,
                      color: context.lanjoPrimary,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Periode Aktif: ${ArusDateUtils.formatShortDate(activePeriod.start)} – ${ArusDateUtils.formatShortDate(periodEndDisplay)}',
                            style: Theme.of(context)
                                .textTheme
                                .titleSmall
                                ?.copyWith(fontWeight: FontWeight.w700),
                          ),
                          Text(
                            'Gajian: ${settings?.paydayDay != null ? 'Tiap tgl ${settings!.paydayDay}' : 'Akhir bulan'} • Otomatis reset tiap periode baru',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    TextButton(
                      onPressed: () => context.push('/plans/salary-day'),
                      child: const Text('Gaji'),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),

              if (overview != null) ...[
                _BudgetAllocationDonutCard(
                  overview: overview,
                  onTapAutoBudget: () => _showAutoBudgetSheet(
                    context,
                    ref,
                    sts: sts,
                    monthlySalary: settings?.monthlySalary,
                    paydayDay: settings?.paydayDay,
                    aiEnabled: settings?.aiEnabled ?? false,
                  ),
                ),
                const SizedBox(height: 14),
              ],

              if (list.isEmpty)
                EmptyStateCard(
                  icon: LucideIcons.pieChart,
                  title: 'Belum ada anggaran kategori',
                  subtitle:
                      'Buat batas pengeluaran per kategori atau gunakan AI Auto-Budget dari gaji Anda.',
                  actionLabel: 'Buat Otomatis (AI / Pintar)',
                  onAction: () => _showAutoBudgetSheet(
                    context,
                    ref,
                    sts: sts,
                    monthlySalary: settings?.monthlySalary,
                    paydayDay: settings?.paydayDay,
                    aiEnabled: settings?.aiEnabled ?? false,
                  ),
                )
              else ...[
                Text(
                  'Daftar Anggaran Periode Ini (geser ke kiri untuk Edit / Hapus):',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                ),
                const SizedBox(height: 10),
                for (final p in list) ...[
                  _buildBudgetItemCard(context, ref, p),
                  const SizedBox(height: 10),
                ],
              ],
            ],
          );
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('Error: $e')),
      ),
    );
  }

  Widget _buildBudgetItemCard(
    BuildContext context,
    WidgetRef ref,
    BudgetProgress p,
  ) {
    final statusColor = p.isExpired
        ? context.lanjoSubtle
        : (p.isExceeded
            ? ArusColors.expense
            : (p.isWarning80 ? ArusColors.warning : ArusColors.income));
    final badgeLabel = p.isExpired
        ? 'Selesai'
        : (p.isExceeded
            ? 'Melebihi'
            : (p.isWarning80 ? 'Hampir Habis' : 'Aman'));

    return SwipeActionCard(
      onEdit: () => _showBudgetFormDialog(context, ref, existing: p.budget),
      onDelete: () => _confirmDeleteBudget(context, ref, p.budget),
      child: Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          p.budget.name,
                          style: Theme.of(context)
                              .textTheme
                              .titleMedium
                              ?.copyWith(fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${ArusDateUtils.formatShortDate(p.budget.startDate)} – '
                          '${ArusDateUtils.formatShortDate(p.budget.endDate)} • '
                          '${_periodLabel(p.budget.periodType)}'
                          '${p.budget.rolloverAmount > 0 ? ' • Rollover +${MoneyFormatter.formatCompact(p.budget.rolloverAmount)}' : ''}',
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                color: context.lanjoMuted,
                              ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Chip(
                    label: Text(
                      badgeLabel,
                      style: TextStyle(
                        color: statusColor,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    visualDensity: VisualDensity.compact,
                  ),
                ],
              ),
              const SizedBox(height: 10),
              LinearProgressIndicator(
                value: p.ratio.clamp(0.0, 1.0),
                minHeight: 10,
                borderRadius: BorderRadius.circular(5),
                color: statusColor,
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      'Terpakai: ${MoneyFormatter.format(p.spentAmount)}',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Batas: ${MoneyFormatter.format(p.effectiveLimit)}',
                      textAlign: TextAlign.end,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                'Sisa: ${MoneyFormatter.format(p.remaining)} • Prediksi akhir: ${MoneyFormatter.format(p.projectedEndSpend)}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BudgetAllocationDonutCard extends StatelessWidget {
  const _BudgetAllocationDonutCard({
    required this.overview,
    required this.onTapAutoBudget,
  });

  final BudgetAllocationOverview overview;
  final VoidCallback onTapAutoBudget;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final totalSlicesValue =
        overview.slices.fold<int>(0, (s, e) => s + e.amount);
    final nonZeroSlices =
        overview.slices.where((s) => s.amount > 0).toList();

    return LanjoSurface(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Overview Alokasi Dana',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    Text(
                      'Sisa dana likuid sekarang: ${MoneyFormatter.format(overview.spendableLiquidBalance)}'
                      '${overview.monthlySalary != null ? ' • Gaji: ${MoneyFormatter.formatCompact(overview.monthlySalary!)}' : ''}',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.tonalIcon(
                onPressed: onTapAutoBudget,
                icon: const Icon(LucideIcons.sparkles, size: 15),
                label: const Text('AI Budget'),
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (nonZeroSlices.isEmpty || totalSlicesValue <= 0)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                'Belum ada saldo kas likuid positif untuk divisualisasikan.',
                style: theme.textTheme.bodySmall,
              ),
            )
          else
            SizedBox(
              height: 196,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  PieChart(
                    PieChartData(
                      centerSpaceRadius: 46,
                      sectionsSpace: 2,
                      sections: [
                        for (final s in nonZeroSlices)
                          PieChartSectionData(
                            value: s.amount.toDouble(),
                            color: Color(s.colorValue),
                            radius: 40,
                            showTitle: (s.amount / totalSlicesValue) >= 0.08,
                            title:
                                '${((s.amount / totalSlicesValue) * 100).round()}%',
                            titleStyle: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                              fontSize: 11,
                            ),
                          ),
                      ],
                    ),
                  ),
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Dana Bebas',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: context.lanjoMuted,
                        ),
                      ),
                      Text(
                        MoneyFormatter.formatCompact(
                          overview.unallocatedFreeFunds,
                        ),
                        style: lanjoMoneyStyle(
                          context,
                          fontSize: 14.5,
                          color: overview.overAllocatedAmount > 0
                              ? ArusColors.expense
                              : context.lanjoPrimary,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          if (overview.overAllocatedAmount > 0) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: ArusColors.warning.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: ArusColors.warning.withValues(alpha: 0.35),
                ),
              ),
              child: Text(
                'Total tagihan + tabungan + sisa anggaran kategori melebihi kas likuid saat ini sebesar ${MoneyFormatter.format(overview.overAllocatedAmount)}.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: ArusColors.warning,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
          const SizedBox(height: 12),
          for (final s in overview.slices)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: Color(s.colorValue),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          s.label,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                            fontSize: 13,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (s.kind == 'budget' && s.spentAmount > 0)
                          Text(
                            'Terpakai ${MoneyFormatter.formatCompact(s.spentAmount)} dari ${MoneyFormatter.formatCompact(s.plannedAmount)}',
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontSize: 11,
                              color: context.lanjoSubtle,
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    MoneyFormatter.format(s.amount),
                    style: lanjoMoneyStyle(
                      context,
                      fontSize: 13,
                    ),
                  ),
                  if (totalSlicesValue > 0) ...[
                    const SizedBox(width: 6),
                    SizedBox(
                      width: 34,
                      child: Text(
                        '${((s.amount / math.max(1, totalSlicesValue)) * 100).round()}%',
                        textAlign: TextAlign.end,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: context.lanjoSubtle,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }
}
