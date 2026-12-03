import 'dart:math' as math;

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../../core/database/app_database.dart';
import '../../../core/notifications/local_notification_service.dart';
import '../../../core/utils/date_utils.dart';
import '../../safe_to_spend/domain/safe_to_spend_service.dart';

class BudgetProgress {
  const BudgetProgress({
    required this.budget,
    required this.category,
    required this.spentAmount,
    required this.effectiveLimit,
    required this.projectedEndSpend,
    this.isExpired = false,
  });

  final BudgetRecord budget;
  final CategoryRecord? category;
  final int spentAmount;
  final int effectiveLimit;
  final int projectedEndSpend;
  final bool isExpired;

  int get remaining => effectiveLimit - spentAmount;
  double get ratio => effectiveLimit <= 0 ? 0 : spentAmount / effectiveLimit;
  bool get isWarning80 => ratio >= 0.8 && ratio < 1.0;
  bool get isExceeded => ratio >= 1.0;
}

class BudgetOverviewSlice {
  const BudgetOverviewSlice({
    required this.id,
    required this.label,
    required this.amount,
    required this.plannedAmount,
    required this.spentAmount,
    required this.colorValue,
    required this.kind,
  });

  final String id;
  final String label;
  final int amount;
  final int plannedAmount;
  final int spentAmount;
  final int colorValue;
  final String kind; // 'bill' | 'saving' | 'budget' | 'free'
}

class BudgetAllocationOverview {
  const BudgetAllocationOverview({
    required this.spendableLiquidBalance,
    required this.monthlySalary,
    required this.billsReserved,
    required this.savingsReserved,
    required this.categoryBudgetsRemaining,
    required this.totalBudgetedLimit,
    required this.totalBudgetedSpent,
    required this.unallocatedFreeFunds,
    required this.overAllocatedAmount,
    required this.slices,
  });

  final int spendableLiquidBalance;
  final int? monthlySalary;
  final int billsReserved;
  final int savingsReserved;
  final int categoryBudgetsRemaining;
  final int totalBudgetedLimit;
  final int totalBudgetedSpent;
  final int unallocatedFreeFunds;
  final int overAllocatedAmount;
  final List<BudgetOverviewSlice> slices;

  int get totalAllocatedRemaining =>
      billsReserved + savingsReserved + categoryBudgetsRemaining;
}

/// Deterministic budget tracking, forecasting, and 80%/100% warnings (FR-08).
class BudgetService {
  BudgetService(this.db, this._notifications, {Uuid? uuid})
      : _uuid = uuid ?? const Uuid();

  final AppDatabase db;
  final LocalNotificationService _notifications;
  final Uuid _uuid;

  /// Resolves `[start, end]` bounds for a given [periodType] around [anchor].
  static ({DateTime start, DateTime end}) resolvePeriodBounds({
    required String periodType,
    required DateTime anchor,
    int? paydayDay,
  }) {
    if (periodType == 'daily') {
      final start = DateTime(anchor.year, anchor.month, anchor.day);
      return (
        start: start,
        end: start
            .add(const Duration(days: 1))
            .subtract(const Duration(seconds: 1)),
      );
    }
    if (periodType == 'weekly') {
      final start = DateTime(anchor.year, anchor.month, anchor.day)
          .subtract(Duration(days: anchor.weekday - 1));
      return (
        start: start,
        end: start
            .add(const Duration(days: 7))
            .subtract(const Duration(seconds: 1)),
      );
    }
    final period = ArusDateUtils.currentFinancialPeriod(
      now: anchor,
      paydayDay: paydayDay,
    );
    return (
      start: period.start,
      end: period.endExclusive.subtract(const Duration(seconds: 1)),
    );
  }

