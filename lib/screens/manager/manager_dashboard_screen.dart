import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../theme/thema.dart';
import '../../services/supabase_service.dart';
import '../../providers/auth_provider.dart';
import '../../utils/bonus_calculator.dart';
import '../../utils/timezone_formatter.dart';
import 'manager_outlet_screen.dart';
import 'expense_management_screen.dart';
import 'barista_payment_screen.dart';
import 'investor_profit_payment_screen.dart';

class ManagerDashboardScreen extends StatefulWidget {
  const ManagerDashboardScreen({super.key});

  @override
  State<ManagerDashboardScreen> createState() => _ManagerDashboardScreenState();
}

class _ManagerDashboardScreenState extends State<ManagerDashboardScreen> {
  late SupabaseService supabaseService;
  bool isLoading = true;

  late DateTime selectedDate;
  double todaySales = 0;
  int totalTransactions = 0;
  double cashSales = 0;
  double qrisSales = 0;
  double baristaBonusTotal = 0;
  double baristaMealTotal = 0;
  double baristaDepositTotal = 0;
  double investorShareTotal = 0;
  List<Map<String, dynamic>> activeOutlets = [];
  List<Map<String, dynamic>> recentTransactions = [];
  List<Map<String, dynamic>> topOutlets = [];

  @override
  void initState() {
    super.initState();
    // Default selectedDate should follow business-day logic: if current
    // local time is before 04:00, treat selected date as previous calendar day.
    final now = DateTime.now();
    if (now.hour < 4) {
      final prev = DateTime(
        now.year,
        now.month,
        now.day,
      ).subtract(const Duration(days: 1));
      selectedDate = prev;
    } else {
      selectedDate = DateTime(now.year, now.month, now.day);
    }
    supabaseService = SupabaseService();
    _loadDashboardData();
  }

