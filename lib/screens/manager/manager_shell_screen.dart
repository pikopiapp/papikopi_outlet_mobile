import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../models/user.dart';
import '../../providers/auth_provider.dart';
import '../../services/supabase_service.dart';
import '../../theme/thema.dart';
import '../../widgets/header.dart';
import 'manager_settings_screen.dart';
import 'manager_dashboard_screen.dart';
import 'showcase_allocation_screen.dart';
import 'manager_product_returns_screen.dart';
import 'sales_outlet_manager_screen.dart';
import '../chat/private_messages_screen.dart';

class ManagerShellScreen extends StatefulWidget {
  const ManagerShellScreen({super.key});

  @override
  State<ManagerShellScreen> createState() => _ManagerShellScreenState();
}

class _ManagerShellScreenState extends State<ManagerShellScreen> {
  final _supabaseService = SupabaseService();

  int _selectedIndex = 0;

  final List<Widget> _screens = const [
    ManagerDashboardScreen(),
    ShowcaseAllocationScreen(),
    ManagerProductReturnsScreen(),
    SalesOutletManagerScreen(),
  ];

  void _onItemTapped(int index) {
    setState(() {
      _selectedIndex = index;
    });
  }

  void _handleLogout() async {
    await _supabaseService.signOut();
    if (!mounted) return;
    Navigator.of(context).pushReplacementNamed('/login');
  }

  void _handleSettings() {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (context) => const ManagerSettingsScreen()),
    );
  }

  void _handleMessages() {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (context) => const PrivateMessagesScreen()),
    );
  }

  /// Admin "Login As": pick a barista, keep the admin session alive, and open
  /// the barista app under that outlet's context (view + edit, no logout).
  Future<void> _handleLoginAs() async {
    final auth = context.read<AuthProvider>();
    final admin = auth.signedInUser ?? auth.currentUser;
    if (admin == null) return;

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );

    List<Map<String, dynamic>> baristas = const [];
    Map<String, String> outletNames = const {};
    try {
      final results = await Future.wait([
        _supabaseService.getAllBaristas(),
        _supabaseService.getOutlets(),
      ]);
      baristas = results[0];
      outletNames = {
        for (final outlet in results[1])
          outlet['id'] as String: outlet['name'] as String? ?? '',
      };
    } catch (e) {
      baristas = const [];
    }

    if (!mounted) return;
    Navigator.of(context, rootNavigator: true).pop();

    final options = baristas
        .where(
          (row) =>
              row['is_active'] != false &&
              ((row['outlet_id'] as String?) ?? '').isNotEmpty,
        )
        .map(
          (row) => {
            ...row,
            'outlet_name':
                outletNames[row['outlet_id'] as String? ?? ''] ?? 'Tanpa outlet',
          },
        )
        .toList()
      ..sort((a, b) {
        final byOutlet = (a['outlet_name'] as String).compareTo(
          b['outlet_name'] as String,
        );
        if (byOutlet != 0) return byOutlet;
        return (a['name'] as String? ?? '').compareTo(
          b['name'] as String? ?? '',
        );
      });

    if (options.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Belum ada barista yang bisa dipilih')),
      );
      return;
    }

    final selected = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Login As...'),
        contentPadding: const EdgeInsets.only(top: 12),
        content: SizedBox(
          width: double.maxFinite,
          height: 420,
          child: ListView.separated(
            itemCount: options.length,
            separatorBuilder: (context, index) => const Divider(height: 1),
            itemBuilder: (_, index) {
              final option = options[index];
              final name = option['name'] as String? ?? 'Barista';
              return ListTile(
                leading: CircleAvatar(
                  backgroundColor: AppColors.primary,
                  child: Text(
                    name.isNotEmpty ? name[0].toUpperCase() : '?',
                    style: const TextStyle(color: Colors.white),
                  ),
                ),
                title: Text(name),
                subtitle: Text(option['outlet_name'] as String),
                onTap: () => Navigator.of(dialogContext).pop(option),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Batal'),
          ),
        ],
      ),
    );

    if (selected == null || !mounted) return;

    auth.startImpersonation(User.fromJson(selected));
    Navigator.of(context).pushReplacementNamed('/shell');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: PapikopiAppBar(
        onLogout: _handleLogout,
        onSettings: _handleSettings,
        onMessages: _handleMessages,
        onLoginAs: _handleLoginAs,
      ),
      body: _screens[_selectedIndex],
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: _selectedIndex,
        onTap: _onItemTapped,
        backgroundColor: AppColors.surface,
        selectedItemColor: AppColors.primary,
        unselectedItemColor: AppColors.textSecondary,
        type: BottomNavigationBarType.fixed,
        elevation: 8,
        items: const [
          BottomNavigationBarItem(
            icon: Icon(Icons.dashboard),
            label: 'Dashboard',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.inventory_2),
            label: 'Alokasi',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.assignment_return),
            label: 'Kembalian',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.trending_up),
            label: 'Penjualan',
          ),
        ],
      ),
    );
  }
}