  Future<String> createBudget({
    required String name,
    String? categoryId,
    required int limitAmount,
    required String periodType,
    required DateTime startDate,
    required DateTime endDate,
    bool rolloverEnabled = false,
  }) async {
    final id = _uuid.v4();
    await db.into(db.budgets).insert(
          BudgetsCompanion.insert(
            id: id,
            name: name.trim(),
            categoryId: Value(categoryId),
            limitAmount: limitAmount,
            periodType: periodType,
            startDate: startDate,
            endDate: endDate,
            rolloverEnabled: Value(rolloverEnabled),
            createdAt: DateTime.now(),
          ),
        );
    return id;
  }

  Future<void> updateBudget({
    required String budgetId,
    required String name,
    String? categoryId,
    required int limitAmount,
    required String periodType,
    required DateTime startDate,
    required DateTime endDate,
    required bool rolloverEnabled,
  }) async {
    await (db.update(db.budgets)..where((b) => b.id.equals(budgetId))).write(
      BudgetsCompanion(
        name: Value(name.trim()),
        categoryId: Value(categoryId),
        limitAmount: Value(limitAmount),
        periodType: Value(periodType),
        startDate: Value(startDate),
        endDate: Value(endDate),
        rolloverEnabled: Value(rolloverEnabled),
        alert80Sent: const Value(false),
        alert100Sent: const Value(false),
      ),
    );
  }

  Future<void> deleteBudget(String budgetId) async {
    await (db.delete(db.budgets)..where((b) => b.id.equals(budgetId))).go();
  }

  /// Automatically advances active recurring budgets (`daily`, `weekly`, `monthly`)
  /// into the current period once their `endDate` has passed, carrying over unspent
  /// limits when [BudgetRecord.rolloverEnabled] is true and preventing old-month
  /// spending from leaking into a new month.
  Future<int> rolloverExpiredRecurringBudgets({
    DateTime? now,
    int? paydayDay,
  }) async {
    final ref = now ?? DateTime.now();
    int? resolvedPayday = paydayDay;
    if (resolvedPayday == null) {
      final settings = await (db.select(db.appSettings)
            ..where((s) => s.id.equals('default')))
          .getSingleOrNull();
      resolvedPayday = settings?.paydayDay;
    }

    final activeBudgets = await (db.select(db.budgets)
          ..where((b) => b.isActive.equals(true)))
        .get();

    final nonExpiredKeys = activeBudgets
        .where((b) => !ref.isAfter(b.endDate))
        .map((b) => '${b.periodType}_${b.categoryId ?? 'all'}_${b.name}')
        .toSet();

    var rolledCount = 0;
    for (final b in activeBudgets) {
      if (b.periodType == 'custom') continue;
      if (!ref.isAfter(b.endDate)) continue;

      final target = resolvePeriodBounds(
        periodType: b.periodType,
        anchor: ref,
        paydayDay: resolvedPayday,
      );
      final key = '${b.periodType}_${b.categoryId ?? 'all'}_${b.name}';
      if (nonExpiredKeys.contains(key)) {
        // An active budget for this period already exists; retire stale prior row.
        await (db.update(db.budgets)..where((row) => row.id.equals(b.id)))
            .write(const BudgetsCompanion(isActive: Value(false)));
        continue;
      }

      var rollover = 0;
      if (b.rolloverEnabled) {
        final prevSpent = await computeSpentForPeriod(
          categoryId: b.categoryId,
          start: b.startDate,
          end: b.endDate,
        );
        rollover = math.max(0, b.limitAmount + b.rolloverAmount - prevSpent);
      }

      await (db.update(db.budgets)..where((row) => row.id.equals(b.id)))
          .write(
        BudgetsCompanion(
          startDate: Value(target.start),
          endDate: Value(target.end),
          rolloverAmount: Value(rollover),
          alert80Sent: const Value(false),
          alert100Sent: const Value(false),
        ),
      );
      nonExpiredKeys.add(key);
      rolledCount++;
    }
    return rolledCount;
  }