  Future<void> _selectDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: selectedDate,
      firstDate: DateTime(2024),
      lastDate: DateTime.now(),
      builder: (context, child) {
        return Theme(
          data: Theme.of(context).copyWith(
            colorScheme: ColorScheme.light(
              primary: AppColors.primary,
              surface: Colors.white,
              onSurface: AppColors.textPrimary,
            ),
          ),
          child: child!,
        );
      },
    );

    if (picked != null && picked != selectedDate) {
      setState(() => selectedDate = picked);
      _loadDashboardData();
    }
  }

  /// UTC bounds of the business day that contains [date]. `sales.created_at`
  /// stores UTC wall time without an offset, so the window is built in UTC
  /// (04:00 WIB = 21:00 UTC the day before) instead of converting a local
  /// DateTime, which shifted the window by the device's offset.
  ({DateTime start, DateTime end}) _businessDayBounds(DateTime date) {
    final start = DateTime.utc(
      date.year,
      date.month,
      date.day,
      4,
    ).subtract(const Duration(hours: 7));
    return (start: start, end: start.add(const Duration(days: 1)));
  }

  Future<void> _loadDashboardData() async {
    setState(() => isLoading = true);
    try {
      final auth = context.read<AuthProvider>();
      // Admins and managers see all outlets; everyone else is limited to their own.
      final role = auth.currentUser?.role;
      final outletId = (role == 'manager' || role == 'admin')
          ? null
          : auth.currentUser?.outletId;
      final win = _businessDayBounds(selectedDate);

      final rows = await supabaseService.getSalesForRange(
        outletId: outletId,
        startUtc: win.start,
        endUtc: win.end,
      );

      // Owner rule: an outlet counts as active when it loaded stock that day
      // (allocation or barista Tambah Stok request), not when it made sales.
      final loadedOutletIds = await supabaseService.getOutletsWithStockLoading(
        startUtc: win.start,
        endUtc: win.end,
      );

      var salesTotal = 0.0;
      final outletSales = <String, double>{};
      final outletNames = <String, String>{};
      final outletOmset = <String, double>{};
      final outletHpp = <String, double>{};
      for (final sale in rows) {
        final amount = (sale['total_amount'] as num?)?.toDouble() ?? 0;
        salesTotal += amount;
        final oid = sale['outlet_id'] as String?;
        if (oid == null || oid.isEmpty) continue;
        outletSales[oid] = (outletSales[oid] ?? 0) + amount;
        outletNames[oid] =
            (sale['outlets'] as Map?)?['name'] as String? ?? 'Unknown';
        // The investor share excludes GRATIS sales, same as getHppSummary.
        if ((sale['payment_method'] as String?)?.toUpperCase() != 'GRATIS') {
          outletOmset[oid] = (outletOmset[oid] ?? 0) + amount;
          outletHpp[oid] =
              (outletHpp[oid] ?? 0) +
              ((sale['hpp_total'] as num?)?.toDouble() ?? 0);
        }
      }

      final ranked = outletSales.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      final top = <Map<String, dynamic>>[];
      for (var i = 0; i < ranked.length && i < 3; i++) {
        top.add({
          'name': outletNames[ranked[i].key] ?? 'Unknown',
          'amount': ranked[i].value,
          'rank': i + 1,
        });
      }

      // Bonus and meal allowance are granted per barista, so the payout
      // summary splits CASH/QRIS by barista_id instead of by outlet.
      final perBarista = <String, ({double cash, double qris})>{};
      var cashTotal = 0.0;
      var qrisTotal = 0.0;
      for (final sale in rows) {
        final amount = (sale['total_amount'] as num?)?.toDouble() ?? 0;
        final method = (sale['payment_method'] as String?)?.toUpperCase() ?? '';
        if (method != 'CASH' && method != 'QRIS') continue;
        if (method == 'CASH') {
          cashTotal += amount;
        } else {
          qrisTotal += amount;
        }
        final baristaId = sale['barista_id']?.toString();
        if (baristaId == null || baristaId.isEmpty) continue;
        final current = perBarista[baristaId] ?? (cash: 0.0, qris: 0.0);
        perBarista[baristaId] = method == 'CASH'
            ? (cash: current.cash + amount, qris: current.qris)
            : (cash: current.cash, qris: current.qris + amount);
      }

      final isHoliday = supabaseService.isHolidaySync(selectedDate);
      var bonusTotal = 0.0;
      var mealTotal = 0.0;
      for (final split in perBarista.values) {
        final omset = split.cash + split.qris;
        bonusTotal += calculateBonus(omset, isHoliday: isHoliday).totalBonus;
        mealTotal += calculateMealAllowance(omset);
      }

      // Total investor share for the day, computed like the investor app:
      // outlet-level bonus and meal allowance, then each active assignment's
      // margin. Assignments come newest first, so the first row per
      // investor/outlet wins and duplicate rows are not counted twice.
      final assignments = await supabaseService.getActiveInvestorAssignments(
        outletIds: outletOmset.keys.toList(),
      );
      final seenAssignments = <String>{};
      final marginsByOutlet = <String, List<double>>{};
      for (final assignment in assignments) {
        final investorId = assignment['investor_id'] as String? ?? '';
        final outletId = assignment['outlet_id'] as String? ?? '';
        if (investorId.isEmpty || outletId.isEmpty) continue;
        if (!seenAssignments.add('$investorId|$outletId')) continue;
        final startText = assignment['start_date'] as String?;
        final parsedStart = startText == null
            ? null
            : DateTime.tryParse(startText);
        if (parsedStart != null) {
          final startDay = DateTime(
            parsedStart.year,
            parsedStart.month,
            parsedStart.day,
          );
          if (startDay.isAfter(selectedDate)) continue;
        }
        marginsByOutlet.putIfAbsent(outletId, () => []).add(
          (assignment['margin_percentage'] as num?)?.toDouble() ?? 0,
        );
      }
      var investorTotal = 0.0;
      for (final entry in marginsByOutlet.entries) {
        final omset = outletOmset[entry.key] ?? 0;
        if (omset <= 0) continue;
        final hpp = outletHpp[entry.key] ?? 0;
        final bonus = calculateBonus(omset, isHoliday: isHoliday).totalBonus;
        final meal = calculateMealAllowance(omset);
        final netProfit = omset - hpp - bonus - meal;
        for (final margin in entry.value) {
          investorTotal += netProfit * margin / 100;
        }
      }

      final recent = rows.take(5).map((sale) {
        final oid = sale['outlet_id'] as String? ?? '';
        return <String, dynamic>{
          'id': sale['id'],
          'amount': (sale['total_amount'] as num?)?.toDouble() ?? 0,
          'outlet': outletNames[oid] ?? 'Unknown',
          'time': formatTimestampForJakartaDisplay(
            sale['created_at'] ?? '',
            pattern: 'HH:mm',
          ),
          'payment_method': sale['payment_method'],
        };
      }).toList();

      if (!mounted) return;
      setState(() {
        todaySales = salesTotal;
        totalTransactions = rows.length;
        cashSales = cashTotal;
        qrisSales = qrisTotal;
        baristaBonusTotal = bonusTotal;
        baristaMealTotal = mealTotal;
        baristaDepositTotal = cashTotal - bonusTotal - mealTotal;
        investorShareTotal = investorTotal;
        recentTransactions = recent;
        topOutlets = top;
        activeOutlets = loadedOutletIds
            .map((id) => {'id': id, 'name': outletNames[id] ?? ''})
            .toList();
        isLoading = false;
      });
    } catch (e) {
      setState(() => isLoading = false);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Error: $e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final currencyFormat = NumberFormat.currency(
      locale: 'id_ID',
      symbol: 'Rp ',
      decimalDigits: 0,
    );
    final dateFormat = DateFormat('dd MMMM yyyy', 'id_ID');
    final dayFormat = DateFormat('EEEE, dd MMMM yyyy', 'id_ID');
    final isToday =
        DateTime.now().day == selectedDate.day &&
        DateTime.now().month == selectedDate.month &&
        DateTime.now().year == selectedDate.year;

    return Scaffold(
      body: SafeArea(
        child: isLoading
            ? const Center(child: CircularProgressIndicator())
            : RefreshIndicator(
                onRefresh: _loadDashboardData,
                child: SingleChildScrollView(
                  padding: EdgeInsets.only(
                    left: 16,
                    right: 16,
                    top: 16,
                    bottom: media.padding.bottom + 100,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Header dengan date picker
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Dashboard',
                                style: Theme.of(context).textTheme.titleLarge
                                    ?.copyWith(
                                      fontWeight: FontWeight.bold,
                                      color: AppColors.textPrimary,
                                    ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'manager',
                                style: Theme.of(context).textTheme.bodySmall
                                    ?.copyWith(color: AppColors.textSecondary),
                              ),
                            ],
                          ),
                          InkWell(
                            onTap: _selectDate,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                              decoration: BoxDecoration(
                                color: AppColors.surface,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: AppColors.altSurface),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.calendar_today,
                                    size: 18,
                                    color: AppColors.primary,
                                  ),
                                  const SizedBox(width: 8),
                                  Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        isToday
                                            ? 'Hari Ini'
                                            : dayFormat.format(selectedDate),
                                        style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w600,
                                          color: AppColors.primary,
                                        ),
                                      ),
                                      if (isToday)
                                        Text(
                                          dateFormat.format(selectedDate),
                                          style: TextStyle(
                                            fontSize: 11,
                                            color: AppColors.textSecondary,
                                          ),
                                        ),
                                    ],
                                  ),
                                  const SizedBox(width: 4),
                                  Icon(
                                    Icons.expand_more,
                                    size: 18,
                                    color: AppColors.textSecondary,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 20),

                      // Management Features Card
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: AppColors.surface,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: AppColors.altSurface),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.05),
                              blurRadius: 8,
                              offset: const Offset(0, 2),
                            ),
                          ],
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Fitur Manajemen',
                              style: Theme.of(context).textTheme.titleMedium
                                  ?.copyWith(
                                    fontWeight: FontWeight.bold,
                                    color: AppColors.textPrimary,
                                  ),
                            ),
                            const SizedBox(height: 12),
                            Row(
                              children: [
                                Expanded(
                                  child: ElevatedButton.icon(
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: AppColors.primary,
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 12,
                                      ),
                                    ),
                                    onPressed: () {
                                      Navigator.of(context).push(
                                        MaterialPageRoute(
                                          builder: (_) =>
                                              const ManagerOutletScreen(),
                                        ),
                                      );
                                    },
                                    icon: const Icon(
                                      Icons.storefront_outlined,
                                      size: 20,
                                    ),
                                    label: const Text('Outlet'),
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: ElevatedButton.icon(
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: Colors.orange.shade600,
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 12,
                                      ),
                                    ),
                                    onPressed: () {
                                      Navigator.of(context).push(
                                        MaterialPageRoute(
                                          builder: (_) =>
                                              const ExpenseManagementScreen(),
                                        ),
                                      );
                                    },
                                    icon: const Icon(
                                      Icons.receipt_long_outlined,
                                      size: 20,
                                    ),
                                    label: const Text('Pengeluaran'),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 12),
                            SizedBox(
                              width: double.infinity,
                              child: ElevatedButton.icon(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: Colors.purple.shade600,
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 12,
                                  ),
                                ),
                                onPressed: () {
                                  Navigator.of(context).push(
                                    MaterialPageRoute(
                                      builder: (_) =>
                                          const BaristaPaymentScreen(),
                                    ),
                                  );
                                },
                                icon: const Icon(
                                  Icons.payments_outlined,
                                  size: 20,
                                ),
                                label: const Text('Pembayaran Bonus Barista'),
                              ),
                            ),
                            const SizedBox(height: 12),
                            SizedBox(
                              width: double.infinity,
                              child: ElevatedButton.icon(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: Colors.teal.shade600,
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 12,
                                  ),
                                ),
                                onPressed: () {
                                  Navigator.of(context).push(
                                    MaterialPageRoute(
                                      builder: (_) =>
                                          const InvestorProfitPaymentScreen(),
                                    ),
                                  );
                                },
                                icon: const Icon(
                                  Icons.trending_up_outlined,
                                  size: 20,
                                ),
                                label: const Text('Pembayaran Profit Investor'),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 20),

                      // Sales Summary Card
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(20),
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [
                              AppColors.primary,
                              AppColors.primary.withValues(alpha: 0.8),
                            ],
                          ),
                          borderRadius: BorderRadius.circular(16),
                          boxShadow: [
                            BoxShadow(
                              color: AppColors.primary.withValues(alpha: 0.3),
                              blurRadius: 12,
                              offset: const Offset(0, 4),
                            ),
                          ],
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              isToday
                                  ? 'Penjualan Hari Ini'
                                  : 'Penjualan ${dayFormat.format(selectedDate)}',
                              style: Theme.of(context).textTheme.titleMedium
                                  ?.copyWith(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w600,
                                  ),
                            ),
                            const SizedBox(height: 12),
                            Text(
                              currencyFormat.format(todaySales),
                              style: Theme.of(context).textTheme.headlineSmall
                                  ?.copyWith(
                                    color: Colors.white,
                                    fontWeight: FontWeight.bold,
                                  ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              'Total dari $totalTransactions transaksi',
                              style: Theme.of(context).textTheme.bodySmall
                                  ?.copyWith(
                                    color: Colors.white.withValues(alpha: 0.8),
                                  ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 24),

                      // Quick Stats
                      Row(
                        children: [
                          Expanded(
                            child: _buildStatCard(
                              title: 'Outlet Aktif',
                              value: activeOutlets.length.toString(),
                              icon: Icons.storefront,
                              color: AppColors.success,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: _buildStatCard(
                              title: 'Rata² omset / outlet',
                              value: activeOutlets.isEmpty
                                  ? 'Rp 0'
                                  : currencyFormat.format(
                                      todaySales / activeOutlets.length,
                                    ),
                              icon: Icons.calculate,
                              color: Colors.blue,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 24),

                      // Top Performing Outlets
                      Text(
                        isToday
                            ? 'Outlet Terbaik Hari Ini'
                            : 'Outlet Terbaik ${dateFormat.format(selectedDate)}',
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(
                              fontWeight: FontWeight.bold,
                              color: AppColors.textPrimary,
                            ),
                      ),
                      const SizedBox(height: 12),
                      topOutlets.isEmpty
                          ? Container(
                              padding: const EdgeInsets.all(16),
                              decoration: BoxDecoration(
                                color: AppColors.surface,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: AppColors.altSurface),
                              ),
                              child: Center(
                                child: Text(
                                  'Belum ada data penjualan',
                                  style: TextStyle(
                                    color: AppColors.textSecondary,
                                  ),
                                ),
                              ),
                            )
                          : Column(
                              children: List.generate(topOutlets.length, (
                                index,
                              ) {
                                final outlet = topOutlets[index];
                                return Padding(
                                  padding: EdgeInsets.only(
                                    bottom: index < topOutlets.length - 1
                                        ? 12
                                        : 0,
                                  ),
                                  child: _buildOutletCard(
                                    rank: outlet['rank'],
                                    name: outlet['name'],
                                    sales: outlet['amount'],
                                    currencyFormat: currencyFormat,
                                  ),
                                );
                              }),
                            ),
                      const SizedBox(height: 24),

                      // Recent Transactions
                      Text(
                        isToday
                            ? '5 Transaksi Terbaru'
                            : '5 Transaksi ${dateFormat.format(selectedDate)}',
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(
                              fontWeight: FontWeight.bold,
                              color: AppColors.textPrimary,
                            ),
                      ),
                      const SizedBox(height: 12),
                      recentTransactions.isEmpty
                          ? Container(
                              padding: const EdgeInsets.all(16),
                              decoration: BoxDecoration(
                                color: AppColors.surface,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: AppColors.altSurface),
                              ),
                              child: Center(
                                child: Text(
                                  isToday
                                      ? 'Belum ada transaksi hari ini'
                                      : 'Belum ada transaksi pada tanggal tersebut',
                                  style: TextStyle(
                                    color: AppColors.textSecondary,
                                  ),
                                ),
                              ),
                            )
                          : Column(
                              children: List.generate(
                                recentTransactions.length,
                                (index) {
                                  final tx = recentTransactions[index];
                                  final timeString = tx['time'] as String;

                                  return Padding(
                                    padding: EdgeInsets.only(
                                      bottom: index < recentTransactions.length - 1
                                          ? 12
                                          : 0,
                                    ),
                                    child: _buildTransactionCard(
                                      outlet: tx['outlet'] as String,
                                      amount: tx['amount'] as double,
                                      time: timeString,
                                      paymentMethod:
                                          tx['payment_method'] as String,
                                      currencyFormat: currencyFormat,
                                    ),
                                  );
                                },
                              ),
                            ),
                      const SizedBox(height: 24),

                      // Barista payout summary for the whole business day
                      Text(
                        'Perhitungan Semua Barista',
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(
                              fontWeight: FontWeight.bold,
                              color: AppColors.textPrimary,
                            ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        supabaseService.isHolidaySync(selectedDate)
                            ? '${dateFormat.format(selectedDate)} · tarif hari libur (semua tier 20%)'
                            : dateFormat.format(selectedDate),
                        style: const TextStyle(
                          color: AppColors.textSecondary,
                          fontSize: 12,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        decoration: BoxDecoration(
                          color: AppColors.surface,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: AppColors.altSurface),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.05),
                              blurRadius: 8,
                              offset: const Offset(0, 2),
                            ),
                          ],
                        ),
                        child: Column(
                          children: [
                            _buildSummaryRow(
                              'Total Omset',
                              currencyFormat.format(todaySales),
                              emphasize: true,
                            ),
                            _buildSummaryRow(
                              'Total Transaksi Cash',
                              currencyFormat.format(cashSales),
                            ),
                            _buildSummaryRow(
                              'Total Transaksi QRIS',
                              currencyFormat.format(qrisSales),
                            ),
                            _buildSummaryRow(
                              'Total Setoran',
                              currencyFormat.format(baristaDepositTotal),
                              valueColor: baristaDepositTotal < 0
                                  ? AppColors.error
                                  : AppColors.success,
                            ),
                            _buildSummaryRow(
                              'Total Bonus Barista',
                              currencyFormat.format(baristaBonusTotal),
                            ),
                            _buildSummaryRow(
                              'Total Uang Makan',
                              currencyFormat.format(baristaMealTotal),
                            ),
                            _buildSummaryRow(
                              'Total Bagian Investor',
                              currencyFormat.format(investorShareTotal),
                              valueColor: AppColors.primary,
                              isLast: true,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 24),
                    ],
                  ),
                ),
              ),
      ),
    );
  }

  Widget _buildStatCard({
    required String title,
    required String value,
    String? subtitle,
    required IconData icon,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: color, size: 28),
          const SizedBox(height: 12),
          Text(
            title,
            style: TextStyle(
              color: AppColors.textSecondary,
              fontSize: 12,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            value,
            style: const TextStyle(
              color: Color(0xFF1F1F1F),
              fontSize: 16,
              fontWeight: FontWeight.bold,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          if (subtitle != null) ...[
            const SizedBox(height: 4),
            Text(
              subtitle,
              style: TextStyle(
                color: AppColors.textSecondary,
                fontSize: 12,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSummaryRow(
    String label,
    String value, {
    bool emphasize = false,
    bool isLast = false,
    Color? valueColor,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 11),
      decoration: isLast
          ? null
          : const BoxDecoration(
              border: Border(bottom: BorderSide(color: Color(0xFFF0F0F0))),
            ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontSize: emphasize ? 14 : 13,
                fontWeight: emphasize ? FontWeight.w600 : FontWeight.w500,
                color: emphasize
                    ? AppColors.textPrimary
                    : AppColors.textSecondary,
              ),
            ),
          ),
          Text(
            value,
            style: TextStyle(
              fontSize: emphasize ? 17 : 14,
              fontWeight: FontWeight.bold,
              color:
                  valueColor ??
                  (emphasize ? AppColors.primary : AppColors.textPrimary),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTransactionCard({
    required String outlet,
    required double amount,
    required String time,
    required String paymentMethod,
    required NumberFormat currencyFormat,
  }) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Color(0xFFE8E8E8)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.08),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: AppColors.success.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(Icons.check_circle, color: AppColors.success, size: 24),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  outlet,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                    color: Color(0xFF1F1F1F),
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 4),
                Text(
                  time,
                  style: const TextStyle(
                    color: Color(0xFF999999),
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          if (paymentMethod.isNotEmpty) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: AppColors.surface,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppColors.altSurface),
              ),
              child: Text(
                paymentMethod.toUpperCase(),
                style: const TextStyle(
                  fontSize: 11,
                  color: Color(0xFF666666),
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 8),
          ],
          Text(
            currencyFormat.format(amount),
            style: const TextStyle(
              fontWeight: FontWeight.bold,
              fontSize: 14,
              color: AppColors.success,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOutletCard({
    required int rank,
    required String name,
    required double sales,
    required NumberFormat currencyFormat,
  }) {
    final colors = [Color(0xFFFFD700), Color(0xFFC0C0C0), Color(0xFFCD7F32)];
    final color = rank <= 3 ? colors[rank - 1] : AppColors.primary;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Color(0xFFE8E8E8)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.08),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.2),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: color.withValues(alpha: 0.5)),
            ),
            child: Center(
              child: Text(
                '#$rank',
                style: TextStyle(
                  color: color,
                  fontWeight: FontWeight.bold,
                  fontSize: 12,
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                    color: Color(0xFF1F1F1F),
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 4),
                Text(
                  currencyFormat.format(sales),
                  style: const TextStyle(
                    color: Color(0xFF666666),
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          Icon(Icons.trending_up, color: color, size: 20),
        ],
      ),
    );
  }
}
