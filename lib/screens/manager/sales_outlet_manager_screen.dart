import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../models/sale.dart';
import '../../services/supabase_service.dart';
import '../../theme/thema.dart';
import '../../utils/timezone_formatter.dart';

class SalesOutletManagerScreen extends StatefulWidget {
  const SalesOutletManagerScreen({super.key});

  @override
  State<SalesOutletManagerScreen> createState() =>
      _SalesOutletManagerScreenState();
}

class _SalesOutletManagerScreenState extends State<SalesOutletManagerScreen> {
  final _supabaseService = SupabaseService();

  List<Map<String, dynamic>> _outlets = [];
  Map<String, dynamic> _selectedOutletSales = {};
  Map<String, String> _baristaNameMap = {}; // Map baristaId to name
  Map<String, String> _outletBaristaMap =
      {}; // Map outletId to primary barista name
  final Map<String, String> _productNameMap = {}; // Map productId to name

  bool _isLoading = true;
  String? _error;

  late DateTime _selectedDate;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    // Hitung "sekarang" dalam WIB (UTC+7) agar buka-app sebelum jam 04:00 WIB
    // tetap dianggap business day kemarin, di perangkat timezone apa pun.
    final nowWib = now.toUtc().add(const Duration(hours: 7));
    _selectedDate = (nowWib.hour < 4)
        ? DateTime(
            nowWib.year,
            nowWib.month,
            nowWib.day,
          ).subtract(const Duration(days: 1))
        : DateTime(nowWib.year, nowWib.month, nowWib.day);
    _initialize();
  }

  Future<void> _initialize() async {
    await _fetchOutletsAndSales();
  }

  Future<void> _fetchOutletsAndSales() async {
    try {
      setState(() {
        _isLoading = true;
        _error = null;
      });

      // Fetch all outlets
      final outletsData = await _supabaseService.fetchOutlets();

      // Fetch baristas for all outlets to build outlet-barista mapping
      Map<String, String> outletBaristaMap = {};
      for (final outlet in outletsData) {
        final outletId = outlet['id'] as String?;
        if (outletId != null) {
          try {
            final baristas = await _supabaseService.getBaristasByOutlet(
              outletId: outletId,
            );
            if (baristas.isNotEmpty) {
              final primaryBarista = baristas[0];
              final baristaName =
                  primaryBarista['name'] as String? ?? 'Unknown';
              outletBaristaMap[outletId] = baristaName;
            }
          } catch (e) {
            debugPrint(
              '[SalesOutletManager] Error fetching baristas for outlet $outletId: $e',
            );
          }
        }
      }

      setState(() {
        _outlets = outletsData;
        _outletBaristaMap = outletBaristaMap;
        _isLoading = false;
      });

      // Fetch detailed sales for first outlet (or selected)
      if (_outlets.isNotEmpty) {
        await _fetchOutletDetailedSales(_outlets[0]['id']);
      }
    } catch (e) {
      setState(() {
        _error = 'Error fetching data: $e';
        _isLoading = false;
      });
    }
  }

  Future<void> _fetchOutletDetailedSales(String outletId) async {
    try {
      // Fetch baristas for this outlet
      final baristas = await _supabaseService.getBaristasByOutlet(
        outletId: outletId,
      );

      final salesList = await _supabaseService.getSales(outletId: outletId);

      // Business day: 04:00 WIB = 21:00 UTC hari sebelumnya.
      // Dibangun eksplisit dalam UTC agar tidak terpengaruh timezone perangkat.
      final startDate = DateTime.utc(
        _selectedDate.year,
        _selectedDate.month,
        _selectedDate.day - 1,
        21, // = 04:00 WIB
      );
      final endDate = startDate.add(const Duration(days: 1));

      int totalItems = 0;
      double totalRevenue = 0.0;
      Map<String, int> productCount = {};
      Map<String, double> productRevenue = {};
      Map<String, String> productNames = {}; // productId -> productName
      Map<String, int> baristaItemCount = {};
      Map<String, double> baristaRevenue = {}; // Track revenue per barista
      final List<Sale> salesForDate = [];

      // Payment breakdown per barista
      Map<String, double> baristaCashRevenue = {}; // baristaId -> cash amount
      Map<String, double> baristaQrisRevenue = {}; // baristaId -> QRIS amount
      Map<String, int> baristaFreeCount =
          {}; // baristaId -> free transaction count

      for (final sale in salesList) {
        // FIX: created_at dari Supabase tidak membawa akhiran timezone sehingga
        // diparse sebagai waktu LOKAL perangkat. Bandingkan sebagai UTC agar
        // window business day tidak bergeser di perangkat non-WIB.
        final saleCreatedUtc = sale.createdAt.isUtc
            ? sale.createdAt
            : DateTime.utc(
                sale.createdAt.year,
                sale.createdAt.month,
                sale.createdAt.day,
                sale.createdAt.hour,
                sale.createdAt.minute,
                sale.createdAt.second,
                sale.createdAt.millisecond,
                sale.createdAt.microsecond,
              );
        if (saleCreatedUtc.isAfter(startDate) &&
            saleCreatedUtc.isBefore(endDate)) {
          salesForDate.add(sale);
          for (final item in sale.items) {
            totalItems += item.quantity;
            productCount[item.productId] =
                (productCount[item.productId] ?? 0) + item.quantity;
            productRevenue[item.productId] =
                (productRevenue[item.productId] ?? 0) +
                (item.unitPrice * item.quantity);
            productNames[item.productId] =
                item.productName; // Store product name

            // Track revenue per barista for bonus calculation
            baristaRevenue[sale.baristaId] =
                (baristaRevenue[sale.baristaId] ?? 0.0) +
                (item.unitPrice * item.quantity);
          }

          // FIX: Total revenue memakai total_amount per transaksi (sumber
          // kebenaran yang sama dengan POS & dashboard web), bukan jumlah
          // harga item — agar transaksi GRATIS (total Rp0) tidak dihitung.
          totalRevenue += sale.totalAmount;

          // Count items per barista
          baristaItemCount[sale.baristaId] =
              (baristaItemCount[sale.baristaId] ?? 0) + sale.items.length;

          // Track payment method breakdown per barista using paymentMethod field
          final pm = sale.paymentMethod.toString().toUpperCase();
          if (pm == 'CASH') {
            baristaCashRevenue[sale.baristaId] =
                (baristaCashRevenue[sale.baristaId] ?? 0.0) + sale.totalAmount;
          } else if (pm == 'QRIS') {
            baristaQrisRevenue[sale.baristaId] =
                (baristaQrisRevenue[sale.baristaId] ?? 0.0) + sale.totalAmount;
          } else if (pm == 'GRATIS' || sale.totalAmount <= 0) {
            // Free transaction
            baristaFreeCount[sale.baristaId] =
                (baristaFreeCount[sale.baristaId] ?? 0) + 1;
          } else {
            // Unknown method - treat as cash fallback
            baristaCashRevenue[sale.baristaId] =
                (baristaCashRevenue[sale.baristaId] ?? 0.0) + sale.totalAmount;
          }
        }
      }

      setState(() {
        _selectedOutletSales = {
          'outlet_id': outletId,
          'total_items': totalItems,
          'total_revenue': totalRevenue,
          'product_count': productCount,
          'product_revenue': productRevenue,
          'product_names': productNames,
          'barista_count': baristaItemCount,
          'barista_revenue': baristaRevenue,
          'barista_cash': baristaCashRevenue,
          'barista_qris': baristaQrisRevenue,
          'barista_free': baristaFreeCount,
          'sales_for_date': salesForDate,
        };
        // Build barista name map for quick lookup
        _baristaNameMap = {};
        for (final barista in baristas) {
          final id = barista['id'] as String?;
          final name = barista['name'] as String? ?? 'Unknown';
          if (id != null) {
            _baristaNameMap[id] = name;
          }
        }
        // Update product name map for later use
        _productNameMap.addAll(productNames);
      });

      debugPrint(
        '[SalesOutletManager] Outlet $outletId: $totalItems items, Rp${totalRevenue.toStringAsFixed(0)} revenue',
      );
      debugPrint('[SalesOutletManager] Baristas in outlet: ${baristas.length}');
    } catch (e) {
      debugPrint('[SalesOutletManager] Error fetching outlet sales: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    // Bonus management lives in the dedicated Pembayaran Bonus Barista screen;
    // this tab only shows per-outlet sales.
    return _buildSalesTab();
  }

  Widget _buildSalesTab() {
    if (_isLoading) {
      return Center(child: CircularProgressIndicator(color: AppColors.primary));
    }

    if (_error != null) {
      return Center(child: Text('Error: $_error'));
    }

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Date picker
          Row(
            children: [
              Expanded(
                child: GestureDetector(
                  onTap: () async {
                    final pickedDate = await showDatePicker(
                      context: context,
                      initialDate: _selectedDate,
                      firstDate: DateTime(2026, 1, 1),
                      lastDate: DateTime.now().add(const Duration(days: 30)),
                    );
                    if (pickedDate != null) {
                      setState(() {
                        _selectedDate = pickedDate;
                      });
                      await _fetchOutletsAndSales();
                    }
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      border: Border.all(color: AppColors.primary),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          DateFormat('dd MMM yyyy').format(_selectedDate),
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                        const Icon(Icons.calendar_today),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          // Outlets list
          Text(
            'Ringkasan Penjualan per Outlet',
            style: Theme.of(
              context,
            ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 12),
          ListView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: _outlets.length,
            itemBuilder: (context, index) {
              final outlet = _outlets[index];
              return _buildOutletCard(outlet);
            },
          ),
        ],
      ),
    );
  }

  Widget _buildOutletCard(Map<String, dynamic> outlet) {
    final outletId = outlet['id'] as String?;
    final outletName = outlet['name'] as String? ?? 'Unknown';
    final baristaName = outletId != null
        ? _outletBaristaMap[outletId] ?? 'No barista'
        : 'No barista';

    return GestureDetector(
      onTap: () {
        if (outletId != null) {
          _fetchOutletDetailedSales(outletId);
        }
      },
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: _selectedOutletSales['outlet_id'] == outletId
                ? AppColors.primary
                : Colors.grey.withValues(alpha: 0.3),
            width: _selectedOutletSales['outlet_id'] == outletId ? 2 : 1,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  outletName,
                  style: Theme.of(
                    context,
                  ).textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.bold),
                ),
                Text(
                  'Barista: $baristaName',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (_selectedOutletSales['outlet_id'] == outletId) ...[
              _buildSalesStat(
                'Total Penjualan',
                '${_selectedOutletSales['total_items'] ?? 0} items',
              ),
              const SizedBox(height: 8),
              _buildSalesStat(
                'Total Revenue',
                'Rp${NumberFormat('#,##0', 'id_ID').format(_selectedOutletSales['total_revenue'] ?? 0)}',
              ),
              const SizedBox(height: 12),
              // Daftar Transaksi
              ..._buildSalesForDateList(),
            ] else
              Text(
                'Tap untuk detail penjualan',
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: AppColors.textSecondary),
              ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildSalesForDateList() {
    final salesForDate = (_selectedOutletSales['sales_for_date'] as List<Sale>?) ?? [];
    if (salesForDate.isEmpty) {
      return [
        Text(
          'Belum ada transaksi untuk tanggal ini.',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: AppColors.textSecondary,
              ),
        ),
      ];
    }

    return [
      Text(
        'Daftar Transaksi',
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.bold,
              color: AppColors.textSecondary,
            ),
      ),
      const SizedBox(height: 8),
      ...salesForDate.map(_buildSaleSummaryRow),
    ];
  }

  Widget _buildSaleSummaryRow(Sale sale) {
    final saleTime = formatTimestampForJakartaDisplay(
      sale.createdAt,
      pattern: 'HH:mm',
    );
    final paymentLabel = sale.paymentMethod.toUpperCase() == 'GRATIS'
        ? 'GRATIS'
        : sale.paymentMethod.toUpperCase() == 'QRIS'
            ? 'QRIS'
            : 'CASH';
    final productCountLabel = sale.items.length == 1
        ? '1 jenis produk'
        : '${sale.items.length} jenis produk';

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.altSurface),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '$saleTime • $productCountLabel',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(fontWeight: FontWeight.bold),
                ),
              ),
              Text(
                NumberFormat('#,##0', 'id_ID').format(sale.totalAmount),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(fontWeight: FontWeight.bold),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                flex: 4,
                child: Text(
                  'Produk',
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(fontWeight: FontWeight.bold),
                ),
              ),
              Expanded(
                flex: 1,
                child: Text(
                  'Qty',
                  textAlign: TextAlign.center,
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(fontWeight: FontWeight.bold),
                ),
              ),
              Expanded(
                flex: 2,
                child: Text(
                  'Bayar',
                  textAlign: TextAlign.center,
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(fontWeight: FontWeight.bold),
                ),
              ),
              Expanded(
                flex: 2,
                child: Text(
                  'Nominal',
                  textAlign: TextAlign.right,
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ...sale.items.map(
            (item) => Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                children: [
                  Expanded(
                    flex: 4,
                    child: Text(
                      item.productName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.copyWith(color: AppColors.textSecondary),
                    ),
                  ),
                  Expanded(
                    flex: 1,
                    child: Text(
                      '${item.quantity}',
                      textAlign: TextAlign.center,
                      style: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.copyWith(color: AppColors.textSecondary),
                    ),
                  ),
                  Expanded(
                    flex: 2,
                    child: Text(
                      paymentLabel,
                      textAlign: TextAlign.center,
                      style: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.copyWith(color: AppColors.textSecondary),
                    ),
                  ),
                  Expanded(
                    flex: 2,
                    child: Text(
                      NumberFormat('#,##0', 'id_ID')
                          .format(item.unitPrice * item.quantity),
                      textAlign: TextAlign.right,
                      style: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.copyWith(color: AppColors.textSecondary),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              const Spacer(flex: 4),
              const Spacer(flex: 1),
              const Spacer(flex: 2),
              Expanded(
                flex: 2,
                child: Text(
                  NumberFormat('#,##0', 'id_ID').format(sale.totalAmount),
                  textAlign: TextAlign.right,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        fontWeight: FontWeight.bold,
                        color: AppColors.primary,
                      ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSalesStat(String label, String value) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(label, style: Theme.of(context).textTheme.bodySmall),
        Text(
          value,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            fontWeight: FontWeight.bold,
            color: AppColors.primary,
          ),
        ),
      ],
    );
  }
}