  /// Re-aligns all active `monthly` budgets to match the current [paydayDay] cycle.
  Future<void> realignMonthlyBudgetsToPayday({
    int? paydayDay,
    DateTime? now,
  }) async {
    final target = resolvePeriodBounds(
      periodType: 'monthly',
      anchor: now ?? DateTime.now(),
      paydayDay: paydayDay,
    );
    await (db.update(db.budgets)
          ..where(
            (b) => b.isActive.equals(true) & b.periodType.equals('monthly'),
          ))
        .write(
      BudgetsCompanion(
        startDate: Value(target.start),
        endDate: Value(target.end),
        alert80Sent: const Value(false),
        alert100Sent: const Value(false),
      ),
    );
  }

  Future<List<BudgetProgress>> getActiveBudgetProgresses({
    DateTime? now,
    int? paydayDay,
  }) async {
    final ref = now ?? DateTime.now();
    await rolloverExpiredRecurringBudgets(now: ref, paydayDay: paydayDay);

    final activeBudgets = await (db.select(db.budgets)
          ..where((b) => b.isActive.equals(true)))
        .get();
    final categories = await db.select(db.categories).get();
    final catMap = {for (final c in categories) c.id: c};

    final result = <BudgetProgress>[];
    for (final b in activeBudgets) {
      final spent = await computeSpentForPeriod(
        categoryId: b.categoryId,
        start: b.startDate,
        end: b.endDate,
        allCategories: categories,
      );
      final effectiveLimit =
          b.limitAmount + (b.rolloverEnabled ? b.rolloverAmount : 0);

      final totalDays = math.max(1, b.endDate.difference(b.startDate).inDays + 1);
      final elapsedDays = ref.isBefore(b.startDate)
          ? 1
          : math.min(totalDays, ref.difference(b.startDate).inDays + 1);
      final projected = ((spent / elapsedDays) * totalDays).round();

      result.add(
        BudgetProgress(
          budget: b,
          category: b.categoryId == null ? null : catMap[b.categoryId],
          spentAmount: spent,
          effectiveLimit: effectiveLimit,
          projectedEndSpend: projected,
          isExpired: ref.isAfter(b.endDate),
        ),
      );
    }
    return result;
  }

  /// Creates or updates active monthly budgets atomically (used by AI Auto-Budget).
  Future<void> applyMonthlyCategoryBudgets({
    required List<({String name, String? categoryId, int limitAmount})> items,
    int? paydayDay,
    bool replaceExistingMonthly = false,
  }) async {
    final now = DateTime.now();
    final period = resolvePeriodBounds(
      periodType: 'monthly',
      anchor: now,
      paydayDay: paydayDay,
    );

    await db.transaction(() async {
      final existingMonthly = await (db.select(db.budgets)
            ..where(
              (b) => b.isActive.equals(true) & b.periodType.equals('monthly'),
            ))
          .get();

      if (replaceExistingMonthly) {
        for (final old in existingMonthly) {
          await (db.update(db.budgets)..where((b) => b.id.equals(old.id)))
              .write(const BudgetsCompanion(isActive: Value(false)));
        }
      }

      for (final item in items) {
        if (item.limitAmount <= 0) continue;
        final existingMatch = replaceExistingMonthly
            ? null
            : existingMonthly
                .where((b) => b.categoryId == item.categoryId)
                .firstOrNull;
        if (existingMatch != null) {
          await (db.update(db.budgets)
                ..where((b) => b.id.equals(existingMatch.id)))
              .write(
            BudgetsCompanion(
              name: Value(item.name.trim()),
              limitAmount: Value(item.limitAmount),
              startDate: Value(period.start),
              endDate: Value(period.end),
              alert80Sent: const Value(false),
              alert100Sent: const Value(false),
            ),
          );
        } else {
          await db.into(db.budgets).insert(
                BudgetsCompanion.insert(
                  id: _uuid.v4(),
                  name: item.name.trim(),
                  categoryId: Value(item.categoryId),
                  limitAmount: item.limitAmount,
                  periodType: 'monthly',
                  startDate: period.start,
                  endDate: period.end,
                  createdAt: now,
                ),
              );
        }
      }
    });
  }

  /// Builds a conflict-free Donut overview reconciling Bills, Savings, Budgets, and Free Funds.
  BudgetAllocationOverview buildAllocationOverview({
    required SafeToSpendBreakdown sts,
    required List<BudgetProgress> progresses,
    int? monthlySalary,
  }) {
    final active = progresses.where((p) => !p.isExpired).toList();
    final hasSpecific = active.any((p) => p.budget.categoryId != null);
    final chartBudgets = hasSpecific
        ? active.where((p) => p.budget.categoryId != null).toList()
        : active;

    final slices = <BudgetOverviewSlice>[];
    if (sts.unpaidBillsCommitment > 0) {
      slices.add(
        BudgetOverviewSlice(
          id: 'slice_bills',
          label: 'Tagihan Terjadwal',
          amount: sts.unpaidBillsCommitment,
          plannedAmount: sts.unpaidBillsCommitment,
          spentAmount: 0,
          colorValue: 0xFFD97706,
          kind: 'bill',
        ),
      );
    }
    if (sts.pendingGoalSavings > 0) {
      slices.add(
        BudgetOverviewSlice(
          id: 'slice_savings',
          label: 'Komitmen Tabungan',
          amount: sts.pendingGoalSavings,
          plannedAmount: sts.pendingGoalSavings,
          spentAmount: 0,
          colorValue: 0xFF059669,
          kind: 'saving',
        ),
      );
    }

    var totalRemainingBudgets = 0;
    var totalLimit = 0;
    var totalSpent = 0;
    for (final p in chartBudgets) {
      final rem = math.max(0, p.effectiveLimit - p.spentAmount);
      totalLimit += p.effectiveLimit;
      totalSpent += p.spentAmount;
      totalRemainingBudgets += rem;
      slices.add(
        BudgetOverviewSlice(
          id: p.budget.id,
          label: p.budget.name,
          amount: rem,
          plannedAmount: p.effectiveLimit,
          spentAmount: p.spentAmount,
          colorValue: p.category?.colorValue ?? 0xFF0D7A6F,
          kind: 'budget',
        ),
      );
    }

    final totalAllocated =
        sts.unpaidBillsCommitment + sts.pendingGoalSavings + totalRemainingBudgets;
    final unallocated =
        math.max(0, sts.spendableLiquidBalance - totalAllocated);
    final overAllocated =
        math.max(0, totalAllocated - sts.spendableLiquidBalance);

    if (unallocated > 0) {
      slices.add(
        BudgetOverviewSlice(
          id: 'slice_free',
          label: 'Sisa Dana Bebas',
          amount: unallocated,
          plannedAmount: unallocated,
          spentAmount: 0,
          colorValue: 0xFF0284C7,
          kind: 'free',
        ),
      );
    }

    return BudgetAllocationOverview(
      spendableLiquidBalance: sts.spendableLiquidBalance,
      monthlySalary: monthlySalary,
      billsReserved: sts.unpaidBillsCommitment,
      savingsReserved: sts.pendingGoalSavings,
      categoryBudgetsRemaining: totalRemainingBudgets,
      totalBudgetedLimit: totalLimit,
      totalBudgetedSpent: totalSpent,
      unallocatedFreeFunds: unallocated,
      overAllocatedAmount: overAllocated,
      slices: slices,
    );
  }

  /// Sums posted expenses minus refunds for [categoryId] (including subcategories)
  /// within `[start, end]`. Transfers and debt principal are naturally excluded.
  Future<int> computeSpentForPeriod({
    String? categoryId,
    required DateTime start,
    required DateTime end,
    List<CategoryRecord>? allCategories,
  }) async {
    final cats = allCategories ?? await db.select(db.categories).get();
    Set<String>? targetCategoryIds;
    if (categoryId != null) {
      targetCategoryIds = {
        categoryId,
        ...cats.where((c) => c.parentId == categoryId).map((c) => c.id),
      };
    }

    final txs = await (db.select(db.transactions)
          ..where((t) =>
              t.status.equals('posted') &
              t.type.isIn(['expense', 'refund']) &
              t.occurredAt.isBiggerOrEqualValue(start) &
              t.occurredAt.isSmallerOrEqualValue(end)))
        .get();
    if (txs.isEmpty) return 0;

    final txTypeMap = {for (final t in txs) t.id: t.type};
    final splits = await (db.select(db.transactionSplits)
          ..where((s) => s.transactionId.isIn(txTypeMap.keys.toList())))
        .get();

    var netSpent = 0;
    for (final split in splits) {
      if (targetCategoryIds != null &&
          !targetCategoryIds.contains(split.categoryId)) {
        continue;
      }
      final txType = txTypeMap[split.transactionId];
      if (txType == 'expense') {
        netSpent += split.amount;
      } else if (txType == 'refund') {
        netSpent -= split.amount;
      }
    }
    return math.max(0, netSpent);
  }

  /// Checks all active budgets after a transaction and triggers 80%/100% alerts once.
  Future<void> evaluateAlerts() async {
    final progresses = await getActiveBudgetProgresses();
    for (final p in progresses) {
      if (p.isExceeded && !p.budget.alert100Sent) {
        await (db.update(db.budgets)..where((b) => b.id.equals(p.budget.id)))
            .write(const BudgetsCompanion(alert100Sent: Value(true)));
        await _notifications.showImmediateAlert(
          kind: 'budget',
          title: 'Anggaran ${p.budget.name} terlampaui',
          body: 'Pengeluaran telah mencapai 100% dari batas anggaran.',
          deepLink: '/plans/budgets',
        );
      } else if (p.isWarning80 && !p.budget.alert80Sent) {
        await (db.update(db.budgets)..where((b) => b.id.equals(p.budget.id)))
            .write(const BudgetsCompanion(alert80Sent: Value(true)));
        await _notifications.showImmediateAlert(
          kind: 'budget',
          title: 'Anggaran ${p.budget.name} hampir habis',
          body: 'Pengeluaran sudah mencapai 80% batas anggaran periode ini.',
          deepLink: '/plans/budgets',
        );
      }
    }
  }

  /// Duplicates last month's budgets into the current period without creating duplicates.
  Future<int> duplicatePreviousMonthBudgets({int? paydayDay}) async {
    final period = ArusDateUtils.currentFinancialPeriod(paydayDay: paydayDay);
    final existing = await (db.select(db.budgets)
          ..where((b) => b.isActive.equals(true)))
        .get();
    final existingKeys = existing
        .where((b) => !b.startDate.isBefore(period.start))
        .map((b) => '${b.categoryId ?? 'all'}_${b.name}')
        .toSet();

    final source = existing
        .where((b) => b.startDate.isBefore(period.start))
        .toList();
    var created = 0;
    for (final b in source) {
      final key = '${b.categoryId ?? 'all'}_${b.name}';
      if (existingKeys.contains(key)) continue;
      var rollover = 0;
      if (b.rolloverEnabled) {
        final prevSpent = await computeSpentForPeriod(
          categoryId: b.categoryId,
          start: b.startDate,
          end: b.endDate,
        );
        rollover = math.max(0, b.limitAmount + b.rolloverAmount - prevSpent);
      }
      await db.into(db.budgets).insert(
            BudgetsCompanion.insert(
              id: _uuid.v4(),
              name: b.name,
              categoryId: Value(b.categoryId),
              limitAmount: b.limitAmount,
              periodType: b.periodType,
              startDate: period.start,
              endDate: period.endExclusive.subtract(const Duration(seconds: 1)),
              rolloverEnabled: Value(b.rolloverEnabled),
              rolloverAmount: Value(rollover),
              createdAt: DateTime.now(),
            ),
          );
      created++;
    }
    return created;
  }

  /// Recommends a monthly budget based on average spending over the last 3 months.
  Future<int> recommendMonthlyBudget(String categoryId) async {
    final now = DateTime.now();
    final threeMonthsAgo = DateTime(now.year, now.month - 3, now.day);
    final total = await computeSpentForPeriod(
      categoryId: categoryId,
      start: threeMonthsAgo,
      end: now,
    );
    if (total == 0) return 0;
    return (total / 3).round();
  }
}
