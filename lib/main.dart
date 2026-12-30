import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:excel/excel.dart' as xlsx;
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_contacts/flutter_contacts.dart' as phone_contacts;
import 'package:google_sign_in/google_sign_in.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest_all.dart' as tz;
import 'package:timezone/timezone.dart' as tz;

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';

import 'core/database/local_app_store.dart';
import 'core/services/auth_service.dart';
import 'core/services/booking_slot_policy.dart';
import 'core/services/email_invite_service.dart';
import 'core/services/firestore_repository.dart';
import 'core/services/offline_sync_coordinator.dart';
import 'features/auth/presentation/admin_account_management_dialog.dart';
import 'firebase_options.dart';
import 'core/services/cloud_trial_service.dart';
import 'auth_and_dev.dart';
import 'core/services/role_policy.dart';
import 'core/models/bill_audit.dart';
import 'core/models/parlour_models.dart';
import 'core/services/backup_export_service.dart';
import 'core/services/whatsapp_webhook_service.dart';
import 'app/route_guard.dart';
import 'features/online_booking/presentation/public_booking_screen.dart';
import 'features/appointments/presentation/online_bookings_screen.dart';
import 'core/theme/parlour_theme.dart';
import 'core/widgets/theme_toggle_button.dart';
import 'features/profile/presentation/personal_profile_screen.dart';
import 'features/setup/presentation/setup_parlour_pin_screen.dart';
import 'screen/screen.dart';

final FlutterLocalNotificationsPlugin flutterLocalNotificationsPlugin =
    FlutterLocalNotificationsPlugin();

const _googleSignInServerClientId = String.fromEnvironment(
  'GOOGLE_SIGN_IN_SERVER_CLIENT_ID',
  defaultValue:
      '817834154794-e92ki959vturl8ak03djp5gskv8a1736.apps.googleusercontent.com',
);

@pragma('vm:entry-point')
void notificationTapBackground(
    NotificationResponse notificationResponse) async {
  if (notificationResponse.actionId == 'call_action' &&
      notificationResponse.payload != null &&
      notificationResponse.payload!.isNotEmpty) {
    final url = Uri.parse('tel:${notificationResponse.payload}');
    if (await canLaunchUrl(url)) {
      await launchUrl(url);
    }
  }
}

int _appointmentNotificationId(Appointment appointment) {
  return Object.hash(
        appointment.customerName,
        appointment.serviceName,
        appointment.date.year,
        appointment.date.month,
        appointment.date.day,
        appointment.time.hour,
        appointment.time.minute,
      ) &
      0x7fffffff;
}

Future<void> scheduleAppointmentNotification(
  Appointment appointment,
  String phone, {
  required bool enabled,
  required int reminderMinutes,
}) async {
  if (kIsWeb) return;
  if (!enabled) return;

  final appointmentTime = DateTime(
    appointment.date.year,
    appointment.date.month,
    appointment.date.day,
    appointment.time.hour,
    appointment.time.minute,
  );
  final reminderTime = appointmentTime.subtract(
    Duration(minutes: reminderMinutes),
  );

  final now = DateTime.now();

  final tz.TZDateTime scheduledDate = reminderTime.isBefore(now)
      ? tz.TZDateTime.now(tz.local).add(const Duration(seconds: 5))
      : tz.TZDateTime.from(reminderTime, tz.local);

  final hasPhone = phone.trim().isNotEmpty;
  final title = reminderMinutes > 0 ? 'Booking reminder' : 'Booking time';

  await flutterLocalNotificationsPlugin.zonedSchedule(
    id: _appointmentNotificationId(appointment),
    title: title,
    body:
        '${appointment.customerName} - ${appointment.serviceName}. Open app for actions.',
    scheduledDate: scheduledDate,
    notificationDetails: NotificationDetails(
      android: AndroidNotificationDetails(
        'appointment_channel',
        'Appointments',
        channelDescription: 'Notifications for booking time',
        importance: Importance.max,
        priority: Priority.high,
        actions: hasPhone
            ? const <AndroidNotificationAction>[
                AndroidNotificationAction(
                  'call_action',
                  'Call Customer',
                  showsUserInterface: true,
                ),
              ]
            : null,
      ),
      iOS: DarwinNotificationDetails(
        categoryIdentifier: hasPhone ? 'appointment_actions' : null,
        presentAlert: true,
        presentBadge: true,
        presentSound: true,
      ),
    ),
    androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
    payload: hasPhone ? phone.trim() : null,
  );
}

Future<void> cancelAppointmentNotification(Appointment appointment) async {
  if (kIsWeb) return;
  await flutterLocalNotificationsPlugin.cancel(
    id: _appointmentNotificationId(appointment),
  );
}

// â”€â”€ Daily morning summary notification â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

const int _dailySummaryNotificationId = 999001;

/// Schedules (or re-schedules) the 9:00 AM daily summary notification.
/// Shows total appointments for today and the first customer's time.
/// Call this whenever appointments change or on app start.
Future<void> scheduleDailySummaryNotification(
    List<Appointment> appointments) async {
  if (kIsWeb) return;

  // Cancel any previously scheduled daily summary.
  await flutterLocalNotificationsPlugin.cancel(
    id: _dailySummaryNotificationId,
  );

  final now = DateTime.now();

  // Determine next 9:00 AM â€” today if it's still before 9 AM, else tomorrow.
  DateTime next9am = DateTime(now.year, now.month, now.day, 9, 0);
  if (now.isAfter(next9am)) {
    next9am = next9am.add(const Duration(days: 1));
  }

  // Find appointments for the target day (tomorrow if we already passed 9 AM today).
  final targetDate = next9am;
  final todaysAppointments = appointments.where((a) {
    return a.date.year == targetDate.year &&
        a.date.month == targetDate.month &&
        a.date.day == targetDate.day &&
        a.status != 'Cancelled';
  }).toList()
    ..sort((a, b) {
      final aMin = a.time.hour * 60 + a.time.minute;
      final bMin = b.time.hour * 60 + b.time.minute;
      return aMin.compareTo(bMin);
    });

  // Only schedule if there is at least one appointment.
  if (todaysAppointments.isEmpty) return;

  final count = todaysAppointments.length;
  final first = todaysAppointments.first;
  final firstTime = _formatTime(first.time);

  final title =
      'Today\'s Schedule - $count appointment${count == 1 ? '' : 's'}';
  final body = 'First customer: ${first.customerName} at $firstTime';

  final scheduledDate = tz.TZDateTime.from(next9am, tz.local);

  await flutterLocalNotificationsPlugin.zonedSchedule(
    id: _dailySummaryNotificationId,
    title: title,
    body: body,
    scheduledDate: scheduledDate,
    notificationDetails: const NotificationDetails(
      android: AndroidNotificationDetails(
        'daily_summary_channel',
        'Daily Summary',
        channelDescription: 'Morning summary of today\'s appointments',
        importance: Importance.high,
        priority: Priority.high,
        styleInformation: BigTextStyleInformation(''),
      ),
      iOS: DarwinNotificationDetails(
        presentAlert: true,
        presentBadge: true,
        presentSound: true,
      ),
    ),
    androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
  );
}

String _formatTime(TimeOfDay time) {
  final hour = time.hour;
  final minute = time.minute;
  final period = hour < 12 ? 'AM' : 'PM';
  final displayHour = hour == 0 ? 12 : (hour > 12 ? hour - 12 : hour);
  final minuteStr = minute.toString().padLeft(2, '0');
  return '$displayHour:$minuteStr $period';
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    if (Firebase.apps.isEmpty) {
      await Firebase.initializeApp(
        options: DefaultFirebaseOptions.currentPlatform,
      );
    }
  } catch (e) {
    if (kDebugMode) {
      debugPrint('Firebase init notice: $e');
    }
  }
  try {
    await FirestoreRepository().enableOfflinePersistence();
  } catch (e) {
    if (kDebugMode) {
      debugPrint('Firestore persistence notice: $e');
    }
  }
  await loadSavedThemeMode();
  tz.initializeTimeZones();
  await _initializeGoogleSignIn();

  if (!kIsWeb) {
    const AndroidInitializationSettings initializationSettingsAndroid =
        AndroidInitializationSettings('@drawable/launch_background');
    final DarwinInitializationSettings initializationSettingsDarwin =
        DarwinInitializationSettings(
      notificationCategories: [
        DarwinNotificationCategory(
          'appointment_actions',
          actions: [
            DarwinNotificationAction.plain('call_action', 'Call Customer'),
          ],
        ),
      ],
    );
    final InitializationSettings initializationSettings =
        InitializationSettings(
      android: initializationSettingsAndroid,
      iOS: initializationSettingsDarwin,
    );

    await flutterLocalNotificationsPlugin.initialize(
      settings: initializationSettings,
      onDidReceiveNotificationResponse: (NotificationResponse response) async {
        if (response.actionId == 'call_action' &&
            response.payload != null &&
            response.payload!.isNotEmpty) {
          final url = Uri.parse('tel:${response.payload}');
          if (await canLaunchUrl(url)) {
            await launchUrl(url);
          }
        }
      },
      onDidReceiveBackgroundNotificationResponse: notificationTapBackground,
    );

    await flutterLocalNotificationsPlugin
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>()
        ?.requestNotificationsPermission();
    await flutterLocalNotificationsPlugin
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>()
        ?.requestExactAlarmsPermission();
  }

  runApp(
    const ParlourManagementApp(
      phonePreview: bool.fromEnvironment('PHONE_PREVIEW'),
    ),
  );
}

Future<void> _initializeGoogleSignIn() async {
  if (_googleSignInServerClientId.isEmpty) return;

  try {
    await GoogleSignIn.instance.initialize(
      serverClientId: _googleSignInServerClientId,
    );
  } catch (_) {
    // Backup/restore buttons will report configuration errors when used.
  }
}

class ParlourManagementApp extends StatelessWidget {
  const ParlourManagementApp({super.key, this.phonePreview = false});

  final bool phonePreview;

  @override
  Widget build(BuildContext context) {
    const seed = Color(0xff0f766e);

    return ValueListenableBuilder<ThemeMode>(
      valueListenable: appThemeMode,
      builder: (context, themeMode, _) {
        return MaterialApp(
          title: 'Parlour Pro',
          debugShowCheckedModeBanner: false,
          builder: phonePreview
              ? (context, child) => IphonePasscodeScreen(child: child)
              : null,
          themeMode: themeMode,
          theme: ParlourTheme.light(),
          darkTheme: ParlourTheme.dark(),
          home: const ParlourHome(),
        );
      },
    );
  }
}

class ParlourHome extends StatefulWidget {
  const ParlourHome({super.key});

  @override
  State<ParlourHome> createState() => _ParlourHomeState();
}

class _ShopSettings {
  const _ShopSettings({
    required this.parlourName,
    required this.ownerName,
    required this.shopPhone,
    required this.shopAddress,
    required this.openingTime,
    required this.closingTime,
    required this.bookingReminderEnabled,
    required this.reminderMinutes,
    required this.autoBackupEnabled,
    required this.backupEmail,
    required this.invoiceFooter,
    required this.darkModeEnabled,
    required this.greenApiUrl,
    required this.greenApiInstanceId,
    required this.greenApiToken,
    this.shopTagline = 'Beauty & Wellness Studio',
    this.logoPath = '',
    this.billPrefix = 'BILL-',
    this.billStartNumber = 1,
    this.billFormatStyle = 'classic',
    this.showShopPhoneOnBill = true,
    this.showShopAddressOnBill = true,
    this.showPaymentModeOnBill = true,
    this.showBankDetailsOnBill = true,
    this.showQrOnBill = true,
    this.bankName = '',
    this.bankAccountHolder = '',
    this.bankAccountNumber = '',
    this.bankIfsc = '',
    this.upiId = '',
    this.setupCompleted = false,
    this.staffLoginEnabled = true,
    this.ownerPin = '',
    this.staffPin = '',
  });

  factory _ShopSettings.fromJson(
    Map<String, dynamic> json,
    _ShopSettings fallback,
  ) {
    return _ShopSettings(
      parlourName: (json['parlourName'] as String?) ?? fallback.parlourName,
      ownerName: (json['ownerName'] as String?) ?? fallback.ownerName,
      shopPhone: (json['shopPhone'] as String?) ?? fallback.shopPhone,
      shopAddress: (json['shopAddress'] as String?) ?? fallback.shopAddress,
      openingTime: (json['openingTime'] as String?) ?? fallback.openingTime,
      closingTime: (json['closingTime'] as String?) ?? fallback.closingTime,
      bookingReminderEnabled: (json['bookingReminderEnabled'] as bool?) ??
          fallback.bookingReminderEnabled,
      reminderMinutes: (json['reminderMinutes'] as num?)?.toInt() ??
          fallback.reminderMinutes,
      autoBackupEnabled:
          (json['autoBackupEnabled'] as bool?) ?? fallback.autoBackupEnabled,
      backupEmail: (json['backupEmail'] as String?) ?? fallback.backupEmail,
      invoiceFooter:
          (json['invoiceFooter'] as String?) ?? fallback.invoiceFooter,
      darkModeEnabled:
          (json['darkModeEnabled'] as bool?) ?? fallback.darkModeEnabled,
      greenApiUrl: (json['greenApiUrl'] as String?) ?? fallback.greenApiUrl,
      greenApiInstanceId: (json['greenApiInstanceId'] as String?) ??
          fallback.greenApiInstanceId,
      greenApiToken:
          (json['greenApiToken'] as String?) ?? fallback.greenApiToken,
      shopTagline: (json['shopTagline'] as String?) ?? fallback.shopTagline,
      logoPath: (json['logoPath'] as String?) ?? fallback.logoPath,
      billPrefix: (json['billPrefix'] as String?) ?? fallback.billPrefix,
      billStartNumber: (json['billStartNumber'] as num?)?.toInt() ??
          fallback.billStartNumber,
      billFormatStyle:
          (json['billFormatStyle'] as String?) ?? fallback.billFormatStyle,
      showShopPhoneOnBill: (json['showShopPhoneOnBill'] as bool?) ??
          fallback.showShopPhoneOnBill,
      showShopAddressOnBill: (json['showShopAddressOnBill'] as bool?) ??
          fallback.showShopAddressOnBill,
      showPaymentModeOnBill: (json['showPaymentModeOnBill'] as bool?) ??
          fallback.showPaymentModeOnBill,
      showBankDetailsOnBill: (json['showBankDetailsOnBill'] as bool?) ??
          fallback.showBankDetailsOnBill,
      showQrOnBill:
          (json['showQrOnBill'] as bool?) ?? fallback.showQrOnBill,
      bankName: (json['bankName'] as String?) ?? fallback.bankName,
      bankAccountHolder:
          (json['bankAccountHolder'] as String?) ?? fallback.bankAccountHolder,
      bankAccountNumber:
          (json['bankAccountNumber'] as String?) ?? fallback.bankAccountNumber,
      bankIfsc: (json['bankIfsc'] as String?) ?? fallback.bankIfsc,
      upiId: (json['upiId'] as String?) ?? fallback.upiId,
      setupCompleted:
          (json['setupCompleted'] as bool?) ?? fallback.setupCompleted,
      staffLoginEnabled:
          (json['staffLoginEnabled'] as bool?) ?? fallback.staffLoginEnabled,
      ownerPin: (json['ownerPin'] as String?) ?? fallback.ownerPin,
      staffPin: (json['staffPin'] as String?) ?? fallback.staffPin,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'parlourName': parlourName,
      'ownerName': ownerName,
      'shopPhone': shopPhone,
      'shopAddress': shopAddress,
      'openingTime': openingTime,
      'closingTime': closingTime,
      'bookingReminderEnabled': bookingReminderEnabled,
      'reminderMinutes': reminderMinutes,
      'autoBackupEnabled': autoBackupEnabled,
      'backupEmail': backupEmail,
      'invoiceFooter': invoiceFooter,
      'darkModeEnabled': darkModeEnabled,
      'greenApiUrl': greenApiUrl,
      'greenApiInstanceId': greenApiInstanceId,
      'greenApiToken': greenApiToken,
      'shopTagline': shopTagline,
      'logoPath': logoPath,
      'billPrefix': billPrefix,
      'billStartNumber': billStartNumber,
      'billFormatStyle': billFormatStyle,
      'showShopPhoneOnBill': showShopPhoneOnBill,
      'showShopAddressOnBill': showShopAddressOnBill,
      'showPaymentModeOnBill': showPaymentModeOnBill,
      'showBankDetailsOnBill': showBankDetailsOnBill,
      'showQrOnBill': showQrOnBill,
      'bankName': bankName,
      'bankAccountHolder': bankAccountHolder,
      'bankAccountNumber': bankAccountNumber,
      'bankIfsc': bankIfsc,
      'upiId': upiId,
      'setupCompleted': setupCompleted,
      'staffLoginEnabled': staffLoginEnabled,
      'ownerPin': ownerPin,
      'staffPin': staffPin,
    };
  }

  final String parlourName;
  final String ownerName;
  final String shopPhone;
  final String shopAddress;
  final String openingTime;
  final String closingTime;
  final bool bookingReminderEnabled;
  final int reminderMinutes;
  final bool autoBackupEnabled;
  final String backupEmail;
  final String invoiceFooter;
  final bool darkModeEnabled;
  final String greenApiUrl;
  final String greenApiInstanceId;
  final String greenApiToken;
  final String shopTagline;
  final String logoPath;
  final String billPrefix;
  final int billStartNumber;
  final String billFormatStyle;
  final bool showShopPhoneOnBill;
  final bool showShopAddressOnBill;
  final bool showPaymentModeOnBill;
  final bool showBankDetailsOnBill;
  final bool showQrOnBill;
  final String bankName;
  final String bankAccountHolder;
  final String bankAccountNumber;
  final String bankIfsc;
  final String upiId;
  final bool setupCompleted;
  final bool staffLoginEnabled;
  final String ownerPin;
  final String staffPin;
}

typedef _UserRole = AppUserRole;

class _ParlourHomeState extends State<ParlourHome> with WidgetsBindingObserver {
  static const _storageKey = 'parlour_home_state_v1';
  static const _backupAccountKey = 'parlour_backup_google_account';
  static const _dailyBackupDateKey = 'parlour_daily_google_backup_date';
  static const _backupChannel = MethodChannel('parlour_management_app/backup');
  static const _shareChannel = MethodChannel('parlour_management_app/share');
  static const _driveBackupFileName = 'nupur_beauty_parlour_backup.json';
  static const _driveScopes = <String>[drive.DriveApi.driveAppdataScope];
  static const _defaultBackupEmail = 'jashgodhasara06@gmail.com';
  final LocalAppStore _localStore = LocalAppStore();

  final List<Customer> _customers = [];
  final Set<String> _deletedCustomerIds = {};

  final List<ParlourService> _services = [
    ParlourService('Eyebrow', 'Threading', 0, 10),
    ParlourService('Upper Lips', 'Threading', 0, 5),
    ParlourService('Cleanup', 'Facial', 0, 30),
    ParlourService('Facial', 'Facial', 0, 30),
    ParlourService('Wax', 'Wax', 0, 20),
    ParlourService('Hair Smoothening', 'Hair', 0, 180),
    ParlourService('Hair Spa', 'Hair', 0, 60),
    ParlourService('Hair Cut', 'Hair', 0, 30),
    ParlourService('Clurs', 'Hair', 0, 30),
    ParlourService('Strating', 'Hair', 0, 30),
    ParlourService('Color Hina', 'Color Hina', 0, 30),
    ParlourService('Others', 'Others', 0, 30),
  ];

  final List<Appointment> _appointments = [];

  final List<Bill> _bills = [];

  final List<PurchaseItem> _purchases = [];

  final List<InvestmentTransaction> _investments = [];

  final List<BankAccount> _bankAccounts = [];

  int _tabIndex = 0;
  String _parlourName = 'My Beauty Parlour';
  String _ownerName = 'Owner';
  String _shopPhone = '';
  String _shopAddress = '';
  String _shopTagline = 'Beauty & Wellness Studio';
  String _logoPath = '';
  String _openingTime = '10:00 AM';
  String _closingTime = '8:00 PM';
  bool _bookingReminderEnabled = true;
  int _reminderMinutes = 0;
  bool _autoBackupEnabled = false;
  String _backupEmail = _defaultBackupEmail;
  String _invoiceFooter = 'Thank you! Visit again.';
  bool _darkModeEnabled = false;
  String _greenApiUrl = 'https://api.green-api.com';
  String _greenApiInstanceId = '';
  String _greenApiToken = '';
  String _billPrefix = 'BILL-';
  int _billStartNumber = 1;
  String _billFormatStyle = 'classic';
  bool _showShopPhoneOnBill = true;
  bool _showShopAddressOnBill = true;
  bool _showPaymentModeOnBill = true;
  bool _showBankDetailsOnBill = true;
  bool _showQrOnBill = true;
  String _bankName = '';
  String _bankAccountHolder = '';
  String _bankAccountNumber = '';
  String _bankIfsc = '';
  String _upiId = '';
  bool _setupCompleted = false;
  bool _staffLoginEnabled = true;
  String _ownerPin = '';
  String _staffPin = '';
  String _devId = const String.fromEnvironment('DEV_ID', defaultValue: '');
  String _devPassword = const String.fromEnvironment(
    'DEV_PASSWORD',
    defaultValue: '',
  );
  static const _devIdPrefsKey = 'parlour_pro_dev_id';
  static const _devPassPrefsKey = 'parlour_pro_dev_password';
  static const _authResetFlagKey = 'parlour_pro_auth_reset_v3';
  bool _initialLoadDone = false;
  _UserRole? _activeRole;
  bool _openedOwnerFromDev = false;
  bool _forceSetupFromLink = false;
  String _setupLinkParlour = '';
  String _setupLinkPhone = '';
  String _setupLinkOwner = '';
  String _setupLinkEmail = '';
  int _staffTabIndex = 0;
  CloudTrialStatus? _cloudTrialStatus;
  bool _checkingTrial = false;
  bool _setupDialogShown = false;
  bool _restorePromptShown = false;
  Timer? _greenApiNotificationTimer;
  Timer? _cloudSyncRetryTimer;
  bool _checkingGreenApiNotifications = false;
  final OfflineSyncCoordinator _syncCoordinator = OfflineSyncCoordinator();

  _ShopSettings get _shopSettings => _ShopSettings(
        parlourName: _parlourName,
        ownerName: _ownerName,
        shopPhone: _shopPhone,
        shopAddress: _shopAddress,
        shopTagline: _shopTagline,
        logoPath: _logoPath,
        openingTime: _openingTime,
        closingTime: _closingTime,
        bookingReminderEnabled: _bookingReminderEnabled,
        reminderMinutes: _reminderMinutes,
        autoBackupEnabled: _autoBackupEnabled,
        backupEmail: _backupEmail,
        invoiceFooter: _invoiceFooter,
        darkModeEnabled: _darkModeEnabled,
        greenApiUrl: _greenApiUrl,
        greenApiInstanceId: _greenApiInstanceId,
        greenApiToken: _greenApiToken,
        billPrefix: _billPrefix,
        billStartNumber: _billStartNumber,
        billFormatStyle: _billFormatStyle,
        showShopPhoneOnBill: _showShopPhoneOnBill,
        showShopAddressOnBill: _showShopAddressOnBill,
        showPaymentModeOnBill: _showPaymentModeOnBill,
        showBankDetailsOnBill: _showBankDetailsOnBill,
        showQrOnBill: _showQrOnBill,
        bankName: _bankName,
        bankAccountHolder: _bankAccountHolder,
        bankAccountNumber: _bankAccountNumber,
        bankIfsc: _bankIfsc,
        upiId: _upiId,
        setupCompleted: _setupCompleted,
        staffLoginEnabled: _staffLoginEnabled,
        ownerPin: _ownerPin,
        staffPin: _staffPin,
      );

  void _applyShopSettings(_ShopSettings settings) {
    _parlourName = settings.parlourName;
    _ownerName = settings.ownerName;
    _shopPhone = settings.shopPhone;
    _shopAddress = settings.shopAddress;
    _shopTagline = settings.shopTagline;
    _logoPath = settings.logoPath;
    _openingTime = settings.openingTime;
    _closingTime = settings.closingTime;
    _bookingReminderEnabled = settings.bookingReminderEnabled;
    _reminderMinutes = settings.reminderMinutes;
    _autoBackupEnabled = settings.autoBackupEnabled;
    _backupEmail = settings.backupEmail.trim().isEmpty
        ? _defaultBackupEmail
        : settings.backupEmail.trim();
    _invoiceFooter = settings.invoiceFooter;
    _darkModeEnabled = settings.darkModeEnabled;
    _greenApiUrl = settings.greenApiUrl.trim().isEmpty
        ? 'https://api.green-api.com'
        : settings.greenApiUrl.trim();
    _greenApiInstanceId = settings.greenApiInstanceId.trim();
    _greenApiToken = settings.greenApiToken.trim();
    _billPrefix = settings.billPrefix;
    _billStartNumber = settings.billStartNumber < 1 ? 1 : settings.billStartNumber;
    _billFormatStyle = settings.billFormatStyle;
    _showShopPhoneOnBill = settings.showShopPhoneOnBill;
    _showShopAddressOnBill = settings.showShopAddressOnBill;
    _showPaymentModeOnBill = settings.showPaymentModeOnBill;
    _showBankDetailsOnBill = settings.showBankDetailsOnBill;
    _showQrOnBill = settings.showQrOnBill;
    _bankName = settings.bankName;
    _bankAccountHolder = settings.bankAccountHolder;
    _bankAccountNumber = settings.bankAccountNumber;
    _bankIfsc = settings.bankIfsc;
    _upiId = settings.upiId;
    _setupCompleted = settings.setupCompleted;
    _staffLoginEnabled = settings.staffLoginEnabled;
    _ownerPin = settings.ownerPin.trim();
    _staffPin = settings.staffPin.trim();
    if (!_staffLoginEnabled &&
        resolveLoginRoleFromUrl() != _UserRole.developer) {
      _activeRole = _UserRole.owner;
    }
    appThemeMode.value =
        settings.darkModeEnabled ? ThemeMode.dark : ThemeMode.light;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_loadDeveloperCredentials());
    unawaited(_restoreJwtSession());
    unawaited(_handleIncomingSetupLink());
    unawaited(_syncCoordinator.loadFromPrefs().then((_) {
      if (mounted) setState(() {});
      if (_syncCoordinator.pendingSync) {
        unawaited(_tryAutoCloudBackup());
      }
    }));
    _loadSavedState();
    _greenApiNotificationTimer = Timer.periodic(
      const Duration(seconds: 20),
      (_) => unawaited(_checkGreenApiNotifications()),
    );
    _cloudSyncRetryTimer = Timer.periodic(
      const Duration(seconds: 15),
      (_) {
        if (_syncCoordinator.pendingSync && !_syncCoordinator.isSyncing) {
          unawaited(_tryAutoCloudBackup());
        }
      },
    );
  }

  void _openPersonalProfile() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PersonalProfileScreen(
          onLogout: () {
            CloudTrialService.clearAdminSession();
            setState(() => _activeRole = null);
          },
        ),
      ),
    );
  }

  Future<void> _handleIncomingSetupLink() async {
    if (!kIsWeb) return;
    final params = Uri.base.queryParameters;
    final isSetup = params['setup'] == '1';
    final fullUrl = Uri.base.toString();
    var isEmailLink = false;
    try {
      isEmailLink = FirebaseAuth.instance.isSignInWithEmailLink(fullUrl);
    } catch (_) {}
    if (!isSetup && !isEmailLink) return;

    final email = (params['email'] ?? '').trim();
    if (isEmailLink && email.isNotEmpty) {
      try {
        await FirebaseAuth.instance.signInWithEmailLink(
          email: email,
          emailLink: fullUrl,
        );
      } catch (_) {}
    }

    if (!mounted) return;
    setState(() {
      _forceSetupFromLink = true;
      _setupLinkParlour = (params['parlour'] ?? '').trim();
      _setupLinkPhone = (params['phone'] ?? '').trim();
      _setupLinkOwner = (params['owner'] ?? '').trim();
      _setupLinkEmail = email;
    });
  }

  Future<void> _showDownloadAppDialog() async {
    const installPageUrl = 'https://parlour-management-app.web.app/android.html';
    const apkReleasesUrl =
        'https://github.com/jashgodhasara/parlour_management_app/releases';
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.install_mobile_outlined, color: Color(0xFF5B21B6)),
            SizedBox(width: 8),
            Expanded(child: Text('Download / Install App')),
          ],
        ),
        content: const Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Install Parlour Pro on Mobile & Desktop (Offline + Cloud Sync):',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            SizedBox(height: 10),
            Text(
              '• Android (Chrome): Menu (⋮) → "Install app" / "Add to Home screen"\n'
              '• Desktop (Chrome / Edge): Click the Install icon in the address bar\n'
              '• iPhone (Safari): Share → "Add to Home Screen"',
              style: TextStyle(fontSize: 13, height: 1.5),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Close'),
          ),
          OutlinedButton.icon(
            onPressed: () async {
              await launchUrl(
                Uri.parse(apkReleasesUrl),
                mode: LaunchMode.externalApplication,
              );
            },
            icon: const Icon(Icons.android, size: 16),
            label: const Text('Android APK'),
          ),
          FilledButton.icon(
            onPressed: () async {
              await launchUrl(
                Uri.parse(installPageUrl),
                mode: LaunchMode.externalApplication,
              );
            },
            icon: const Icon(Icons.download_rounded, size: 16),
            label: const Text('Install Guide'),
          ),
        ],
      ),
    );
  }

  Future<void> _showPostSetupDownloadDialog({
    required String parlourName,
    required String email,
  }) async {
    const webUrl = 'https://parlour-management-app.web.app';
    const androidUrl = 'https://parlour-management-app.web.app/android.html';
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.check_circle, color: Colors.green),
            SizedBox(width: 8),
            Expanded(child: Text('Setup Complete — Download App')),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Welcome to Parlour Management App ($parlourName)!',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            const Text(
              '1. Web App (Mobile & Desktop): Chrome menu -> "Install App" / "Add to Home Screen".\n2. Android App: Download directly from the Android App page.',
              style: TextStyle(fontSize: 13),
            ),
          ],
        ),
        actions: [
          if (email.contains('@'))
            OutlinedButton.icon(
              onPressed: () async {
                final mailUri = EmailInviteService.buildComposeEmailUri(
                  to: email,
                  subject: 'Download Parlour Management App — $parlourName',
                  body:
                      'Welcome to Parlour Management App!\n\nWeb App (Mobile & Desktop): $webUrl\nAndroid App Download: $androidUrl',
                );
                await launchUrl(mailUri, mode: LaunchMode.externalApplication);
              },
              icon: const Icon(Icons.email_outlined, size: 16),
              label: const Text('Email Download Link'),
            ),
          OutlinedButton.icon(
            onPressed: () async {
              await launchUrl(
                Uri.parse(androidUrl),
                mode: LaunchMode.externalApplication,
              );
            },
            icon: const Icon(Icons.android_rounded, size: 16),
            label: const Text('Download Android App'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Open Web App'),
          ),
        ],
      ),
    );
  }

  Future<void> _restoreJwtSession() async {
    final session = await CloudTrialService.restoreJwtSession();
    if (!mounted || session == null) return;
    if (_activeRole != null) return;
    final role = switch (session.roleName) {
      'developer' => _UserRole.developer,
      'staff' => _UserRole.staff,
      _ => _UserRole.owner,
    };
    final routeRole = resolveLoginRoleFromUrl();
    if (routeRole != null && routeRole != role) return;
    setState(() {
      _activeRole = role;
    });
    unawaited(_pullCloudSyncIfNeeded());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _greenApiNotificationTimer?.cancel();
    _cloudSyncRetryTimer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (_syncCoordinator.pendingSync) {
        unawaited(_tryAutoCloudBackup());
      }
      unawaited(_tryScheduledDailyGoogleBackup());
      unawaited(_checkGreenApiNotifications());
      unawaited(scheduleDailySummaryNotification(_appointments));
    }

    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(_saveState());
    }
  }

  Future<void> _loadDeveloperCredentials() async {
    final prefs = await SharedPreferences.getInstance();
    final savedId = prefs.getString(_devIdPrefsKey)?.trim();
    final savedPass = prefs.getString(_devPassPrefsKey)?.trim();
    if (!mounted) return;
    setState(() {
      if (savedId != null && savedId.isNotEmpty) _devId = savedId;
      if (savedPass != null && savedPass.isNotEmpty) _devPassword = savedPass;
    });
  }

  Future<void> _resetOwnerPin(String newPin) async {
    setState(() {
      _ownerPin = newPin.trim();
      _staffLoginEnabled = true;
    });
    await _saveState();
  }

  Future<String> _saveBackupToCloud() async {
    final deviceId = await CloudTrialService.getOrCreateDeviceId();
    final safePayload = BackupExportService.stripSensitiveDefaults(_backupPayload());
    final jsonStr = jsonEncode(safePayload);
    await CloudTrialService.uploadCloudBackup(
      payloadJson: jsonStr,
      customDeviceId: deviceId,
    );
    return 'Cloud backup saved! Device ID: $deviceId';
  }

  Future<String> _restoreBackupFromCloud() async {
    final currentId = await CloudTrialService.getOrCreateDeviceId();
    if (!mounted) return 'Cancelled.';
    final idCtrl = TextEditingController(text: currentId);
    final enteredId = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Restore from Cloud Backup'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Enter the Device ID whose backup you want to restore (keep default for this device):',
              style: TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: idCtrl,
              decoration: const InputDecoration(
                labelText: 'Device ID',
                prefixIcon: Icon(Icons.devices_outlined),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, idCtrl.text.trim()),
            child: const Text('Restore'),
          ),
        ],
      ),
    );
    idCtrl.dispose();
    if (enteredId == null || enteredId.isEmpty) {
      return 'Cloud restore cancelled.';
    }
    final raw = await CloudTrialService.fetchCloudBackup(
      customDeviceId: enteredId,
    );
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      throw StateError('Invalid cloud backup data.');
    }
    _applyBackupData(Map<String, dynamic>.from(decoded));
    await _saveState();
    return 'Data restored from Cloud ($enteredId)!';
  }

  Future<void> _updateDeveloperCredentials(String newId, String newPass) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_devIdPrefsKey, newId.trim());
    await prefs.setString(_devPassPrefsKey, newPass.trim());
    if (!mounted) return;
    setState(() {
      _devId = newId.trim();
      _devPassword = newPass.trim();
    });
  }

  Future<void> _shareDeveloperFullBackup(
    List<CloudParlourRecord> cloudRecords,
  ) async {
    final timestamp = DateTime.now()
        .toIso8601String()
        .replaceAll(':', '-')
        .replaceAll('.', '-');
    final fileName = 'parlour_pro_developer_full_backup_$timestamp.json';
    final payload = {
      'exportedAt': DateTime.now().toIso8601String(),
      'exportedBy': _devId,
      'totalCloudParlours': cloudRecords.length,
      'cloudParlours': cloudRecords.map((r) => r.toJson()).toList(),
      'thisDeviceBackup': _backupPayload(),
    };
    final bytes = utf8.encode(jsonEncode(payload));
    await SharePlus.instance.share(
      ShareParams(
        files: [
          XFile.fromData(
            bytes,
            mimeType: 'application/json',
            name: fileName,
          ),
        ],
        fileNameOverrides: [fileName],
        subject: 'Parlour Pro Developer Full Backup',
        text: 'Complete cloud + local backup exported from Developer Panel.',
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (kIsWeb) {
      final parsedRoute = RouteGuard.parse(
        path: Uri.base.path,
        fragment: Uri.base.fragment,
      );
      if (parsedRoute.entrance == AppEntrance.publicBooking &&
          (parsedRoute.parlourId?.isNotEmpty ?? false)) {
        return PublicBookingScreen(parlourId: parsedRoute.parlourId!);
      }
    }
    if (_activeRole == _UserRole.developer) {
      return DeveloperPanelScreen(
        currentParlourName: _parlourName,
        currentOwnerName: _ownerName,
        currentPhone: _shopPhone,
        devId: _devId,
        devPassword: _devPassword,
        adminPassword: _ownerPin,
        userPassword: _staffPin,
        onUpdateCredentials: _updateDeveloperCredentials,
        onResetAdminPassword: (newPass) async {
          setState(() => _ownerPin = newPass.trim());
          await _saveState();
        },
        onResetUserPassword: (newPass) async {
          setState(() => _staffPin = newPass.trim());
          await _saveState();
        },
        onExportFullBackup: _shareDeveloperFullBackup,
        onOpenOwnerApp: () {
          setState(() {
            _openedOwnerFromDev = true;
            _activeRole = _UserRole.owner;
            _tabIndex = 0;
          });
        },
        onOpenStaffApp: () {
          setState(() {
            _openedOwnerFromDev = true;
            _activeRole = _UserRole.staff;
            _staffTabIndex = 0;
          });
        },
        onDirectLoginClient: (record) async {
          try {
            final raw = await CloudTrialService.fetchCloudBackup(
              customDeviceId: record.id,
            );
            final decoded = jsonDecode(raw);
            if (decoded is Map) {
              _applyBackupData(Map<String, dynamic>.from(decoded));
              await _saveState();
            }
          } catch (_) {
            // Open app even if client has no cloud backup yet
          }
          if (!mounted) return;
          setState(() {
            _activeRole = _UserRole.owner;
            _tabIndex = 0;
          });
        },
        onLogout: () {
          CloudTrialService.clearAdminSession();
          setState(() => _activeRole = null);
        },
      );
    }

    if (_cloudTrialStatus != null && _cloudTrialStatus!.isLocked) {
      return TrialLockedScreen(
        parlourName: _parlourName,
        status: _cloudTrialStatus!,
        isChecking: _checkingTrial,
        onRecheck: _syncCloudTrialStatus,
      );
    }

    if (!_initialLoadDone) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }

    final urlRole = resolveLoginRoleFromUrl();
    if ((_forceSetupFromLink || (!_setupCompleted && _activeRole == null)) &&
        urlRole != _UserRole.developer) {
      return SetupParlourPinScreen(
        initialParlourName: _setupLinkParlour.isNotEmpty
            ? _setupLinkParlour
            : _parlourName,
        initialPhone: _setupLinkPhone.isNotEmpty
            ? _setupLinkPhone
            : _shopPhone,
        onComplete: ({
          required String parlourName,
          required String phone,
          required String ownerPin,
          required String staffPin,
        }) async {
          setState(() {
            _parlourName = parlourName;
            _shopPhone = phone;
            if (_setupLinkOwner.isNotEmpty) {
              _ownerName = _setupLinkOwner;
            }
            _ownerPin = ownerPin;
            _staffPin = staffPin;
            _setupCompleted = true;
            _forceSetupFromLink = false;
            _staffLoginEnabled = true;
            _activeRole = _UserRole.owner;
            _tabIndex = 0;
          });
          await _saveState();
          final targetEmail = _setupLinkEmail.isNotEmpty
              ? _setupLinkEmail
              : _backupEmail.trim();
          if (targetEmail.contains('@')) {
            unawaited(EmailInviteService.sendAppDownloadLinkEmail(
              email: targetEmail,
              parlourName: parlourName,
            ));
          }
          if (mounted) {
            unawaited(_showPostSetupDownloadDialog(
              parlourName: parlourName,
              email: targetEmail,
            ));
          }
        },
        onSkipToLogin: () => setState(() {
          _setupCompleted = true;
          _forceSetupFromLink = false;
        }),
      );
    }

    final forceDevLogin =
        urlRole == _UserRole.developer && !_openedOwnerFromDev;
    if ((_staffLoginEnabled && _activeRole == null) || forceDevLogin) {
      return LoginScreen(
        forcedRole: urlRole,
        parlourName: _parlourName,
        logoPath: _logoPath,
        adminPassword: _ownerPin,
        userPassword: _staffPin,
        devId: _devId,
        devPassword: _devPassword,
        onResetAdminPassword: _resetOwnerPin,
        onLogin: (role) {
          setState(() {
            _activeRole = role;
            _tabIndex = 0;
            _staffTabIndex = 0;
          });
          unawaited(_pullCloudSyncIfNeeded());
        },
      );
    }

    if (_staffLoginEnabled && _activeRole == _UserRole.staff) {
      final staffPages = [
        _BillingPage(
          bills: _bills,
          onAddBill: _addBill,
          onEditBill: _editBill,
          onDeleteBill: _deleteBill,
          onShareBill: _shareBillPdfToClientWhatsApp,
          onExportBill: _exportBillPdf,
          onPrintBill: _printBillPdf,
          isStaffMode: true,
        ),
        _CustomersPage(
          customers: _customers,
          bills: _bills,
          onAddCustomer: _addCustomer,
          onImportCustomers: _importCustomersFromExcel,
          onImportPhoneContacts: _importCustomersFromPhoneContacts,
          onEditCustomer: _editCustomer,
          onDeleteCustomer: _deleteCustomer,
          onDeleteAllCustomers: () {},
          onDeleteMultiple: (_) {},
          onUpdateCustomer: _updateCustomer,
          onAddBill: (customer) => _addBill(forCustomer: customer),
          isStaffMode: true,
        ),
      ];

      return LayoutBuilder(
        builder: (context, constraints) {
          final isDesktop = constraints.maxWidth >= 860;
          final isWide = constraints.maxWidth >= 1140;
          final bodyContent = Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1120),
              child: staffPages[_staffTabIndex],
            ),
          );

          return Scaffold(
            appBar: AppBar(
              title: Row(
                children: [
                  Flexible(
                    child: Text(
                      _parlourName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 16, fontWeight: FontWeight.bold),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: const Color(0xff18181B).withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Text(
                      'Staff Mode',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: Color(0xff18181B),
                      ),
                    ),
                  ),
                ],
              ),
              actions: [
                const Padding(
                  padding: EdgeInsets.only(right: 6),
                  child: Center(child: ThemeToggleButton(compact: true)),
                ),
                IconButton(
                  tooltip: 'My Personal Profile',
                  icon: const Icon(Icons.account_circle_outlined),
                  onPressed: _openPersonalProfile,
                ),
                TextButton.icon(
                  onPressed: () {
                    CloudTrialService.clearAdminSession();
                    setState(() => _activeRole = null);
                  },
                  icon: const Icon(Icons.logout_rounded, size: 18),
                  label: const Text('Logout'),
                ),
                const SizedBox(width: 8),
              ],
            ),
            body: SafeArea(
              child: isDesktop
                  ? Row(
                      children: [
                        NavigationRail(
                          extended: isWide,
                          selectedIndex: _staffTabIndex,
                          onDestinationSelected: (index) =>
                              setState(() => _staffTabIndex = index),
                          destinations: const [
                            NavigationRailDestination(
                              icon: Icon(Icons.receipt_long_outlined),
                              selectedIcon: Icon(Icons.receipt_long),
                              label: Text('Bills'),
                            ),
                            NavigationRailDestination(
                              icon: Icon(Icons.people_outline),
                              selectedIcon: Icon(Icons.people),
                              label: Text('Clients'),
                            ),
                          ],
                        ),
                        const VerticalDivider(width: 1),
                        Expanded(child: bodyContent),
                      ],
                    )
                  : bodyContent,
            ),
            bottomNavigationBar: isDesktop
                ? null
                : NavigationBar(
                    selectedIndex: _staffTabIndex,
                    onDestinationSelected: (index) =>
                        setState(() => _staffTabIndex = index),
                    destinations: const [
                      NavigationDestination(
                        icon: Icon(Icons.receipt_long_outlined),
                        selectedIcon: Icon(Icons.receipt_long),
                        label: 'Bills',
                      ),
                      NavigationDestination(
                        icon: Icon(Icons.people_outline),
                        selectedIcon: Icon(Icons.people),
                        label: 'Clients',
                      ),
                    ],
                  ),
          );
        },
      );
    }

    final pages = [
      _DashboardPage(
        parlourName: _parlourName,
        shopTagline: _shopTagline,
        logoPath: _logoPath,
        bills: _bills,
        purchases: _purchases,
        investments: _investments,
        customers: _customers,
        bankAccounts: _bankAccounts,
        onAddBankAccount: _addBankAccount,
        onUpdateBankAccount: _updateBankAccount,
        onDeleteBankAccount: _deleteBankAccount,
        onQuickAction: _openQuickAction,
        onOpenTab: (index) => setState(() => _tabIndex = index),
        onShareBackup: () async {
          try {
            final msg = await _shareLocalBackup();
            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(msg)),
            );
          } catch (e) {
            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('Share failed: $e'), backgroundColor: Colors.red),
            );
          }
        },
        onImportBackup: () async {
          try {
            final msg = await _importLocalBackup();
            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(msg), backgroundColor: Colors.green),
            );
          } catch (e) {
            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('Import failed: $e'), backgroundColor: Colors.red),
            );
          }
        },
      ),
      _CustomersPage(
          customers: _customers,
          bills: _bills,
          onAddCustomer: _addCustomer,
          onImportCustomers: _importCustomersFromExcel,
          onImportPhoneContacts: _importCustomersFromPhoneContacts,
          onEditCustomer: _editCustomer,
          onDeleteCustomer: _deleteCustomer,
          onDeleteAllCustomers: () {
            setState(() => _customers.clear());
            _saveState();
          },
          onDeleteMultiple: (toDelete) {
            setState(() {
              for (final c in toDelete) {
                _customers.remove(c);
              }
            });
            _saveState();
          },
          onUpdateCustomer: _updateCustomer,
          onAddBill: (customer) => _addBill(forCustomer: customer)),
      _AppointmentsPage(
        appointments: _appointments,
        onAddAppointment: _addAppointment,
        onAddAppointmentForDate: (date) => _addAppointment(initialDate: date),
        onOpenOnlineBookings: _openOnlineBookingsScreen,
        onAddConfirmedOnlineBooking: _addConfirmedOnlineBooking,
        parlourName: _parlourName,
        shopPhone: _shopPhone,
        shopAddress: _shopAddress,
        onEditAppointment: _editAppointment,
        onConfirmAppointment: _confirmAppointment,
        onMarkArrived: _markAppointmentArrived,
        onDeleteAppointment: _deleteAppointment,
        onWhatsAppAppointment: _openAppointmentWhatsApp,
      ),
      _BillingPage(
        bills: _bills,
        onAddBill: _addBill,
        onEditBill: _editBill,
        onDeleteBill: _deleteBill,
        onShareBill: _shareBillPdfToClientWhatsApp,
        onExportBill: _exportBillPdf,
        onPrintBill: _printBillPdf,
      ),
      _ServicesPage(
          services: _services,
          onAddService: _addService,
          onEditService: _editService,
          onDeleteService: _deleteService),
      _PurchasesPage(
        purchases: _purchases,
        onAddPurchase: _addPurchase,
        onEditPurchaseInvoice: _editPurchaseInvoice,
        onDeletePurchaseInvoice: _deletePurchaseInvoice,
      ),
      _InvestmentsPage(
        investments: _investments,
        onAddInvestment: _addInvestment,
        onEditInvestment: _editInvestment,
        onDeleteInvestment: _deleteInvestment,
      ),
      _ReportsPage(
        customers: _customers,
        bills: _bills,
        onShareBill: _shareBillPdfToClientWhatsApp,
        onExportBill: _exportBillPdf,
      ),
      _SettingsPage(
        settings: _shopSettings,
        onSave: (settings) async {
          setState(() => _applyShopSettings(settings));
          unawaited(_configureGreenApiNotifications());
          await _saveState();
        },
        onConnectGoogle: _connectGmailForBackup,
        onBackup: _backupToGoogleDrive,
        onRestore: _restoreFromGoogleDrive,
        onShareLocalBackup: _shareLocalBackup,
        onImportLocalBackup: _importLocalBackup,
        onCloudBackup: _saveBackupToCloud,
        onCloudRestore: _restoreBackupFromCloud,
        onCleanPhoneFromNotes: _cleanPhoneFromNotes,
        onDownloadApp: _showDownloadAppDialog,
        onLogout: () {
          CloudTrialService.clearAdminSession();
          setState(() {
            if (_ownerPin.trim().isNotEmpty) {
              _staffLoginEnabled = true;
            }
            _activeRole = null;
          });
        },
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final isDesktop = constraints.maxWidth >= 860;
        final isWide = constraints.maxWidth >= 1160;
        final primary = Theme.of(context).colorScheme.primary;
        final bodyContent = Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1120),
            child: pages[_tabIndex],
          ),
        );

        return Scaffold(
          appBar: AppBar(
            title: Text(_parlourName),
            actions: [
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: Center(child: _buildSyncStatusChip()),
              ),
              const Padding(
                padding: EdgeInsets.only(right: 6),
                child: Center(child: ThemeToggleButton(compact: true)),
              ),
              IconButton(
                tooltip: 'Download App',
                icon: const Icon(Icons.download_for_offline_outlined),
                onPressed: _showDownloadAppDialog,
              ),
              TextButton.icon(
                onPressed: _openPersonalProfile,
                icon: const Icon(Icons.account_circle_outlined, size: 20),
                label: const Text('My Profile'),
              ),
              IconButton(
                tooltip: 'Logout',
                icon: const Icon(Icons.logout_rounded),
                onPressed: () {
                  CloudTrialService.clearAdminSession();
                  setState(() => _activeRole = null);
                },
              ),
              const SizedBox(width: 6),
            ],
          ),
          body: SafeArea(
            child: isDesktop
                ? Row(
                    children: [
                      Container(
                        decoration: BoxDecoration(
                          color: Theme.of(context)
                              .navigationBarTheme
                              .backgroundColor,
                          border: Border(
                            right: BorderSide(
                              color: Colors.grey.withOpacity(0.18),
                            ),
                          ),
                        ),
                        child: NavigationRail(
                          extended: isWide,
                          minExtendedWidth: 215,
                          backgroundColor: Colors.transparent,
                          indicatorColor: primary.withOpacity(0.14),
                          selectedIndex: _tabIndex,
                          onDestinationSelected: (index) =>
                              setState(() => _tabIndex = index),
                          leading: Padding(
                            padding: const EdgeInsets.fromLTRB(12, 16, 12, 12),
                            child: isWide
                                ? Row(
                                    children: [
                                      CircleAvatar(
                                        radius: 18,
                                        backgroundColor:
                                            primary.withOpacity(0.12),
                                        child: Icon(Icons.spa_rounded,
                                            color: primary, size: 19),
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Text(
                                          _parlourName,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.bold,
                                            fontSize: 15,
                                          ),
                                        ),
                                      ),
                                    ],
                                  )
                                : CircleAvatar(
                                    radius: 18,
                                    backgroundColor: primary.withOpacity(0.12),
                                    child: Icon(Icons.spa_rounded,
                                        color: primary, size: 19),
                                  ),
                          ),
                          destinations: const [
                            NavigationRailDestination(
                                icon: Icon(Icons.home_outlined),
                                selectedIcon: Icon(Icons.home),
                                label: Text('Home')),
                            NavigationRailDestination(
                                icon: Icon(Icons.people_outline),
                                selectedIcon: Icon(Icons.people),
                                label: Text('Clients')),
                            NavigationRailDestination(
                                icon: Icon(Icons.calendar_month_outlined),
                                selectedIcon: Icon(Icons.calendar_month),
                                label: Text('Bookings')),
                            NavigationRailDestination(
                                icon: Icon(Icons.receipt_long_outlined),
                                selectedIcon: Icon(Icons.receipt_long),
                                label: Text('Bills')),
                            NavigationRailDestination(
                                icon: Icon(Icons.content_cut),
                                label: Text('Services')),
                            NavigationRailDestination(
                                icon: Icon(Icons.shopping_bag_outlined),
                                selectedIcon: Icon(Icons.shopping_bag),
                                label: Text('Purchases')),
                            NavigationRailDestination(
                                icon: Icon(Icons.account_balance_wallet_outlined),
                                selectedIcon: Icon(Icons.account_balance_wallet),
                                label: Text('Invest')),
                            NavigationRailDestination(
                                icon: Icon(Icons.bar_chart_outlined),
                                selectedIcon: Icon(Icons.bar_chart),
                                label: Text('Reports')),
                            NavigationRailDestination(
                                icon: Icon(Icons.settings_outlined),
                                selectedIcon: Icon(Icons.settings),
                                label: Text('Settings')),
                          ],
                        ),
                      ),
                      Expanded(child: bodyContent),
                    ],
                  )
                : bodyContent,
          ),
          bottomNavigationBar: isDesktop
              ? null
              : NavigationBar(
                  selectedIndex: _tabIndex,
                  onDestinationSelected: (index) =>
                      setState(() => _tabIndex = index),
                  elevation: 20,
                  shadowColor: Colors.black26,
                  backgroundColor:
                      Theme.of(context).navigationBarTheme.backgroundColor,
                  indicatorColor: primary.withOpacity(0.18),
                  labelBehavior:
                      NavigationDestinationLabelBehavior.onlyShowSelected,
                  destinations: const [
                    NavigationDestination(
                        icon: Icon(Icons.home_outlined),
                        selectedIcon: Icon(Icons.home),
                        label: 'Home'),
                    NavigationDestination(
                        icon: Icon(Icons.people_outline),
                        selectedIcon: Icon(Icons.people),
                        label: 'Clients'),
                    NavigationDestination(
                        icon: Icon(Icons.calendar_month_outlined),
                        selectedIcon: Icon(Icons.calendar_month),
                        label: 'Bookings'),
                    NavigationDestination(
                        icon: Icon(Icons.receipt_long_outlined),
                        selectedIcon: Icon(Icons.receipt_long),
                        label: 'Bills'),
                    NavigationDestination(
                        icon: Icon(Icons.content_cut), label: 'Services'),
                    NavigationDestination(
                        icon: Icon(Icons.shopping_bag_outlined),
                        selectedIcon: Icon(Icons.shopping_bag),
                        label: 'Purchases'),
                    NavigationDestination(
                        icon: Icon(Icons.account_balance_wallet_outlined),
                        selectedIcon: Icon(Icons.account_balance_wallet),
                        label: 'Invest'),
                    NavigationDestination(
                        icon: Icon(Icons.bar_chart_outlined),
                        selectedIcon: Icon(Icons.bar_chart),
                        label: 'Reports'),
                    NavigationDestination(
                        icon: Icon(Icons.settings_outlined),
                        selectedIcon: Icon(Icons.settings),
                        label: 'Settings'),
                  ],
                ),
        );
      },
    );
  }

  Future<void> _openQuickAction(String action) async {
    switch (action) {
      case 'customer':
        await _addCustomer();
        break;
      case 'appointment':
        await _addAppointment();
        break;
      case 'bill':
        await _addBill();
        break;
      case 'invest':
        await _addInvestment();
        break;
    }
  }

  Future<void> _addCustomer() async {
    final result = await showDialog<Customer>(
      context: context,
      builder: (context) => const _CustomerDialog(),
    );
    if (result == null) return;
    final normPhone = _normalizePhone(result.phone);
    if (normPhone.isNotEmpty) {
      final existingIdx = _customers.indexWhere(
        (c) => _normalizePhone(c.phone) == normPhone,
      );
      if (existingIdx != -1) {
        _showMessage(
          'Customer with this phone already exists (${_customers[existingIdx].name}).',
        );
        return;
      }
    }
    setState(() => _customers.add(result));
    await _saveState();
  }

  Future<void> _importCustomersFromExcel() async {
    const excelType = XTypeGroup(
      label: 'Excel contacts',
      extensions: ['xlsx'],
      mimeTypes: [
        'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
      ],
    );

    try {
      final file = await openFile(acceptedTypeGroups: [excelType]);
      if (file == null) return;

      final importedCustomers =
          _readCustomersFromExcel(await file.readAsBytes());
      if (importedCustomers.isEmpty) {
        _showMessage(
          'No contacts found. Use columns: Name, Phone, Notes, Referred By.',
        );
        return;
      }

      var added = 0;
      var skipped = 0;
      final existingPhones = _customers
          .map((customer) => _normalizePhone(customer.phone))
          .where((phone) => phone.isNotEmpty)
          .toSet();
      final existingNamePhone = _customers
          .map((customer) =>
              '${customer.name.trim().toLowerCase()}|${_normalizePhone(customer.phone)}')
          .toSet();
      final customersToAdd = <Customer>[];

      for (final customer in importedCustomers) {
        final phone = _normalizePhone(customer.phone);
        final namePhone = '${customer.name.trim().toLowerCase()}|$phone';
        final isDuplicate = phone.isNotEmpty
            ? existingPhones.contains(phone)
            : existingNamePhone.contains(namePhone);
        if (isDuplicate) {
          skipped++;
          continue;
        }

        existingPhones.add(phone);
        existingNamePhone.add(namePhone);
        customersToAdd.add(customer);
        added++;
      }

      if (customersToAdd.isEmpty) {
        _showMessage(
            'No new contacts imported. $skipped duplicate(s) skipped.');
        return;
      }

      setState(() => _customers.addAll(customersToAdd));
      await _saveState();
      _showMessage(
        'Imported $added contact${added == 1 ? '' : 's'}'
        '${skipped > 0 ? ', skipped $skipped duplicate${skipped == 1 ? '' : 's'}' : ''}.',
      );
    } catch (error) {
      _showMessage('Could not import Excel contacts: $error');
    }
  }

  Future<void> _importCustomersFromPhoneContacts() async {
    if (kIsWeb) {
      _showMessage('Phone contacts import works on Android or iPhone.');
      return;
    }

    try {
      final granted = await phone_contacts.FlutterContacts.requestPermission(
          readonly: true);
      if (!granted) {
        _showMessage('Contacts permission was not allowed.');
        return;
      }

      final contacts = await phone_contacts.FlutterContacts.getContacts(
        withProperties: true,
        withPhoto: false,
      );
      final phoneChoices = <_PhoneContactCustomer>[];
      final seenPhones = <String>{};

      for (final contact in contacts) {
        final name = contact.displayName.trim();
        for (final phone in contact.phones) {
          final phoneNumber = phone.number.trim();
          final normalizedPhone = _normalizePhone(phoneNumber);
          if (normalizedPhone.isEmpty || seenPhones.contains(normalizedPhone)) {
            continue;
          }

          seenPhones.add(normalizedPhone);
          phoneChoices.add(
            _PhoneContactCustomer(
              name: name.isEmpty ? phoneNumber : name,
              phone: phoneNumber,
            ),
          );
        }
      }

      if (phoneChoices.isEmpty) {
        _showMessage('No phone contacts found.');
        return;
      }

      phoneChoices.sort((a, b) => a.name.compareTo(b.name));
      final selected = await showDialog<List<_PhoneContactCustomer>>(
        context: context,
        builder: (context) => _PhoneContactImportDialog(
          contacts: phoneChoices,
          existingCustomers: _customers,
          normalizePhone: _normalizePhone,
        ),
      );
      if (selected == null || selected.isEmpty) return;

      final existingPhones = _customers
          .map((customer) => _normalizePhone(customer.phone))
          .where((phone) => phone.isNotEmpty)
          .toSet();
      final existingNamePhone = _customers
          .map((customer) =>
              '${customer.name.trim().toLowerCase()}|${_normalizePhone(customer.phone)}')
          .toSet();
      final customersToAdd = <Customer>[];
      var skipped = 0;

      for (var i = 0; i < selected.length; i++) {
        final contact = selected[i];
        final phone = _normalizePhone(contact.phone);
        final namePhone = '${contact.name.trim().toLowerCase()}|$phone';
        final isDuplicate = phone.isNotEmpty
            ? existingPhones.contains(phone)
            : existingNamePhone.contains(namePhone);
        if (isDuplicate) {
          skipped++;
          continue;
        }

        existingPhones.add(phone);
        existingNamePhone.add(namePhone);
        customersToAdd.add(
          Customer(
            'C-${DateTime.now().microsecondsSinceEpoch}-$i',
            contact.name,
            contact.phone,
            'Imported from phone contacts',
          ),
        );
      }

      if (customersToAdd.isEmpty) {
        _showMessage(
            'No new phone contacts added. $skipped duplicate(s) skipped.');
        return;
      }

      setState(() => _customers.addAll(customersToAdd));
      await _saveState();
      _showMessage(
        'Added ${customersToAdd.length} phone contact'
        '${customersToAdd.length == 1 ? '' : 's'} to app'
        '${skipped > 0 ? ', skipped $skipped duplicate${skipped == 1 ? '' : 's'}' : ''}.',
      );
    } catch (error) {
      _showMessage('Could not import phone contacts: $error');
    }
  }

  List<Customer> _readCustomersFromExcel(List<int> bytes) {
    final workbook = xlsx.Excel.decodeBytes(bytes);
    if (workbook.tables.isEmpty) return [];

    // Pick the sheet that has a recognizable header row.
    // Fall back to the first sheet if none has a header.
    String sheetName = workbook.tables.keys.first;
    int? bestHeaderIndex;
    for (final name in workbook.tables.keys) {
      final rows = workbook.tables[name]?.rows ?? const <List<xlsx.Data?>>[];
      final headerIndex = _findCustomerHeaderRow(rows);
      if (headerIndex != null) {
        sheetName = name;
        bestHeaderIndex = headerIndex;
        break;
      }
    }

    final rows = workbook.tables[sheetName]?.rows ?? const <List<xlsx.Data?>>[];
    if (rows.isEmpty) return [];

    final headerIndex = bestHeaderIndex ?? _findCustomerHeaderRow(rows);
    final columns = headerIndex == null
        ? const CustomerImportColumns(
            name: 0, phone: 1, note: 2, referredBy: 3)
        : _columnsFromHeader(rows[headerIndex]);
    final startRow = headerIndex == null ? 0 : headerIndex + 1;
    final imported = <Customer>[];

    for (var i = startRow; i < rows.length; i++) {
      final row = rows[i];
      final name = _cellText(_cellAt(row, columns.name)).trim();
      if (name.isEmpty) continue;

      // Read phone from detected column first
      String rawPhone = _cellText(_cellAt(row, columns.phone)).trim();

      // If phone column is empty or looks like notes (letters present),
      // scan all cells in this row to find one that looks like a phone number
      if (!_looksLikePhone(rawPhone)) {
        for (var col = 0; col < row.length; col++) {
          if (col == columns.name) continue; // skip name column
          final candidate = _cellText(row[col]).trim();
          if (_looksLikePhone(candidate)) {
            rawPhone = candidate;
            break;
          }
        }
      }

      // Clean phone: remove spaces, dashes, and trailing .0
      final phone = rawPhone
          .replaceAll(' ', '')
          .replaceAll('-', '')
          .replaceAll(RegExp(r'\.0$'), '');

      // Only put into note if it's clearly not a phone number
      // AND it's not the same column as phone
      final rawNote = columns.note != columns.phone
          ? _cellText(_cellAt(row, columns.note)).trim()
          : '';
      final note = _looksLikePhone(rawNote) ? '' : rawNote;
      // Never let referredBy be a phone number either
      final rawRef = columns.referredBy != columns.phone
          ? _cellText(_cellAt(row, columns.referredBy)).trim()
          : '';
      final referredBy = _looksLikePhone(rawRef) ? '' : rawRef;

      imported.add(Customer(
        'C-${DateTime.now().microsecondsSinceEpoch}-$i',
        name,
        phone,
        note,
        referredBy: referredBy,
      ));
    }

    return imported;
  }

  int? _findCustomerHeaderRow(List<List<xlsx.Data?>> rows) {
    final limit = rows.length < 10 ? rows.length : 10;
    for (var rowIndex = 0; rowIndex < limit; rowIndex++) {
      final labels = rows[rowIndex].map((cell) => _headerKey(_cellText(cell)));
      final hasName = labels.any((label) =>
          label == 'name' ||
          label == 'firstname' ||
          label == 'fullname' ||
          label == 'customername' ||
          label == 'clientname' ||
          label == 'customname' ||
          label == 'custname');
      final hasPhone = labels.any((label) =>
          label == 'phone' ||
          label == 'phoneno' ||
          label == 'phonenumber' ||
          label == 'mobile' ||
          label == 'mobileno' ||
          label == 'mobilenumber' ||
          label == 'mobilephone' ||
          label == 'contact' ||
          label == 'contactno' ||
          label == 'contactnumber' ||
          label == 'cell' ||
          label == 'cellphone' ||
          label == 'whatsapp' ||
          label == 'number' ||
          label == 'tel' ||
          label == 'telephone');
      if (hasName && hasPhone) return rowIndex;
    }
    return null;
  }

  CustomerImportColumns _columnsFromHeader(List<xlsx.Data?> headerRow) {
    var columns = const CustomerImportColumns(
      name: 0,
      phone: 1,
      note: 2,
      referredBy: 3,
    );

    for (var i = 0; i < headerRow.length; i++) {
      final label = _headerKey(_cellText(headerRow[i]));
      if (label == 'name' ||
          label == 'firstname' ||
          label == 'fullname' ||
          label == 'customername' ||
          label == 'clientname' ||
          label == 'customname' ||
          label == 'custname') {
        columns = columns.copyWith(name: i);
      } else if (label == 'phone' ||
          label == 'phoneno' ||
          label == 'phonenumber' ||
          label == 'mobile' ||
          label == 'mobileno' ||
          label == 'mobilenumber' ||
          label == 'mobilephone' ||
          label == 'contact' ||
          label == 'contactno' ||
          label == 'contactnumber' ||
          label == 'cell' ||
          label == 'cellphone' ||
          label == 'whatsapp' ||
          label == 'number' ||
          label == 'tel' ||
          label == 'telephone') {
        columns = columns.copyWith(phone: i);
      } else if (label == 'note' ||
          label == 'notes' ||
          label == 'remark' ||
          label == 'remarks' ||
          label == 'comment' ||
          label == 'comments' ||
          label == 'description') {
        columns = columns.copyWith(note: i);
      } else if (label == 'referredby' ||
          label == 'reference' ||
          label == 'referral' ||
          label == 'refby' ||
          label == 'ref') {
        columns = columns.copyWith(referredBy: i);
      }
    }

    // Safety: if note/referredBy default columns collide with phone,
    // push them to a safe out-of-bounds index so they read as empty.
    final totalCols = headerRow.length;
    final safeEmpty = totalCols + 10; // guaranteed out-of-bounds â†’ empty string
    if (columns.note == columns.phone || columns.note == columns.name) {
      columns = columns.copyWith(note: safeEmpty);
    }
    if (columns.referredBy == columns.phone ||
        columns.referredBy == columns.name) {
      columns = columns.copyWith(referredBy: safeEmpty);
    }

    return columns;
  }

  xlsx.Data? _cellAt(List<xlsx.Data?> row, int column) {
    if (column < 0 || column >= row.length) return null;
    return row[column];
  }

  String _cellText(xlsx.Data? cell) {
    final value = cell?.value;
    return switch (value) {
      null => '',
      xlsx.TextCellValue() => value.value.toString(),
      xlsx.IntCellValue() => value.value.toString(),
      xlsx.DoubleCellValue() => value.value % 1 == 0
          ? value.value.toStringAsFixed(0)
          : value.value.toString(),
      xlsx.BoolCellValue() => value.value.toString(),
      xlsx.DateCellValue() =>
        '${value.day.toString().padLeft(2, '0')}/${value.month.toString().padLeft(2, '0')}/${value.year}',
      xlsx.TimeCellValue() =>
        '${value.hour.toString().padLeft(2, '0')}:${value.minute.toString().padLeft(2, '0')}',
      xlsx.DateTimeCellValue() => value.toString(),
      xlsx.FormulaCellValue() => value.formula,
    };
  }

  String _headerKey(String value) {
    return value.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
  }

  /// Returns true if the string looks like a phone number:
  /// at least 7 digits after stripping spaces/dashes/dots.
  bool _looksLikePhone(String value) {
    if (value.isEmpty) return false;
    final digits = value.replaceAll(RegExp(r'[\s\-\(\)\+\.]'), '');
    // Must be mostly digits (at least 7) and not contain letters
    return digits.length >= 7 && RegExp(r'^\d+$').hasMatch(digits);
  }

  String _normalizePhone(String value) {
    return value.replaceAll(RegExp(r'[^0-9+]'), '');
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  Future<void> _editCustomer(Customer customer) async {
    final result = await showDialog<Customer>(
      context: context,
      builder: (context) => _CustomerDialog(customer: customer),
    );
    if (result == null) return;

    await _updateCustomer(customer, result);
  }

  Future<void> _updateCustomer(Customer customer, Customer result) async {
    final index = _customers.indexOf(customer);
    if (index == -1) return;

    final oldName = customer.name;
    setState(() {
      _customers[index] = result;
      for (var i = 0; i < _appointments.length; i++) {
        final appointment = _appointments[i];
        if (appointment.customerName == oldName) {
          _appointments[i] = appointment.copyWith(customerName: result.name);
        }
      }
      for (var i = 0; i < _bills.length; i++) {
        final bill = _bills[i];
        if (bill.customerName == oldName) {
          _bills[i] = Bill(
            bill.id,
            result.name,
            bill.services,
            bill.total,
            bill.date,
            bill.paymentMode,
            bill.servicePrices,
          );
        }
      }
    });
    await _saveState();
  }

  Future<void> _deleteCustomer(Customer customer,
      {bool skipConfirmation = false}) async {
    if (!RolePolicy.canDeleteCustomers(_activeRole)) return;
    if (!skipConfirmation) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Delete Client'),
          content: Text(
            'Delete ${customer.name}? Existing bills and bookings will stay in history.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Colors.red),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Delete'),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
    }

    setState(() => _customers.remove(customer));
    await _saveState();
  }

  /// Clears the notes field for any customer whose notes look like a phone number.
  /// Returns the count of customers that were cleaned.
  Future<int> _cleanPhoneFromNotes() async {
    int cleaned = 0;
    setState(() {
      for (var i = 0; i < _customers.length; i++) {
        final customer = _customers[i];
        if (customer.note.isNotEmpty && _looksLikePhone(customer.note)) {
          _customers[i] = Customer(
            customer.id,
            customer.name,
            customer.phone,
            '', // clear the note
            referredBy: customer.referredBy,
          );
          cleaned++;
        }
      }
    });
    if (cleaned > 0) await _saveState();
    return cleaned;
  }

  Future<void> _addService() async {
    final result = await showDialog<ParlourService>(
      context: context,
      builder: (context) => const _ServiceDialog(),
    );
    if (result == null) return;
    setState(() => _services.add(result));
    await _saveState();
  }

  Future<void> _editService(ParlourService service) async {
    final result = await showDialog<ParlourService>(
      context: context,
      builder: (context) => _ServiceDialog(service: service),
    );
    if (result == null) return;

    final index = _services.indexOf(service);
    if (index == -1) return;

    setState(() => _services[index] = result);
    await _saveState();
  }

  Future<void> _deleteService(ParlourService service) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete Service'),
        content: Text('Delete ${service.name}?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;
    setState(() => _services.remove(service));
    await _saveState();
  }

  Future<void> _addPurchase() async {
    final result = await showDialog<List<PurchaseItem>>(
      context: context,
      builder: (context) =>
          _PurchaseDialog(invoiceId: _nextPurchaseInvoiceId()),
    );
    if (result == null || result.isEmpty) return;

    setState(() => _purchases.addAll(result));
    await _saveState();
  }

  String _nextPurchaseInvoiceId() {
    final usedIds = _purchases.map((purchase) => purchase.invoiceId).toSet();
    var highest = 0;
    for (final purchase in _purchases) {
      final match = RegExp(r'^PI-(\d+)$').firstMatch(purchase.invoiceId);
      if (match == null) continue;
      final number = int.tryParse(match.group(1)!);
      if (number != null && number > highest) highest = number;
    }

    var next = highest + 1;
    var invoiceId = 'PI-${next.toString().padLeft(3, '0')}';
    while (usedIds.contains(invoiceId)) {
      next++;
      invoiceId = 'PI-${next.toString().padLeft(3, '0')}';
    }
    return invoiceId;
  }

  Future<void> _editPurchaseInvoice(String invoiceId, List<PurchaseItem> items) async {
    final result = await showDialog<List<PurchaseItem>>(
      context: context,
      builder: (context) => _PurchaseDialog(
        invoiceId: invoiceId,
        existingItems: items,
      ),
    );
    if (result == null || result.isEmpty) return;

    setState(() {
      _purchases.removeWhere((p) => p.invoiceId == invoiceId);
      _purchases.addAll(result);
    });
    await _saveState();
  }

  Future<void> _deletePurchaseInvoice(String invoiceId, int itemCount) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete Purchase Bill'),
        content: Text('Delete invoice $invoiceId with $itemCount item${itemCount == 1 ? '' : 's'}?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;
    setState(() => _purchases.removeWhere((p) => p.invoiceId == invoiceId));
    await _saveState();
  }

  Future<void> _addInvestment() async {
    final result = await showDialog<InvestmentTransaction>(
      context: context,
      builder: (context) => const _InvestmentDialog(),
    );
    if (result == null) return;

    setState(() => _investments.add(result));
    await _saveState();
  }

  Future<void> _editInvestment(InvestmentTransaction item) async {
    final result = await showDialog<InvestmentTransaction>(
      context: context,
      builder: (context) => _InvestmentDialog(transaction: item),
    );
    if (result == null) return;

    final index = _investments.indexOf(item);
    if (index == -1) return;

    setState(() => _investments[index] = result);
    await _saveState();
  }

  Future<void> _deleteInvestment(InvestmentTransaction item) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete Transaction'),
        content: Text('Delete "${item.title}" (${money(item.amount)})?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;
    setState(() => _investments.remove(item));
    await _saveState();
  }

  Future<void> _addBankAccount(BankAccount account) async {
    setState(() => _bankAccounts.add(account));
    await _saveState();
  }

  Future<void> _updateBankAccount(BankAccount account) async {
    final index = _bankAccounts.indexWhere((a) => a.id == account.id);
    if (index != -1) {
      setState(() => _bankAccounts[index] = account);
      await _saveState();
    }
  }

  Future<void> _deleteBankAccount(BankAccount account) async {
    setState(() => _bankAccounts.removeWhere((a) => a.id == account.id));
    await _saveState();
  }

  Future<void> _addAppointment({DateTime? initialDate}) async {
    final result = await showDialog<Appointment>(
      context: context,
      builder: (context) => _AppointmentDialog(
        customers: _customers,
        services: _services,
        initialDate: initialDate,
      ),
    );
    if (result == null) return;

    final newStart = result.time.hour * 60 + result.time.minute;
    final overlapping = _appointments.where((a) {
      if (a.status.trim().toLowerCase() == 'cancelled') return false;
      if (a.date.year != result.date.year ||
          a.date.month != result.date.month ||
          a.date.day != result.date.day) {
        return false;
      }
      final existingStart = a.time.hour * 60 + a.time.minute;
      return BookingSlotPolicy.rangesOverlap(
        startA: newStart,
        durationA: 30,
        startB: existingStart,
        durationB: 30,
      );
    }).toList();

    if (overlapping.isNotEmpty && mounted) {
      final proceed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Slot Overlap Warning'),
          content: Text(
            '${overlapping.first.customerName} already has an appointment near ${result.time.format(ctx)}. Book this slot anyway?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Book Anyway'),
            ),
          ],
        ),
      );
      if (proceed != true) return;
    }

    setState(() => _appointments.add(result));
    await _saveState();

    final customer = _customers.firstWhere((c) => c.name == result.customerName,
        orElse: () => const Customer('', '', '', ''));
    await scheduleAppointmentNotification(
      result,
      customer.phone,
      enabled: _bookingReminderEnabled,
      reminderMinutes: _reminderMinutes,
    );
    unawaited(scheduleDailySummaryNotification(_appointments));

    if (customer.phone.trim().isNotEmpty) {
      final dateStr =
          '${result.date.day.toString().padLeft(2, '0')}/${result.date.month.toString().padLeft(2, '0')}/${result.date.year}';
      final timeStr =
          '${result.time.hourOfPeriod == 0 ? 12 : result.time.hourOfPeriod}:${result.time.minute.toString().padLeft(2, '0')} ${result.time.period == DayPeriod.am ? 'AM' : 'PM'}';
      unawaited(WhatsappWebhookService.sendBookingStatusWebhook(
        bookingId:
            'appt_${result.date.millisecondsSinceEpoch}_${result.customerName.hashCode.abs()}',
        clientName: result.customerName,
        clientPhone: customer.phone.trim(),
        parlourName: _parlourName,
        bookingDate: dateStr,
        bookingTime: timeStr,
        serviceName: result.serviceName,
        isConfirmed: true,
      ));
    }

    // Auto-send WhatsApp poll if Green API is configured, else offer 1-tap WhatsApp
    if (_hasGreenApiSettings && customer.phone.trim().isNotEmpty) {
      await _sendGreenApiConfirmationPoll(result, customer.phone.trim());
    } else if (customer.phone.trim().isNotEmpty && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Booking saved for ${result.customerName}!'),
          action: SnackBarAction(
            label: 'Send WhatsApp',
            onPressed: () => unawaited(_openAppointmentWhatsApp(result)),
          ),
        ),
      );
    } else if (customer.phone.trim().isEmpty && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Booking saved (add customer phone for WhatsApp).'),
        ),
      );
    }
  }

  Future<void> _openAppointmentWhatsApp(Appointment appointment) async {
    final customer = _customers.firstWhere(
      (c) => c.name == appointment.customerName,
      orElse: () => const Customer('', '', '', ''),
    );
    final rawPhone = customer.phone.trim();
    if (rawPhone.isEmpty) {
      _showMessage('Customer phone number not found. Add phone in Clients.');
      return;
    }
    final phone = _normalizePhoneForWhatsApp(rawPhone);
    final dateStr =
        '${appointment.date.day.toString().padLeft(2, '0')}/${appointment.date.month.toString().padLeft(2, '0')}/${appointment.date.year}';
    final timeStr =
        '${appointment.time.hourOfPeriod == 0 ? 12 : appointment.time.hourOfPeriod}:${appointment.time.minute.toString().padLeft(2, '0')} ${appointment.time.period == DayPeriod.am ? 'AM' : 'PM'}';
    final msg = 'Namaste ${appointment.customerName},\n'
        'Your booking at $_parlourName is ${appointment.status}!\n'
        'Service: ${appointment.serviceName}\n'
        'Date: $dateStr\n'
        'Time: $timeStr\n'
        'Thank you!';
    final uri = Uri.parse(
      'https://wa.me/$phone?text=${Uri.encodeComponent(msg)}',
    );
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Future<void> _addConfirmedOnlineBooking({
    required String customerName,
    required String customerPhone,
    required String serviceName,
    required DateTime date,
    required TimeOfDay time,
    required double amount,
  }) async {
    final existingIndex = _customers.indexWhere(
      (c) =>
          c.name.toLowerCase() == customerName.toLowerCase() ||
          (customerPhone.isNotEmpty && c.phone == customerPhone),
    );
    if (existingIndex == -1 && customerName.isNotEmpty) {
      final newCust =
          Customer(customerName, customerPhone, '', 'Online Booking');
      setState(() => _customers.add(newCust));
    }

    final appointment = Appointment(
      customerName,
      serviceName,
      date,
      time,
      'Confirmed',
    );

    setState(() => _appointments.add(appointment));
    await _saveState();

    await scheduleAppointmentNotification(
      appointment,
      customerPhone,
      enabled: _bookingReminderEnabled,
      reminderMinutes: _reminderMinutes,
    );
    unawaited(scheduleDailySummaryNotification(_appointments));
  }

  Future<void> _openOnlineBookingsScreen() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (context) => OnlineBookingsScreen(
          parlourName: _parlourName,
          shopPhone: _shopPhone,
          shopAddress: _shopAddress,
          existingAppointments: _appointments.map((a) {
            final hour = a.time.hourOfPeriod == 0 ? 12 : a.time.hourOfPeriod;
            final minute = a.time.minute.toString().padLeft(2, '0');
            final period = a.time.period == DayPeriod.am ? 'AM' : 'PM';
            final slot = '${hour.toString().padLeft(2, '0')}:$minute $period';
            return {
              'customerName': a.customerName,
              'serviceName': a.serviceName,
              'date': a.date,
              'timeSlot': slot,
              'status': a.status,
            };
          }).toList(),
          onAddConfirmedAppointment: _addConfirmedOnlineBooking,
        ),
      ),
    );
    setState(() {});
  }

  Future<void> _editAppointment(Appointment appointment) async {
    final result = await showDialog<Appointment>(
      context: context,
      builder: (context) => _AppointmentDialog(
          customers: _customers, services: _services, appointment: appointment),
    );
    if (result == null) return;

    final index = _appointments.indexOf(appointment);
    if (index == -1) return;

    setState(() => _appointments[index] = result);
    await _saveState();

    await cancelAppointmentNotification(appointment);
    final customer = _customers.firstWhere((c) => c.name == result.customerName,
        orElse: () => const Customer('', '', '', ''));
    await scheduleAppointmentNotification(
      result,
      customer.phone,
      enabled: _bookingReminderEnabled,
      reminderMinutes: _reminderMinutes,
    );
    unawaited(scheduleDailySummaryNotification(_appointments));
    if (result.status == 'Pending') {
      await _sendAppointmentConfirmationMessage(result);
    }
  }

  Future<void> _confirmAppointment(Appointment appointment) async {
    final index = _appointments.indexOf(appointment);
    if (index == -1) return;

    final updated = appointment.copyWith(status: 'Confirmed');

    setState(() => _appointments[index] = updated);
    await _saveState();
  }

  Future<void> _markAppointmentArrived(Appointment appointment) async {
    final index = _appointments.indexOf(appointment);
    if (index == -1) return;

    final updated = appointment.copyWith(status: 'Arrived');

    setState(() => _appointments[index] = updated);
    await _saveState();
    await cancelAppointmentNotification(appointment);
  }

  Future<void> _sendAppointmentConfirmationMessage(
      Appointment appointment) async {
    final customer = _customers.firstWhere(
      (c) => c.name == appointment.customerName,
      orElse: () => const Customer('', '', '', ''),
    );
    final phone = customer.phone.trim();
    if (phone.isEmpty) return;

    // Auto-send poll if Green API is configured â€” no confirmation dialog needed
    if (!_hasGreenApiSettings) return;

    await _sendGreenApiConfirmationPoll(appointment, phone);
  }

  bool get _hasGreenApiSettings =>
      _greenApiUrl.trim().isNotEmpty &&
      _greenApiInstanceId.trim().isNotEmpty &&
      _greenApiToken.trim().isNotEmpty;

  Future<void> _sendGreenApiConfirmationPoll(
    Appointment appointment,
    String phone,
  ) async {
    final normalizedPhone = _normalizePhoneForWhatsApp(phone);
    final apiUrl = _greenApiUrl.trim().replaceFirst(RegExp(r'/+$'), '');
    final uri = Uri.parse(
      '$apiUrl/waInstance${_greenApiInstanceId.trim()}/sendPoll/${_greenApiToken.trim()}',
    );
    final date =
        '${appointment.date.day.toString().padLeft(2, '0')}/${appointment.date.month.toString().padLeft(2, '0')}/${appointment.date.year}';

    try {
      final response = await http.post(
        uri,
        headers: const {'Content-Type': 'application/json'},
        body: jsonEncode({
          'chatId': '$normalizedPhone@c.us',
          'message':
              'Confirm your booking: ${appointment.serviceName} on $date at ${appointment.time.format(context)}',
          'options': [
            {'optionName': 'âœ… Yes, I confirm'},
            {'optionName': 'âŒ No, cancel'},
          ],
          'multipleAnswers': false,
        }),
      );

      if (response.statusCode >= 200 && response.statusCode < 300) {
        final decoded = jsonDecode(response.body) as Map<String, dynamic>;
        final idMessage = decoded['idMessage'] as String?;
        if (idMessage != null && idMessage.isNotEmpty) {
          await _setAppointmentPollId(appointment, idMessage);
          await _configureGreenApiNotifications();
        }
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('âœ… WhatsApp poll sent'),
            backgroundColor: Colors.green,
          ),
        );
        return;
      }

      if (mounted) {
        final body = response.body.trim();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: Colors.red,
            content: Text(
              body.isEmpty
                  ? 'Poll failed: HTTP ${response.statusCode}'
                  : 'Poll failed: $body',
            ),
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Poll failed. Check internet and Green API details.'),
          ),
        );
      }
    }
  }

  Future<void> _setAppointmentPollId(
    Appointment appointment,
    String pollId,
  ) async {
    final index = _appointments.indexWhere(
      (item) =>
          item.customerName == appointment.customerName &&
          item.serviceName == appointment.serviceName &&
          item.date.year == appointment.date.year &&
          item.date.month == appointment.date.month &&
          item.date.day == appointment.date.day &&
          item.time.hour == appointment.time.hour &&
          item.time.minute == appointment.time.minute,
    );
    if (index == -1) return;

    setState(() {
      _appointments[index] =
          _appointments[index].copyWith(confirmationPollId: pollId);
    });
    await _saveState();
  }

  Future<void> _configureGreenApiNotifications() async {
    if (!RolePolicy.canSendWithGreenApi(_activeRole)) return;
    if (!_hasGreenApiSettings) return;

    final apiUrl = _greenApiUrl.trim().replaceFirst(RegExp(r'/+$'), '');
    final uri = Uri.parse(
      '$apiUrl/waInstance${_greenApiInstanceId.trim()}/setSettings/${_greenApiToken.trim()}',
    );

    try {
      await http.post(
        uri,
        headers: const {'Content-Type': 'application/json'},
        body: jsonEncode({
          'webhookUrl': '',
          'incomingWebhook': 'yes',
          'outgoingAPIMessageWebhook': 'yes',
          'outgoingMessageWebhook': 'yes',
          'pollMessageWebhook': 'yes',
        }),
      );
    } catch (_) {
      // Poll sending can still work; notification setup errors are shown via poll status checks.
    }
  }

  Future<void> _checkGreenApiNotifications() async {
    if (!RolePolicy.canSendWithGreenApi(_activeRole)) return;
    if (!_hasGreenApiSettings || _checkingGreenApiNotifications) return;
    _checkingGreenApiNotifications = true;

    try {
      for (var i = 0; i < 5; i++) {
        final notification = await _receiveGreenApiNotification();
        if (notification == null) break;

        final receiptId = notification['receiptId'];
        final body = notification['body'];
        if (body is Map<String, dynamic>) {
          await _handleGreenApiNotificationBody(body);
        }
        if (receiptId != null) {
          await _deleteGreenApiNotification(receiptId);
        }
      }
    } finally {
      _checkingGreenApiNotifications = false;
    }
  }

  Future<Map<String, dynamic>?> _receiveGreenApiNotification() async {
    final apiUrl = _greenApiUrl.trim().replaceFirst(RegExp(r'/+$'), '');
    final uri = Uri.parse(
      '$apiUrl/waInstance${_greenApiInstanceId.trim()}/receiveNotification/${_greenApiToken.trim()}',
    );

    try {
      final response = await http.get(uri);
      if (response.statusCode != 200 || response.body.trim().isEmpty) {
        return null;
      }
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic> && decoded.isNotEmpty) {
        return decoded;
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  Future<void> _deleteGreenApiNotification(Object receiptId) async {
    final apiUrl = _greenApiUrl.trim().replaceFirst(RegExp(r'/+$'), '');
    final uri = Uri.parse(
      '$apiUrl/waInstance${_greenApiInstanceId.trim()}/deleteNotification/${_greenApiToken.trim()}/$receiptId',
    );

    try {
      await http.delete(uri);
    } catch (_) {}
  }

  Future<void> _handleGreenApiNotificationBody(
    Map<String, dynamic> body,
  ) async {
    // Deep-search the notification for any poll vote data
    // Green API can nest it differently across versions
    final String raw = jsonEncode(body);

    // Must contain poll-related keywords
    if (!raw.contains('poll') && !raw.contains('Poll')) return;

    // Extract votes from anywhere in the structure
    Map<String, dynamic>? pollData;
    final messageData = body['messageData'];
    if (messageData is Map<String, dynamic>) {
      pollData = messageData['pollMessageData'] as Map<String, dynamic>?;
    }
    pollData ??= body['pollMessageData'] as Map<String, dynamic>?;
    if (pollData == null) return;

    final votes = pollData['votes'];
    if (votes is! List || votes.isEmpty) return;

    var selectedStatus = '';
    for (final vote in votes.whereType<Map>()) {
      final optionName = '${vote['optionName']}'.trim().toLowerCase();
      final voters = vote['optionVoters'];
      final hasVoters = voters is List && voters.isNotEmpty;
      if (!hasVoters) continue;

      if (optionName.contains('yes') || optionName.contains('confirm')) {
        selectedStatus = 'Confirmed';
        break;
      } else if (optionName.contains('no') || optionName.contains('cancel')) {
        selectedStatus = 'Cancelled';
        break;
      }
    }

    if (selectedStatus.isEmpty) return;

    // Try to match by stored poll ID first
    final pollId = (pollData['stanzaId'] ??
        pollData['pollMessageId'] ??
        body['idMessage']) as String?;

    var index = pollId != null
        ? _appointments.indexWhere((a) => a.confirmationPollId == pollId)
        : -1;

    // Fallback: update the most recent Pending appointment
    if (index == -1) {
      index = _appointments.lastIndexWhere((a) => a.status == 'Pending');
    }

    if (index == -1) return;

    setState(() {
      _appointments[index] =
          _appointments[index].copyWith(status: selectedStatus);
    });
    await _saveState();

    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor:
            selectedStatus == 'Confirmed' ? Colors.green : Colors.red,
        content: Text(
          '${_appointments[index].customerName} booking $selectedStatus via WhatsApp',
        ),
      ),
    );
  }

  String _normalizePhoneForWhatsApp(String phone) {
    final digits = phone.replaceAll(RegExp(r'\D'), '');
    if (digits.length == 10) return '91$digits';
    return digits;
  }

  Future<void> _deleteAppointment(Appointment appointment) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete Booking'),
        content: Text(
          'Delete ${appointment.customerName} - ${appointment.serviceName}?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    setState(() => _appointments.remove(appointment));
    await _saveState();
    await cancelAppointmentNotification(appointment);
    unawaited(scheduleDailySummaryNotification(_appointments));
  }

  Future<void> _addBill({Customer? forCustomer}) async {
    final result = await showModalBottomSheet<Bill>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (context) => _BillDialog(
        customers: _customers,
        services: _services,
        initialCustomer: forCustomer,
        invoiceId: _nextInvoiceId(),
      ),
    );
    if (result == null) return;
    setState(() {
      _ensureCustomerForName(result.customerName);
      final createdEvent = BillAuditEvent(action: 'created', by: _activeRole?.name ?? 'admin', at: DateTime.now()).toJson();
      _bills.add(result.copyWith(auditLog: [...result.auditLog, createdEvent]));
    });
    await _saveState();
  }

  String _nextInvoiceId() {
    final usedIds = _bills.map((bill) => bill.id.trim()).toSet();
    final prefix = _billPrefix.trim();
    var highest = _billStartNumber - 1;
    for (final bill in _bills) {
      final id = bill.id.trim();
      final match = RegExp(r'(\d+)$').firstMatch(id);
      if (match != null) {
        final number = int.tryParse(match.group(1)!);
        if (number != null && number > highest) highest = number;
      }
    }

    var next = highest + 1;
    if (next < _billStartNumber) next = _billStartNumber;
    var invoiceId = '$prefix${next.toString().padLeft(3, '0')}';
    while (usedIds.contains(invoiceId)) {
      next++;
      invoiceId = '$prefix${next.toString().padLeft(3, '0')}';
    }
    return invoiceId;
  }

  Future<void> _editBill(Bill bill) async {
    final result = await showModalBottomSheet<Bill>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (context) =>
          _BillDialog(customers: _customers, services: _services, bill: bill),
    );
    if (result == null) return;

    final index = _bills.indexOf(bill);
    if (index == -1) return;

    setState(() {
      _ensureCustomerForName(result.customerName);
      final editedEvent = BillAuditEvent(action: 'edited', by: _activeRole?.name ?? 'admin', at: DateTime.now()).toJson();
      _bills[index] = result.copyWith(auditLog: [...bill.auditLog, editedEvent]);
    });
    await _saveState();
  }

  Future<void> _deleteBill(Bill bill) async {
    if (!RolePolicy.canCancelBill(_activeRole)) return;
    if (bill.isCancelled) return;
    final reasonController = TextEditingController();
    String? reasonError;
    final reason = await showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Cancel Bill'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Cancel bill ${bill.id} for ${bill.customerName}? (Bills are never hard-deleted.)'),
              const SizedBox(height: 12),
              TextField(
                controller: reasonController,
                maxLines: 2,
                decoration: InputDecoration(
                  labelText: 'Cancellation reason (required)',
                  errorText: reasonError,
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Back'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Colors.red),
              onPressed: () {
                final err = BillCancellationPolicy.validateReason(reasonController.text);
                if (err != null) {
                  setDialogState(() => reasonError = err);
                  return;
                }
                Navigator.pop(context, reasonController.text.trim());
              },
              child: const Text('Cancel Bill'),
            ),
          ],
        ),
      ),
    );
    reasonController.dispose();
    if (reason == null) return;

    final index = _bills.indexOf(bill);
    if (index == -1) return;
    final now = DateTime.now();
    final actor = _activeRole?.name ?? 'admin';
    final updatedAudit = <Map<String, dynamic>>[
      ...bill.auditLog,
      BillAuditEvent(action: 'cancelled', by: actor, at: now, reason: reason).toJson(),
    ];
    setState(() {
      _bills[index] = bill.copyWith(
        isCancelled: true,
        cancelReason: reason,
        cancelledAt: now,
        cancelledBy: actor,
        auditLog: updatedAudit,
      );
    });
    await _saveState();
  }

  void _ensureCustomerForName(String name) {
    final normalizedName = name.trim();
    if (normalizedName.isEmpty) return;

    final exists = _customers.any(
      (customer) =>
          customer.name.trim().toLowerCase() == normalizedName.toLowerCase(),
    );
    if (exists) return;

    _customers.add(Customer(
      'C-${DateTime.now().microsecondsSinceEpoch}',
      normalizedName,
      '',
      '',
    ));
  }

  void _reconcileCustomersFromActivity() {
    final names = <String>{
      for (final bill in _bills) bill.customerName,
      for (final appointment in _appointments) appointment.customerName,
    };
    for (final name in names) {
      _ensureCustomerForName(name);
    }
  }

  Future<void> _loadSavedState() async {
    var raw = await _localStore.loadStateJson();
    if (raw == null || raw.isEmpty) {
      final prefs = await SharedPreferences.getInstance();
      raw = prefs.getString(_storageKey);
      if (raw != null && raw.isNotEmpty) {
        await _localStore.saveStateJson(raw);
      }
    }

    if (raw == null || raw.isEmpty) {
      setState(() {
        _mergeSeedCustomers();
        _initialLoadDone = true;
      });
      await _saveState();
      return;
    }

    try {
      final data = jsonDecode(raw) as Map<String, dynamic>;
      if (!mounted) return;
      _applyBackupData(data);
      var addedSeedCustomers = 0;
      setState(() {
        addedSeedCustomers = _mergeSeedCustomers();
        _initialLoadDone = true;
      });
      if (addedSeedCustomers > 0) {
        await _saveState();
      }
      if (_setupCompleted && !_hasBusinessData(data) && addedSeedCustomers == 0) {
        _scheduleFirstRunRestorePrompt();
      }
      unawaited(_tryScheduledDailyGoogleBackup());
      unawaited(scheduleDailySummaryNotification(_appointments));
      unawaited(_pullCloudSyncIfNeeded());
    } catch (_) {
      // Keep default data if an older/corrupt saved payload is found.
      setState(() {
        _mergeSeedCustomers();
        _initialLoadDone = true;
      });
      await _saveState();
    }
  }

  void _scheduleFirstTimeSetup() {
    if (_setupDialogShown || _setupCompleted) return;
    _setupDialogShown = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final updated = await showDialog<_ShopSettings>(
        context: context,
        barrierDismissible: false,
        builder: (_) => const SizedBox.shrink(),
      );
      if (updated != null && mounted) {
        setState(() => _applyShopSettings(updated));
        await _saveState();
      }
    });
  }

  Future<void> _saveState() async {
    await _localStore.saveStateJson(jsonEncode(_backupPayload()));
    await _syncCoordinator.markLocalChange();
    if (mounted) setState(() {});
    await _requestAndroidBackup();
    unawaited(_tryAutoGoogleBackup());
    unawaited(_syncCloudTrialStatus());
    unawaited(_tryAutoCloudBackup());
  }

  Future<void> _pullCloudSyncIfNeeded() async {
    try {
      final cloud = await CloudTrialService.fetchCloudBackupWithMeta();
      final decoded = jsonDecode(cloud.payloadJson);
      if (decoded is! Map<String, dynamic>) return;
      final cloudBillsCount =
          decoded['bills'] is List ? (decoded['bills'] as List).length : 0;
      final cloudParlour = (decoded['parlourName'] ?? '').toString().trim();
      final cloudIsPlaceholder =
          (cloudParlour.isEmpty || cloudParlour == 'My Beauty Parlour') &&
              cloudBillsCount <= 5;
      final localHasData = _hasBusinessData(_backupPayload());
      final localIsPlaceholder =
          _parlourName == 'My Beauty Parlour' && _bills.length <= 5;
      final cloudIsNewer = !_syncCoordinator.pendingSync &&
          cloud.backedUpAt != null &&
          (_syncCoordinator.lastSyncedAt == null ||
              cloud.backedUpAt!.isAfter(_syncCoordinator.lastSyncedAt!));

      final shouldApplyCloud = !localHasData ||
          (localIsPlaceholder && cloudBillsCount > _bills.length) ||
          (!cloudIsPlaceholder && cloudIsNewer);

      if (shouldApplyCloud) {
        if (!mounted) return;
        setState(() {
          _applyBackupData(decoded);
        });
        await _localStore.saveStateJson(jsonEncode(_backupPayload()));
        await _syncCoordinator.markSyncSuccess();
        if (mounted) setState(() {});
      } else if (_bills.length > cloudBillsCount || _syncCoordinator.pendingSync) {
        unawaited(_tryAutoCloudBackup());
      } else {
        await _syncCoordinator.markSyncSuccess();
        if (mounted) setState(() {});
      }
    } catch (e) {
      final msg = e.toString();
      if (msg.contains('No cloud backup found') || msg.contains('404')) {
        if (_setupCompleted || _bills.isNotEmpty || _customers.isNotEmpty) {
          unawaited(_tryAutoCloudBackup());
        }
      }
    }
  }

  Future<void> _tryAutoCloudBackup({bool showFeedback = false}) async {
    if (!_setupCompleted && _bills.isEmpty && _customers.isEmpty) return;
    if (!_syncCoordinator.beginSync()) return;
    if (mounted) setState(() {});

    try {
      final safePayload =
          BackupExportService.stripSensitiveDefaults(_backupPayload());
      final jsonStr = jsonEncode(safePayload);
      await CloudTrialService.uploadCloudBackup(payloadJson: jsonStr);
      await _syncCoordinator.markSyncSuccess();
      if (showFeedback && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Online sync complete! All offline changes saved.'),
          ),
        );
      }
    } catch (e) {
      _syncCoordinator.markSyncFailure(e);
      if (showFeedback && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Offline mode: data saved on this device and will auto-sync when online.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() {});
      if (_syncCoordinator.queuedResync) {
        unawaited(_tryAutoCloudBackup());
      }
    }
  }

  Widget _buildSyncStatusChip() {
    final syncing = _syncCoordinator.isSyncing;
    final pending = _syncCoordinator.pendingSync;
    final color = syncing
        ? Colors.blue
        : (pending ? Colors.orange : Colors.green);
    final label = syncing
        ? 'Syncing...'
        : (pending ? 'Offline • Saved' : 'Synced');
    final icon = syncing
        ? Icons.sync_rounded
        : (pending ? Icons.cloud_off_rounded : Icons.cloud_done_rounded);

    return Tooltip(
      message: pending
          ? 'Saved locally on device. Tap to manage sync.'
          : (_syncCoordinator.lastSyncedAt != null
              ? 'Last synced: ${DateFormat('dd/MM hh:mm a').format(_syncCoordinator.lastSyncedAt!)}'
              : 'Tap to check cross-device sync'),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: syncing ? null : _showCloudSyncDialog,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: color.withOpacity(0.12),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: color.withOpacity(0.3)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (syncing)
                SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: color,
                  ),
                )
              else
                Icon(icon, size: 14, color: color),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: color,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showCloudSyncDialog() async {
    final info = await CloudTrialService.getSyncIdentityInfo();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) {
        var working = false;
        String? statusMsg;
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            return AlertDialog(
              title: const Row(
                children: [
                  Icon(Icons.cloud_sync_rounded),
                  SizedBox(width: 8),
                  Text('Cloud Sync (Desktop & Mobile)'),
                ],
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: (info.isAccountLinked
                              ? Colors.green
                              : Colors.orange)
                          .withOpacity(0.1),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: (info.isAccountLinked
                                ? Colors.green
                                : Colors.orange)
                            .withOpacity(0.35),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          info.isAccountLinked
                              ? 'Account Sync Active (${info.email ?? "Signed in"})'
                              : 'Device-Only Sync (Not Linked)',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            color: info.isAccountLinked
                                ? Colors.green.shade800
                                : Colors.orange.shade900,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          info.isAccountLinked
                              ? 'Desktop અને Mobile બંનેમાં આ જ Google એકાઉન્ટથી Sign In રાખશો એટલે બંનેમાં એકસરખો ડેટા રહેશે.'
                              : 'અત્યારે આ ડિવાઇસનો ડેટા અલગ છે. Desktop અને Mobile માં એકસરખો ડેટા લાવવા બંનેમાં એક જ Google એકાઉન્ટ Link કરો.',
                          style: const TextStyle(fontSize: 12.5),
                        ),
                      ],
                    ),
                  ),
                  if (statusMsg != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      statusMsg!,
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  ],
                ],
              ),
              actions: [
                TextButton(
                  onPressed: working ? null : () => Navigator.of(ctx).pop(),
                  child: const Text('Close'),
                ),
                if (!info.isAccountLinked)
                  FilledButton.icon(
                    onPressed: working
                        ? null
                        : () async {
                            setDialogState(() {
                              working = true;
                              statusMsg = 'Signing in with Google...';
                            });
                            try {
                              await AuthService().signInWithGoogle();
                              await _pullCloudSyncIfNeeded();
                              if (ctx.mounted) Navigator.of(ctx).pop();
                              if (mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text(
                                      'Google Account linked & Cloud Sync complete!',
                                    ),
                                  ),
                                );
                              }
                            } catch (e) {
                              setDialogState(() {
                                working = false;
                                statusMsg = 'Google Sign-In failed: $e';
                              });
                            }
                          },
                    icon: const Icon(Icons.login_rounded, size: 18),
                    label: const Text('Link Google & Sync'),
                  )
                else
                  FilledButton.icon(
                    onPressed: working
                        ? null
                        : () async {
                            setDialogState(() {
                              working = true;
                              statusMsg = 'Syncing with cloud...';
                            });
                            await _pullCloudSyncIfNeeded();
                            await _tryAutoCloudBackup(showFeedback: false);
                            if (ctx.mounted) Navigator.of(ctx).pop();
                          },
                    icon: const Icon(Icons.sync_rounded, size: 18),
                    label: const Text('Sync Now'),
                  ),
              ],
            );
          },
        );
      },
    );
  }

  List<String> _activeFeatureList() {
    final list = <String>[];
    if (_bills.isNotEmpty) list.add('Billing');
    if (_upiId.trim().isNotEmpty || _bankAccountNumber.trim().isNotEmpty) {
      list.add('4x5 Print & QR');
    }
    if (_staffLoginEnabled) list.add('Staff Login');
    if (_purchases.isNotEmpty) list.add('Purchases');
    if (_bankAccounts.isNotEmpty) list.add('Bank Balance');
    if (_bills.length >= 5) list.add('Reports');
    if (list.isEmpty) list.add('Billing');
    return list;
  }

  Future<void> _syncCloudTrialStatus() async {
    if (_checkingTrial) return;
    _checkingTrial = true;
    try {
      final status = await CloudTrialService.syncAndFetchStatus(
        parlourName: _parlourName,
        ownerName: _ownerName,
        phone: _shopPhone,
        city: _shopAddress,
        billsCount: _bills.length,
        clientsCount: _customers.length,
        featuresUsed: _activeFeatureList(),
      );
      if (mounted) {
        setState(() => _cloudTrialStatus = status);
      }
    } finally {
      _checkingTrial = false;
    }
  }

  int _mergeSeedCustomers() {
    // Generic multi-parlour app starts with a clean client list.
    return 0;
  }

  Future<void> _requestAndroidBackup() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;

    try {
      await _backupChannel.invokeMethod<void>('dataChanged');
    } catch (_) {
      // Backup is best-effort. Local persistence still works without it.
    }
  }

  Future<String> _backupToGoogleDrive() async {
    if (!_isGoogleDriveConfigured) {
      return 'Local phone data is already saving automatically.';
    }

    final account = await _uploadBackupToDrive(interactive: true);
    if (account != null) {
      await _markDailyGoogleBackupDone();
    }
    return 'Backup saved to ${account ?? 'Google Drive'}';
  }

  Future<String> _connectGmailForBackup() async {
    if (!_isGoogleDriveConfigured) {
      return 'Google login is not configured yet. Local phone data is still saving on this device.';
    }

    final account = await _uploadBackupToDrive(interactive: true);
    if (account != null) {
      await _markDailyGoogleBackupDone();
    }
    return 'Gmail connected and backup saved to ${account ?? 'Google Drive'}.';
  }

  Future<String> _restoreFromGoogleDrive() async {
    if (!_isGoogleDriveConfigured) {
      return 'Google Drive restore is not set up. Local phone data is still available.';
    }

    final data = await _downloadBackupFromDrive(interactive: true);
    if (!mounted) return 'Backup restored';

    _applyBackupData(data);
    await _saveState();
    final account = await _savedBackupAccount();
    return 'Backup restored from ${account ?? 'Google Drive'}';
  }

  Future<String> _shareLocalBackup() async {
    final timestamp = DateTime.now()
        .toIso8601String()
        .replaceAll(':', '-')
        .replaceAll('.', '-');
    final fileName = 'nupur_beauty_parlour_backup_$timestamp.json';
    final bytes = utf8.encode(BackupExportService.encodePrettyBackup(_backupPayload()));

    await SharePlus.instance.share(
      ShareParams(
        files: [
          XFile.fromData(
            bytes,
            mimeType: 'application/json',
            name: fileName,
          ),
        ],
        fileNameOverrides: [fileName],
        subject: 'Nupur Beauty Parlour data backup',
        text:
            'Backup for $_backupEmail. Restore this file inside the Nupur Beauty Parlour app.',
      ),
    );

    return 'Backup file is ready to share.';
  }

  Future<String> _importLocalBackup() async {
    const backupType = XTypeGroup(
      label: 'Nupur Beauty Parlour backup',
      extensions: ['json'],
      mimeTypes: ['application/json'],
    );

    final file = await openFile(acceptedTypeGroups: [backupType]);
    if (file == null) {
      return 'Import cancelled.';
    }

    final rawJson = utf8.decode(await file.readAsBytes());
    final validation = BackupExportService.validateBackupJson(rawJson);
    if (!validation.isValid) {
      throw StateError(validation.errors.join(' '));
    }

    _applyBackupData(BackupExportService.stripSensitiveDefaults(validation.data));
    await _saveState();
    return 'Backup imported on this phone.';
  }

  void _applyBackupData(Map<String, dynamic> data) {
    final deletedIds = (data['deletedCustomerIds'] as List? ?? []).whereType<String>().toSet();
    _deletedCustomerIds..clear()..addAll(deletedIds);
    final customers = (data['customers'] as List? ?? [])
        .whereType<Map>()
        .map((item) => Customer.fromJson(Map<String, dynamic>.from(item)))
        .toList();
    final services = (data['services'] as List? ?? [])
        .whereType<Map>()
        .map((item) => ParlourService.fromJson(Map<String, dynamic>.from(item)))
        .toList();
    final appointments = (data['appointments'] as List? ?? [])
        .whereType<Map>()
        .map((item) => Appointment.fromJson(Map<String, dynamic>.from(item)))
        .toList();
    final bills = (data['bills'] as List? ?? [])
        .whereType<Map>()
        .map((item) => Bill.fromJson(Map<String, dynamic>.from(item)))
        .toList();
    final purchases = (data['purchases'] as List? ?? [])
        .whereType<Map>()
        .map((item) => PurchaseItem.fromJson(Map<String, dynamic>.from(item)))
        .toList();
    final investments = (data['investments'] as List? ?? [])
        .whereType<Map>()
        .map((item) =>
            InvestmentTransaction.fromJson(Map<String, dynamic>.from(item)))
        .toList();
    final bankAccounts = (data['bankAccounts'] as List? ?? [])
        .whereType<Map>()
        .map((item) => BankAccount.fromJson(Map<String, dynamic>.from(item)))
        .toList();

    setState(() {
      _customers
        ..clear()
        ..addAll(customers);
      if (services.isNotEmpty) {
        _services
          ..clear()
          ..addAll(services);
      }
      _appointments
        ..clear()
        ..addAll(appointments);
      _bills
        ..clear()
        ..addAll(bills);
      _purchases
        ..clear()
        ..addAll(purchases);
      _investments
        ..clear()
        ..addAll(investments);
      _bankAccounts
        ..clear()
        ..addAll(bankAccounts);
      _reconcileCustomersFromActivity();
      final settings = data['settings'] is Map
          ? _ShopSettings.fromJson(
              Map<String, dynamic>.from(data['settings'] as Map),
              _shopSettings,
            )
          : _ShopSettings.fromJson(data, _shopSettings);
      _applyShopSettings(settings);
    });
  }

  bool _hasBusinessData(Map<String, dynamic> data) {
    final customers = data['customers'] as List?;
    final appointments = data['appointments'] as List?;
    final bills = data['bills'] as List?;
    final purchases = data['purchases'] as List?;
    final investments = data['investments'] as List?;
    final bankAccounts = data['bankAccounts'] as List?;
    return (customers?.isNotEmpty ?? false) ||
        (appointments?.isNotEmpty ?? false) ||
        (bills?.isNotEmpty ?? false) ||
        (purchases?.isNotEmpty ?? false) ||
        (investments?.isNotEmpty ?? false) ||
        (bankAccounts?.isNotEmpty ?? false);
  }

  void _scheduleFirstRunRestorePrompt() {
    // Google sign-in should only open after the user taps a backup/restore
    // button. Some Android devices keep re-opening the account chooser when an
    // automatic first-run prompt starts the flow.
  }

  Future<void> _showFirstRunRestorePrompt() async {
    final shouldRestore = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Restore previous data?'),
        content: Text(
          'Sign in with $_backupEmail to restore your customers, appointments, bills, services, and settings from Google Drive.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Not now'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(context, true),
            icon: const Icon(Icons.login_outlined),
            label: const Text('Login & Restore'),
          ),
        ],
      ),
    );

    if (shouldRestore != true || !mounted) return;
    try {
      final message = await _restoreFromGoogleDrive();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message)),
      );
    } catch (e) {
      if (!mounted) return;
      final message = _friendlyBackupError(e);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message), backgroundColor: Colors.red),
      );
    }
  }

  String _friendlyBackupError(Object error) {
    final message = error.toString().replaceFirst('Bad state: ', '');
    if (message.contains('GoogleSignInExceptionCode.canceled') ||
        message.contains('Account reauth failed')) {
      return 'Google login was cancelled or expired. Tap Backup to Google Drive again, choose the backup Gmail, and allow Drive permission.';
    }
    if (message.contains('clientConfigurationError') ||
        message.contains('providerConfigurationError') ||
        message.contains('ApiException: 10')) {
      return 'Google backup is not configured correctly. Rebuild the APK with the correct Google Web Client ID and Android SHA-1 setup.';
    }
    return message;
  }

  Future<void> _tryAutoGoogleBackup() async {
    if (!_isGoogleDriveConfigured) return;
    if (!_autoBackupEnabled) return;
    if (await _savedBackupAccount() == null) return;

    try {
      final account = await _uploadBackupToDrive(interactive: false);
      if (account != null) {
        await _markDailyGoogleBackupDone();
      }
    } catch (_) {
      // User can still use Backup Now from Settings.
    }
  }

  Future<void> _tryScheduledDailyGoogleBackup() async {
    if (!_isGoogleDriveConfigured) return;
    if (!_autoBackupEnabled) return;
    if (await _savedBackupAccount() == null) return;
    if (!_hasAnyLocalBusinessData) return;

    final prefs = await SharedPreferences.getInstance();
    final today = _backupDateStamp(DateTime.now());
    if (prefs.getString(_dailyBackupDateKey) == today) return;

    try {
      final account = await _uploadBackupToDrive(interactive: false);
      if (account != null) {
        await prefs.setString(_dailyBackupDateKey, today);
      }
    } catch (_) {
      // Daily backup will be retried next time the app opens or resumes.
    }
  }

  Future<void> _markDailyGoogleBackupDone() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        _dailyBackupDateKey, _backupDateStamp(DateTime.now()));
  }

  String _backupDateStamp(DateTime date) {
    return '${date.year.toString().padLeft(4, '0')}-'
        '${date.month.toString().padLeft(2, '0')}-'
        '${date.day.toString().padLeft(2, '0')}';
  }

  bool get _hasAnyLocalBusinessData =>
      _customers.isNotEmpty ||
      _appointments.isNotEmpty ||
      _bills.isNotEmpty ||
      _purchases.isNotEmpty ||
      _bankAccounts.isNotEmpty;

  Future<String?> _uploadBackupToDrive({required bool interactive}) async {
    final session = await _driveSession(interactive: interactive);
    if (session == null) return null;

    final bytes = utf8.encode(BackupExportService.encodePrettyBackup(_backupPayload()));
    final existing = await _findDriveBackup(session.driveApi);
    final media = drive.Media(
      Stream<List<int>>.value(bytes),
      bytes.length,
      contentType: 'application/json',
    );

    if (existing?.id == null) {
      await session.driveApi.files.create(
        drive.File()
          ..name = _driveBackupFileName
          ..parents = ['appDataFolder'],
        uploadMedia: media,
        uploadOptions: drive.UploadOptions.defaultOptions,
        $fields: 'id,name',
      );
    } else {
      await session.driveApi.files.update(
        drive.File()..name = _driveBackupFileName,
        existing!.id!,
        uploadMedia: media,
        uploadOptions: drive.UploadOptions.defaultOptions,
        $fields: 'id,name',
      );
    }

    return session.email;
  }

  Future<Map<String, dynamic>> _downloadBackupFromDrive({
    required bool interactive,
  }) async {
    final session = await _driveSession(interactive: interactive);
    if (session == null) {
      throw StateError('Please sign in with your backup Gmail first.');
    }

    final backup = await _findDriveBackup(session.driveApi);
    if (backup?.id == null) {
      throw StateError('No Google Drive backup found for ${session.email}.');
    }

    final response = await session.driveApi.files.get(
      backup!.id!,
      downloadOptions: drive.DownloadOptions.fullMedia,
    );
    final media = response as drive.Media;
    final bytes = await media.stream.expand((chunk) => chunk).toList();
    return jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
  }

  Map<String, dynamic> _backupPayload() {
    return {
      'updatedAt': DateTime.now().toIso8601String(),
      'parlourName': _parlourName,
      'ownerName': _ownerName,
      'settings': _shopSettings.toJson(),
      'customers': _customers.map((customer) => customer.toJson()).toList(),
      'services': _services.map((service) => service.toJson()).toList(),
      'appointments':
          _appointments.map((appointment) => appointment.toJson()).toList(),
      'bills': _bills.map((bill) => bill.toJson()).toList(),
      'purchases': _purchases.map((purchase) => purchase.toJson()).toList(),
      'investments':
          _investments.map((investment) => investment.toJson()).toList(),
      'bankAccounts':
          _bankAccounts.map((account) => account.toJson()).toList(),
    };
  }

  Future<_DriveSession?> _driveSession({required bool interactive}) async {
    if (!_isGoogleDriveConfigured) {
      throw StateError(
        'Google Drive backup is not configured yet. App data will still save on this phone.',
      );
    }

    GoogleSignInAccount? account;

    if (interactive) {
      account =
          await GoogleSignIn.instance.authenticate(scopeHint: _driveScopes);
    } else {
      final lightweight =
          GoogleSignIn.instance.attemptLightweightAuthentication();
      account = lightweight == null ? null : await lightweight;
    }

    if (account == null) return null;
    if (account.email.toLowerCase() != _backupEmail.toLowerCase()) {
      if (!interactive) return null;
      throw StateError(
        'Please select $_backupEmail for app backup and restore.',
      );
    }
    final savedEmail = await _savedBackupAccount();
    if (savedEmail != null &&
        savedEmail.toLowerCase() != account.email.toLowerCase()) {
      if (!interactive) return null;
    }
    final headers = interactive
        ? await _interactiveDriveAuthorizationHeaders(account)
        : await account.authorizationClient.authorizationHeaders(_driveScopes);
    if (headers == null) {
      if (!interactive) return null;
      throw StateError('Google Drive permission was not granted.');
    }

    if (interactive) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_backupAccountKey, account.email);
    }

    return _DriveSession(
      email: account.email,
      driveApi: drive.DriveApi(_GoogleAuthClient(headers)),
    );
  }

  Future<Map<String, String>?> _interactiveDriveAuthorizationHeaders(
    GoogleSignInAccount account,
  ) async {
    final authorizationClient = account.authorizationClient;
    final authorization =
        await authorizationClient.authorizationForScopes(_driveScopes) ??
            await authorizationClient.authorizeScopes(_driveScopes);

    return <String, String>{
      'Authorization': 'Bearer ${authorization.accessToken}',
      'X-Goog-AuthUser': '0',
    };
  }

  Future<String?> _savedBackupAccount() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_backupAccountKey);
  }

  bool get _isGoogleDriveConfigured =>
      !kIsWeb && _googleSignInServerClientId.isNotEmpty;

  Future<drive.File?> _findDriveBackup(drive.DriveApi driveApi) async {
    final escapedName = _driveBackupFileName.replaceAll("'", r"\'");
    final result = await driveApi.files.list(
      spaces: 'appDataFolder',
      q: "name = '$escapedName' and trashed = false",
      pageSize: 1,
      $fields: 'files(id,name,modifiedTime)',
    );
    final files = result.files ?? const <drive.File>[];
    return files.isEmpty ? null : files.first;
  }

  Future<void> _exportBillPdf(Bill bill) async {
    final bytes = await _buildBillPdf(bill);
    final fileName =
        '${bill.id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_')}.pdf';

    await Printing.sharePdf(
      bytes: bytes,
      filename: fileName,
    );
  }

  Future<void> _printBillPdf(Bill bill) async {
    const receiptFormat = PdfPageFormat(
      4 * PdfPageFormat.inch,
      5 * PdfPageFormat.inch,
      marginAll: 12,
    );
    await Printing.layoutPdf(
      format: receiptFormat,
      name: 'Bill_${bill.id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_')}',
      onLayout: (_) => _buildBillPdf(bill),
    );
  }

  Future<void> _shareBillPdfToClientWhatsApp(Bill bill) async {
    final customer = _customers.firstWhere(
      (customer) => customer.name == bill.customerName,
      orElse: () => const Customer('', '', '', ''),
    );
    final phone = _whatsAppPhone(customer.phone);

    if (phone.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Client phone number not found'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    final bytes = await _buildBillPdf(bill);
    final fileName =
        '${bill.id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_')}.pdf';

    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      await Printing.sharePdf(bytes: bytes, filename: fileName);
      return;
    }

    try {
      await _shareChannel.invokeMethod<void>('sharePdfToWhatsApp', {
        'bytes': bytes,
        'fileName': fileName,
        'phone': phone,
        'title': 'Bill ${bill.id}',
      });
    } on PlatformException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.message ?? 'Could not open WhatsApp'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  String _safeBillPdfText(String? input) {
    if (input == null || input.isEmpty) return '-';
    final sb = StringBuffer();
    for (final rune in input.runes) {
      if (rune == 0x20B9) {
        sb.write('Rs. ');
      } else if (rune == 0x2018 || rune == 0x2019) {
        sb.write("'");
      } else if (rune == 0x201C || rune == 0x201D) {
        sb.write('"');
      } else if (rune == 0x2013 || rune == 0x2014) {
        sb.write('-');
      } else if (rune <= 255) {
        sb.writeCharCode(rune);
      } else {
        sb.write(' ');
      }
    }
    final res = sb.toString().trim();
    return res.isEmpty ? '-' : res;
  }

  Future<Uint8List> _buildBillPdf(Bill bill) async {
    final date =
        '${bill.date.day.toString().padLeft(2, '0')}/${bill.date.month.toString().padLeft(2, '0')}/${bill.date.year}';
    final time =
        '${bill.date.hour.toString().padLeft(2, '0')}:${bill.date.minute.toString().padLeft(2, '0')}';
    final fallbackPrice =
        bill.services.isEmpty ? 0.0 : bill.total / bill.services.length;
    final doc = pw.Document();

    // 4 x 5 inch small receipt size (288 pt x 360 pt)
    const receiptFormat = PdfPageFormat(
      4 * PdfPageFormat.inch,
      5 * PdfPageFormat.inch,
      marginAll: 12,
    );

    pw.MemoryImage? logoImage;
    if (_logoPath.trim().isNotEmpty && !kIsWeb) {
      try {
        final file = File(_logoPath.trim());
        if (await file.exists()) {
          logoImage = pw.MemoryImage(await file.readAsBytes());
        }
      } catch (_) {}
    }

    final cleanUpi = _upiId.trim();
    final hasUpiQr = _showQrOnBill && cleanUpi.isNotEmpty;
    final upiPayeeName =
        _bankAccountHolder.trim().isNotEmpty ? _bankAccountHolder.trim() : _parlourName;
    final upiUri = hasUpiQr
        ? 'upi://pay?pa=${Uri.encodeComponent(cleanUpi)}&pn=${Uri.encodeComponent(upiPayeeName)}&am=${bill.total.toStringAsFixed(2)}&cu=INR&tn=${Uri.encodeComponent('Bill ${bill.id}')}'
        : '';

    final hasBankDetails = _showBankDetailsOnBill &&
        (_bankName.trim().isNotEmpty ||
            _bankAccountNumber.trim().isNotEmpty ||
            _bankIfsc.trim().isNotEmpty ||
            cleanUpi.isNotEmpty);

    final isModern = _billFormatStyle == 'modern';
    final isCompact = _billFormatStyle == 'compact';

    doc.addPage(
      pw.Page(
        pageFormat: receiptFormat,
        build: (context) {
          return pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.stretch,
            children: [
              // â”€â”€ Simple Clean Header â”€â”€
              if (isModern)
                pw.Row(
                  crossAxisAlignment: pw.CrossAxisAlignment.center,
                  children: [
                    if (logoImage != null) ...[
                      pw.ClipRRect(
                        horizontalRadius: 16,
                        verticalRadius: 16,
                        child: pw.Image(logoImage,
                            width: 32, height: 32, fit: pw.BoxFit.cover),
                      ),
                      pw.SizedBox(width: 8),
                    ],
                    pw.Expanded(
                      child: pw.Column(
                        crossAxisAlignment: pw.CrossAxisAlignment.start,
                        children: [
                          pw.Text(
                            _safeBillPdfText(_parlourName),
                            style: pw.TextStyle(
                              fontSize: 13,
                              fontWeight: pw.FontWeight.bold,
                            ),
                          ),
                          if (_showShopPhoneOnBill &&
                              _shopPhone.trim().isNotEmpty)
                            pw.Text(
                              'Ph: ${_safeBillPdfText(_shopPhone)}',
                              style: const pw.TextStyle(
                                  fontSize: 7.5, color: PdfColors.grey800),
                            ),
                          if (_showShopAddressOnBill &&
                              _shopAddress.trim().isNotEmpty)
                            pw.Text(
                              _safeBillPdfText(_shopAddress),
                              style: const pw.TextStyle(
                                  fontSize: 7.2, color: PdfColors.grey700),
                            ),
                        ],
                      ),
                    ),
                    pw.Text(
                      'RECEIPT',
                      style: pw.TextStyle(
                        fontSize: 8,
                        fontWeight: pw.FontWeight.bold,
                        color: PdfColors.grey700,
                      ),
                    ),
                  ],
                )
              else
                pw.Column(
                  crossAxisAlignment: isCompact
                      ? pw.CrossAxisAlignment.start
                      : pw.CrossAxisAlignment.center,
                  children: [
                    if (logoImage != null && !isCompact) ...[
                      pw.ClipRRect(
                        horizontalRadius: 15,
                        verticalRadius: 15,
                        child: pw.Image(logoImage,
                            width: 30, height: 30, fit: pw.BoxFit.cover),
                      ),
                      pw.SizedBox(height: 4),
                    ],
                    pw.Text(
                      _safeBillPdfText(_parlourName),
                      style: pw.TextStyle(
                        fontSize: isCompact ? 11.5 : 13.5,
                        fontWeight: pw.FontWeight.bold,
                      ),
                    ),
                    if (_showShopPhoneOnBill && _shopPhone.trim().isNotEmpty)
                      pw.Text(
                        'Ph: ${_safeBillPdfText(_shopPhone)}',
                        style: const pw.TextStyle(
                            fontSize: 8, color: PdfColors.grey800),
                      ),
                    if (_showShopAddressOnBill && _shopAddress.trim().isNotEmpty)
                      pw.Text(
                        _safeBillPdfText(_shopAddress),
                        textAlign:
                            isCompact ? pw.TextAlign.left : pw.TextAlign.center,
                        style: const pw.TextStyle(
                            fontSize: 7.5, color: PdfColors.grey700),
                      ),
                  ],
                ),

              pw.SizedBox(height: 6),
              pw.Divider(height: 1, thickness: 0.7, color: PdfColors.grey800),
              pw.SizedBox(height: 5),

              // â”€â”€ Simple Bill Meta Info â”€â”€
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text(
                    'Bill No: ${_safeBillPdfText(bill.id)}',
                    style: pw.TextStyle(
                        fontSize: 8.5, fontWeight: pw.FontWeight.bold),
                  ),
                  pw.Text(
                    '$date | $time',
                    style: const pw.TextStyle(
                        fontSize: 7.8, color: PdfColors.grey800),
                  ),
                ],
              ),
              pw.SizedBox(height: 2.5),
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Expanded(
                    child: pw.Text(
                      'Client: ${_safeBillPdfText(bill.customerName.isEmpty ? 'Walk-in' : bill.customerName)}',
                      style: const pw.TextStyle(fontSize: 8.5),
                    ),
                  ),
                  if (_showPaymentModeOnBill)
                    pw.Text(
                      'Mode: ${_safeBillPdfText(bill.paymentMode.label)}',
                      style: const pw.TextStyle(
                          fontSize: 8, color: PdfColors.grey800),
                    ),
                ],
              ),

              pw.SizedBox(height: 5),
              pw.Divider(height: 1, thickness: 0.5, color: PdfColors.grey400),
              pw.SizedBox(height: 4),

              // â”€â”€ Clean Services Table â”€â”€
              pw.Row(
                children: [
                  pw.Expanded(
                    child: pw.Text(
                      'SERVICE',
                      style: pw.TextStyle(
                          fontSize: 7.5,
                          fontWeight: pw.FontWeight.bold,
                          color: PdfColors.grey700),
                    ),
                  ),
                  pw.Text(
                    'AMOUNT',
                    style: pw.TextStyle(
                        fontSize: 7.5,
                        fontWeight: pw.FontWeight.bold,
                        color: PdfColors.grey700),
                  ),
                ],
              ),
              pw.SizedBox(height: 3),
              if (bill.services.isEmpty)
                pw.Text('No services',
                    style: const pw.TextStyle(fontSize: 8))
              else
                ...bill.services.take(10).map((service) {
                  final price = bill.servicePrices[service] ?? fallbackPrice;
                  return pw.Padding(
                    padding: const pw.EdgeInsets.symmetric(vertical: 2),
                    child: pw.Row(
                      children: [
                        pw.Expanded(
                          child: pw.Text(
                            _safeBillPdfText(service),
                            style: const pw.TextStyle(fontSize: 8.5),
                          ),
                        ),
                        pw.Text(
                          'Rs. ${price.toStringAsFixed(price % 1 == 0 ? 0 : 2)}',
                          style: const pw.TextStyle(fontSize: 8.5),
                        ),
                      ],
                    ),
                  );
                }),
              if (bill.services.length > 10)
                pw.Text(
                  '+ ${bill.services.length - 10} more services',
                  style: const pw.TextStyle(
                      fontSize: 7.5, color: PdfColors.grey600),
                ),

              pw.SizedBox(height: 4),
              pw.Divider(height: 1, thickness: 0.7, color: PdfColors.grey800),
              pw.SizedBox(height: 4),

              // â”€â”€ Clean Total â”€â”€
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text(
                    'TOTAL',
                    style: pw.TextStyle(
                      fontSize: 10.5,
                      fontWeight: pw.FontWeight.bold,
                    ),
                  ),
                  pw.Text(
                    'Rs. ${bill.total.toStringAsFixed(bill.total % 1 == 0 ? 0 : 2)}',
                    style: pw.TextStyle(
                      fontSize: 11,
                      fontWeight: pw.FontWeight.bold,
                    ),
                  ),
                ],
              ),
              pw.SizedBox(height: 4),
              pw.Divider(height: 1, thickness: 0.7, color: PdfColors.grey800),

              pw.Spacer(),

              // â”€â”€ Clean Bank Details + Dynamic UPI QR Code â”€â”€
              if (hasBankDetails || hasUpiQr) ...[
                pw.Row(
                  crossAxisAlignment: pw.CrossAxisAlignment.center,
                  children: [
                    if (hasBankDetails)
                      pw.Expanded(
                        child: pw.Column(
                          crossAxisAlignment: pw.CrossAxisAlignment.start,
                          children: [
                            pw.Text(
                              'PAYMENT / BANK DETAILS',
                              style: pw.TextStyle(
                                fontSize: 7,
                                fontWeight: pw.FontWeight.bold,
                                color: PdfColors.grey800,
                              ),
                            ),
                            pw.SizedBox(height: 2),
                            if (_bankName.trim().isNotEmpty)
                              pw.Text(
                                'Bank: ${_safeBillPdfText(_bankName)}',
                                style: const pw.TextStyle(fontSize: 7.2),
                              ),
                            if (_bankAccountHolder.trim().isNotEmpty)
                              pw.Text(
                                'Name: ${_safeBillPdfText(_bankAccountHolder)}',
                                style: const pw.TextStyle(fontSize: 7.2),
                              ),
                            if (_bankAccountNumber.trim().isNotEmpty)
                              pw.Text(
                                'A/c: ${_safeBillPdfText(_bankAccountNumber)}',
                                style: const pw.TextStyle(fontSize: 7.2),
                              ),
                            if (_bankIfsc.trim().isNotEmpty)
                              pw.Text(
                                'IFSC: ${_safeBillPdfText(_bankIfsc)}',
                                style: const pw.TextStyle(fontSize: 7.2),
                              ),
                            if (cleanUpi.isNotEmpty)
                              pw.Text(
                                'UPI: ${_safeBillPdfText(cleanUpi)}',
                                style: pw.TextStyle(
                                  fontSize: 7.5,
                                  fontWeight: pw.FontWeight.bold,
                                ),
                              ),
                          ],
                        ),
                      ),
                    if (hasUpiQr) ...[
                      if (hasBankDetails) pw.SizedBox(width: 8),
                      pw.Column(
                        children: [
                          pw.BarcodeWidget(
                            barcode: pw.Barcode.qrCode(),
                            data: upiUri,
                            width: 52,
                            height: 52,
                          ),
                          pw.SizedBox(height: 2),
                          pw.Text(
                            'Scan & Pay',
                            style: pw.TextStyle(
                              fontSize: 6.5,
                              fontWeight: pw.FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
                pw.SizedBox(height: 6),
              ],

              // â”€â”€ Footer â”€â”€
              pw.Center(
                child: pw.Text(
                  _invoiceFooter.trim().isEmpty
                      ? 'Thank you! Visit again.'
                      : _safeBillPdfText(_invoiceFooter),
                  textAlign: pw.TextAlign.center,
                  style: const pw.TextStyle(
                    fontSize: 8,
                    color: PdfColors.grey700,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );

    return doc.save();
  }

  pw.Widget _pdfInfoRow(String label, String value) {
    return pw.Padding(
      padding: const pw.EdgeInsets.only(bottom: 8),
      child: pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.SizedBox(
            width: 90,
            child: pw.Text(
              label,
              style: pw.TextStyle(fontWeight: pw.FontWeight.bold),
            ),
          ),
          pw.Expanded(child: pw.Text(value)),
        ],
      ),
    );
  }

  String _whatsAppPhone(String phone) {
    final digits = phone.replaceAll(RegExp(r'\D'), '');
    if (digits.length == 10) return '91$digits';
    return digits;
  }
}

class _DashboardPage extends StatefulWidget {
  const _DashboardPage({
    required this.parlourName,
    required this.shopTagline,
    required this.logoPath,
    required this.bills,
    required this.purchases,
    required this.investments,
    required this.customers,
    required this.bankAccounts,
    required this.onAddBankAccount,
    required this.onUpdateBankAccount,
    required this.onDeleteBankAccount,
    required this.onQuickAction,
    required this.onOpenTab,
    required this.onShareBackup,
    required this.onImportBackup,
  });

  final String parlourName;
  final String shopTagline;
  final String logoPath;
  final List<Bill> bills;
  final List<PurchaseItem> purchases;
  final List<InvestmentTransaction> investments;
  final List<Customer> customers;
  final List<BankAccount> bankAccounts;
  final ValueChanged<BankAccount> onAddBankAccount;
  final ValueChanged<BankAccount> onUpdateBankAccount;
  final ValueChanged<BankAccount> onDeleteBankAccount;
  final ValueChanged<String> onQuickAction;
  final ValueChanged<int> onOpenTab;
  final VoidCallback onShareBackup;
  final VoidCallback onImportBackup;

  @override
  State<_DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<_DashboardPage> {
  late DateTime _rangeStart;
  late DateTime _rangeEnd;

  @override
  void initState() {
    super.initState();
    _rangeStart = DateTime(2000, 1, 1);
    _rangeEnd = DateTime.now();
  }

  @override
  Widget build(BuildContext context) {
    final filteredBills = widget.bills
        .where((bill) =>
            !bill.isCancelled &&
            _isDateInRange(bill.date, _rangeStart, _rangeEnd))
        .toList();
    final filteredPurchases = widget.purchases
        .where((purchase) =>
            _isDateInRange(purchase.dateTime, _rangeStart, _rangeEnd))
        .toList();
    final filteredInvestments = widget.investments
        .where((inv) =>
            _isDateInRange(inv.dateTime, _rangeStart, _rangeEnd))
        .toList();
    final rangeCollection =
        filteredBills.fold<double>(0, (total, bill) => total + bill.total);
    final rangePurchases = filteredPurchases.fold<double>(
        0, (total, purchase) => total + purchase.total);
    final totalCredit = filteredInvestments
        .where((e) => e.type == InvestmentType.credit)
        .fold<double>(0, (sum, e) => sum + e.amount);
    final totalDebit = filteredInvestments
        .where((e) => e.type == InvestmentType.debit)
        .fold<double>(0, (sum, e) => sum + e.amount);
    final netInvestment = totalCredit - totalDebit;
    final totalBankBalance = widget.bankAccounts.fold<double>(
        0, (sum, acc) => sum + acc.balance);
    final totalBankCredit = widget.bankAccounts.fold<double>(
        0, (sum, acc) => sum + acc.totalCredit);
    final totalBankDebit = widget.bankAccounts.fold<double>(
        0, (sum, acc) => sum + acc.totalDebit);

    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
                child: _Header(
                    title: widget.parlourName,
                    subtitle: widget.shopTagline.trim().isEmpty
                        ? 'Beauty & Wellness Studio'
                        : widget.shopTagline.trim())),
            GestureDetector(
              onTap: () => widget.onOpenTab(7),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(26),
                child: widget.logoPath.trim().isNotEmpty && !kIsWeb
                    ? Image.file(
                        File(widget.logoPath.trim()),
                        width: 52,
                        height: 52,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => CircleAvatar(
                          radius: 26,
                          backgroundColor: Theme.of(context)
                              .colorScheme
                              .primary
                              .withValues(alpha: 0.1),
                          child: Icon(Icons.spa_rounded,
                              color: Theme.of(context).colorScheme.primary,
                              size: 28),
                        ),
                      )
                    : CircleAvatar(
                        radius: 26,
                        backgroundColor: Theme.of(context)
                            .colorScheme
                            .primary
                            .withValues(alpha: 0.1),
                        child: Icon(Icons.spa_rounded,
                            color: Theme.of(context).colorScheme.primary,
                            size: 28),
                      ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 24),
        _DashboardDateRangeFilter(
          start: _rangeStart,
          end: _rangeEnd,
          onTap: _pickDateRange,
        ),
        const SizedBox(height: 28),
        const _SectionTitle('Quick Actions'),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
                child: _ActionButton(
                    icon: Icons.person_add_rounded,
                    label: 'Client',
                    color: const Color(0xff10B981),
                    onTap: () => widget.onQuickAction('customer'))),
            const SizedBox(width: 12),
            Expanded(
                child: _ActionButton(
                    icon: Icons.receipt_long_rounded,
                    label: 'Bill',
                    color: const Color(0xff18181B),
                    onTap: () => widget.onQuickAction('bill'))),
          ],
        ),
        const SizedBox(height: 28),
        _MetricGrid(
          metrics: [
            _Metric(
              'Sales',
              money(rangeCollection),
              Icons.payments_rounded,
              const Color(0xff059669),
              onTap: () => widget.onOpenTab(6),
            ),
            _Metric(
              'Bills',
              filteredBills.length.toString(),
              Icons.receipt_long_rounded,
              const Color(0xff18181B),
              onTap: () => widget.onOpenTab(2),
            ),
            _Metric(
              'Balance',
              money(rangeCollection - rangePurchases),
              Icons.account_balance_wallet_rounded,
              (rangeCollection - rangePurchases) >= 0
                  ? const Color(0xff059669)
                  : const Color(0xffDC2626),
            ),
            _Metric(
              'Purchases',
              money(rangePurchases),
              Icons.shopping_bag_rounded,
              const Color(0xff18181B),
              onTap: () => widget.onOpenTab(4),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Material(
          color: _cardColor(context),
          borderRadius: BorderRadius.circular(20),
          child: InkWell(
            borderRadius: BorderRadius.circular(20),
            onTap: () => widget.onOpenTab(5),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xff334155).withValues(alpha: 0.12),
                    blurRadius: 16,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: const Color(0xff334155).withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: const Icon(
                      Icons.account_balance_wallet_rounded,
                      color: Color(0xff334155),
                      size: 24,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Invest Balance',
                          style: TextStyle(
                            color: _mutedTextColor(context),
                            fontWeight: FontWeight.w600,
                            fontSize: 13,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          money(netInvestment),
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w900,
                            color: netInvestment >= 0
                                ? const Color(0xff059669)
                                : const Color(0xffDC2626),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: const Color(0xff334155).withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'View',
                          style: TextStyle(
                            color: Color(0xff334155),
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        SizedBox(width: 2),
                        Icon(
                          Icons.chevron_right,
                          color: Color(0xff334155),
                          size: 16,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        _BankBalanceDashboardCard(
          bankAccounts: widget.bankAccounts,
          totalBalance: totalBankBalance,
          totalCredit: totalBankCredit,
          totalDebit: totalBankDebit,
          onTap: () => _openBankAccountsSheet(context),
        ),
        const SizedBox(height: 32),
        const _SectionTitle('Data Backup'),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: _ActionButton(
                icon: Icons.share_rounded,
                label: 'Share Backup',
                color: const Color(0xff334155),
                onTap: widget.onShareBackup,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _ActionButton(
                icon: Icons.file_download_rounded,
                label: 'Import Backup',
                color: const Color(0xff8B5CF6),
                onTap: widget.onImportBackup,
              ),
            ),
          ],
        ),
        const SizedBox(height: 24),
      ],
    );
  }

  Future<void> _pickDateRange() async {
    // Find the earliest date across all data entries
    final allDates = [
      ...widget.bills.map((b) => b.date),
      ...widget.purchases.map((p) => p.dateTime),
    ];
    final earliest = allDates.isEmpty
        ? null
        : allDates.reduce((a, b) => a.isBefore(b) ? a : b);

    FocusManager.instance.primaryFocus?.unfocus();
    final picked = await showDialog<DateTimeRange>(
      context: context,
      builder: (context) => _BookingDateRangeDialog(
        initialStart: _rangeStart,
        initialEnd: _rangeEnd,
        initialPreset: 'All Time',
        earliestDate: earliest != null
            ? DateTime(earliest.year, earliest.month, earliest.day)
            : null,
      ),
    );
    if (picked == null) return;

    setState(() {
      _rangeStart = DateTime(
        picked.start.year,
        picked.start.month,
        picked.start.day,
      );
      _rangeEnd = DateTime(picked.end.year, picked.end.month, picked.end.day);
    });
  }

  void _openBankAccountsSheet(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _BankAccountsSheet(
        bankAccounts: widget.bankAccounts,
        onAdd: widget.onAddBankAccount,
        onUpdate: widget.onUpdateBankAccount,
        onDelete: widget.onDeleteBankAccount,
      ),
    );
  }
}

class _BankBalanceDashboardCard extends StatelessWidget {
  const _BankBalanceDashboardCard({
    required this.bankAccounts,
    required this.totalBalance,
    required this.totalCredit,
    required this.totalDebit,
    required this.onTap,
  });

  final List<BankAccount> bankAccounts;
  final double totalBalance;
  final double totalCredit;
  final double totalDebit;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    const accentColor = Color(0xff4F46E5);

    return Material(
      color: _cardColor(context),
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: accentColor.withOpacity(0.18),
              width: 1.2,
            ),
            boxShadow: [
              BoxShadow(
                color: accentColor.withOpacity(0.08),
                blurRadius: 16,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: accentColor.withOpacity(0.12),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: const Icon(
                      Icons.account_balance_rounded,
                      color: accentColor,
                      size: 24,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                'Bank Balance',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: _mutedTextColor(context),
                                  fontWeight: FontWeight.w600,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                            if (bankAccounts.isNotEmpty) ...[
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: accentColor.withValues(alpha: 0.1),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  '${bankAccounts.length} A/c',
                                  style: const TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.bold,
                                    color: accentColor,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          money(totalBalance),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w900,
                            color: totalBalance >= 0
                                ? const Color(0xff059669)
                                : const Color(0xffDC2626),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: accentColor.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'View',
                          style: TextStyle(
                            color: accentColor,
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        SizedBox(width: 2),
                        Icon(
                          Icons.chevron_right,
                          color: accentColor,
                          size: 16,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              if (totalCredit > 0 || totalDebit > 0) ...[
                const SizedBox(height: 10),
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: const Color(0xff059669).withOpacity(0.08),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                            color: const Color(0xff059669).withOpacity(0.2)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.arrow_downward_rounded,
                              size: 12, color: Color(0xff059669)),
                          const SizedBox(width: 3),
                          Text(
                            'Cr: +${money(totalCredit)}',
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                              color: Color(0xff059669),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: const Color(0xffDC2626).withOpacity(0.08),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                            color: const Color(0xffDC2626).withOpacity(0.2)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.arrow_upward_rounded,
                              size: 12, color: Color(0xffDC2626)),
                          const SizedBox(width: 3),
                          Text(
                            'Dr: -${money(totalDebit)}',
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                              color: Color(0xffDC2626),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
              if (bankAccounts.isNotEmpty) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: bankAccounts.take(4).map((acc) {
                    return Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.surfaceContainerHighest
                            .withOpacity(0.5),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        '${acc.bankName}: ${money(acc.balance)}',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ] else ...[
                const SizedBox(height: 8),
                Text(
                  'Tap here to record your bank balances (SBI, BoB, Cash...)',
                  style: TextStyle(
                    fontSize: 12,
                    fontStyle: FontStyle.italic,
                    color: _mutedTextColor(context),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _BankAccountsSheet extends StatefulWidget {
  const _BankAccountsSheet({
    required this.bankAccounts,
    required this.onAdd,
    required this.onUpdate,
    required this.onDelete,
  });

  final List<BankAccount> bankAccounts;
  final ValueChanged<BankAccount> onAdd;
  final ValueChanged<BankAccount> onUpdate;
  final ValueChanged<BankAccount> onDelete;

  @override
  State<_BankAccountsSheet> createState() => _BankAccountsSheetState();
}

class _BankAccountsSheetState extends State<_BankAccountsSheet> {
  double get _totalBalance =>
      widget.bankAccounts.fold<double>(0, (sum, a) => sum + a.balance);
  double get _totalCredit =>
      widget.bankAccounts.fold<double>(0, (sum, a) => sum + a.totalCredit);
  double get _totalDebit =>
      widget.bankAccounts.fold<double>(0, (sum, a) => sum + a.totalDebit);

  Future<void> _showAddOrEditAccount([BankAccount? existing]) async {
    final result = await showDialog<BankAccount>(
      context: context,
      builder: (ctx) => _BankAccountDialog(account: existing),
    );
    if (result == null) return;

    if (existing == null) {
      widget.onAdd(result);
    } else {
      widget.onUpdate(result);
    }
    setState(() {});
  }

  Future<void> _showAddTransaction(
      BankAccount account, BankTransactionType type) async {
    final result = await showDialog<BankTransaction>(
      context: context,
      builder: (ctx) => _BankTransactionDialog(
        bankName: account.bankName,
        initialType: type,
      ),
    );
    if (result == null) return;

    final updatedTx = [result, ...account.transactions];
    final updatedAccount = account.copyWith(transactions: updatedTx);
    widget.onUpdate(updatedAccount);
    setState(() {});
  }

  void _openPassbook(BankAccount account) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _BankAccountPassbookSheet(
        account: account,
        onUpdateAccount: (updated) {
          widget.onUpdate(updated);
          setState(() {});
        },
      ),
    );
  }

  Future<void> _confirmDelete(BankAccount account) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Bank Account'),
        content: Text('Delete "${account.bankName}" (${money(account.balance)})?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirm != true) return;

    widget.onDelete(account);
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    const accentColor = Color(0xff4F46E5);

    return DraggableScrollableSheet(
      initialChildSize: 0.90,
      minChildSize: 0.5,
      maxChildSize: 0.95,
      expand: false,
      builder: (context, scrollController) {
        return Container(
          decoration: BoxDecoration(
            color: isDark ? const Color(0xff18181b) : Colors.white,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
          ),
          child: Column(
            children: [
              // â”€â”€ Handle & Title â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
              const SizedBox(height: 12),
              Center(
                child: Container(
                  width: 44,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey.withOpacity(0.3),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: accentColor.withOpacity(0.12),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Icon(
                        Icons.account_balance_rounded,
                        color: accentColor,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'Bank Accounts & Statement',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),

              // â”€â”€ Body â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
              Expanded(
                child: ListView(
                  controller: scrollController,
                  padding: const EdgeInsets.all(20),
                  children: [
                    // â”€â”€ Summary Card â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
                    Container(
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          colors: [Color(0xff4338CA), Color(0xff6366F1)],
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                        ),
                        borderRadius: BorderRadius.circular(22),
                        boxShadow: [
                          BoxShadow(
                            color: const Color(0xff4338CA).withOpacity(0.25),
                            blurRadius: 18,
                            offset: const Offset(0, 8),
                          ),
                        ],
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                'TOTAL BANK BALANCE',
                                style: TextStyle(
                                  color: Colors.white.withOpacity(0.8),
                                  fontWeight: FontWeight.w700,
                                  fontSize: 11,
                                  letterSpacing: 1.1,
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 3),
                                decoration: BoxDecoration(
                                  color: Colors.white.withOpacity(0.2),
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Text(
                                  '${widget.bankAccounts.length} Account${widget.bankAccounts.length == 1 ? '' : 's'}',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Text(
                            money(_totalBalance),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 28,
                              fontWeight: FontWeight.w900,
                              letterSpacing: 0.5,
                            ),
                          ),
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              Expanded(
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 10, vertical: 6),
                                  decoration: BoxDecoration(
                                    color: Colors.white.withOpacity(0.15),
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'Total Credit (àªœàª®àª¾)',
                                        style: TextStyle(
                                          color: Colors.white.withOpacity(0.8),
                                          fontSize: 10,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        '+ ${money(_totalCredit)}',
                                        style: const TextStyle(
                                          color: Color(0xffA7F3D0),
                                          fontSize: 14,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 10, vertical: 6),
                                  decoration: BoxDecoration(
                                    color: Colors.white.withOpacity(0.15),
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'Total Debit (àª‰àªªàª¾àª¡)',
                                        style: TextStyle(
                                          color: Colors.white.withOpacity(0.8),
                                          fontSize: 10,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        '- ${money(_totalDebit)}',
                                        style: const TextStyle(
                                          color: Color(0xffFECDD3),
                                          fontSize: 14,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 24),

                    // â”€â”€ Accounts Header & Add Button â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'My Bank Accounts',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w800,
                            fontSize: 15,
                          ),
                        ),
                        FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: accentColor,
                            padding: const EdgeInsets.symmetric(
                                horizontal: 14, vertical: 8),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          icon: const Icon(Icons.add_rounded, size: 18),
                          label: const Text(
                            'Add Account',
                            style: TextStyle(
                                fontSize: 13, fontWeight: FontWeight.bold),
                          ),
                          onPressed: () => _showAddOrEditAccount(),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),

                    // â”€â”€ Accounts List â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
                    if (widget.bankAccounts.isEmpty) ...[
                      const SizedBox(height: 40),
                      Center(
                        child: Column(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(20),
                              decoration: BoxDecoration(
                                color: accentColor.withOpacity(0.08),
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(
                                Icons.account_balance_outlined,
                                size: 48,
                                color: accentColor,
                              ),
                            ),
                            const SizedBox(height: 16),
                            const Text(
                              'No Bank Accounts Added',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Padding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 32),
                              child: Text(
                                'Tap "+ Add Account" to write down how much money you have in SBI, BoB, HDFC, Cash, etc. and manage Credits/Debits.',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 13,
                                  color: _mutedTextColor(context),
                                ),
                              ),
                            ),
                            const SizedBox(height: 20),
                            OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: accentColor,
                                side: const BorderSide(color: accentColor),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                              ),
                              icon: const Icon(Icons.add_rounded),
                              label: const Text('Add First Account'),
                              onPressed: () => _showAddOrEditAccount(),
                            ),
                          ],
                        ),
                      ),
                    ] else ...[
                      ...widget.bankAccounts.map((account) {
                        final initials = account.bankName.trim().isNotEmpty
                            ? account.bankName
                                .trim()
                                .split(' ')
                                .map((e) => e[0])
                                .take(2)
                                .join()
                                .toUpperCase()
                            : 'B';

                        return Container(
                          margin: const EdgeInsets.only(bottom: 14),
                          decoration: BoxDecoration(
                            color: _cardColor(context),
                            borderRadius: BorderRadius.circular(18),
                            border: Border.all(
                              color: theme.dividerColor.withOpacity(0.12),
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: _softShadowColor(context),
                                blurRadius: 10,
                                offset: const Offset(0, 4),
                              ),
                            ],
                          ),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(18),
                            onTap: () => _openPassbook(account),
                            child: Padding(
                              padding: const EdgeInsets.all(16),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  // Top row: Avatar + Name + Actions
                                  Row(
                                    children: [
                                      CircleAvatar(
                                        radius: 20,
                                        backgroundColor:
                                            accentColor.withOpacity(0.12),
                                        child: Text(
                                          initials,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w900,
                                            color: accentColor,
                                            fontSize: 12,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              account.bankName,
                                              style: const TextStyle(
                                                fontWeight: FontWeight.bold,
                                                fontSize: 15,
                                              ),
                                            ),
                                            if (account.accountNumber
                                                    .isNotEmpty ||
                                                account.note.isNotEmpty) ...[
                                              const SizedBox(height: 2),
                                              Text(
                                                [
                                                  if (account.accountNumber
                                                      .isNotEmpty)
                                                    'A/c: ${account.accountNumber}',
                                                  if (account.note.isNotEmpty)
                                                    account.note,
                                                ].join(' \u2022 '),
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  color:
                                                      _mutedTextColor(context),
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                      ),
                                      InkWell(
                                        onTap: () =>
                                            _showAddOrEditAccount(account),
                                        borderRadius: BorderRadius.circular(6),
                                        child: Padding(
                                          padding: const EdgeInsets.all(4),
                                          child: Icon(
                                            Icons.edit_outlined,
                                            size: 18,
                                            color: _mutedTextColor(context),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 4),
                                      InkWell(
                                        onTap: () => _confirmDelete(account),
                                        borderRadius: BorderRadius.circular(6),
                                        child: const Padding(
                                          padding: EdgeInsets.all(4),
                                          child: Icon(
                                            Icons.delete_outline_rounded,
                                            size: 18,
                                            color: Colors.red,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 12),
                                  // Middle row: Balance and Cr/Dr Breakdown
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 12, vertical: 10),
                                    decoration: BoxDecoration(
                                      color: theme.colorScheme.surfaceContainerHighest
                                          .withOpacity(0.35),
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    child: Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.spaceBetween,
                                      children: [
                                        Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              'Current Balance',
                                              style: TextStyle(
                                                fontSize: 11,
                                                color:
                                                    _mutedTextColor(context),
                                              ),
                                            ),
                                            const SizedBox(height: 2),
                                            Text(
                                              money(account.balance),
                                              style: TextStyle(
                                                fontWeight: FontWeight.w900,
                                                fontSize: 17,
                                                color: account.balance >= 0
                                                    ? const Color(0xff059669)
                                                    : const Color(0xffDC2626),
                                              ),
                                            ),
                                          ],
                                        ),
                                        Row(
                                          children: [
                                            Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.end,
                                              children: [
                                                Text(
                                                  'Cr: +${money(account.totalCredit)}',
                                                  style: const TextStyle(
                                                    fontSize: 12,
                                                    fontWeight:
                                                        FontWeight.bold,
                                                    color: Color(0xff059669),
                                                  ),
                                                ),
                                                const SizedBox(height: 2),
                                                Text(
                                                  'Dr: -${money(account.totalDebit)}',
                                                  style: const TextStyle(
                                                    fontSize: 12,
                                                    fontWeight:
                                                        FontWeight.bold,
                                                    color: Color(0xffDC2626),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  // Action Buttons: + Credit, - Debit, View Passbook
                                  Row(
                                    children: [
                                      Expanded(
                                        child: OutlinedButton.icon(
                                          style: OutlinedButton.styleFrom(
                                            foregroundColor:
                                                const Color(0xff059669),
                                            side: const BorderSide(
                                                color: Color(0xff059669)),
                                            padding: const EdgeInsets.symmetric(
                                                vertical: 8),
                                            shape: RoundedRectangleBorder(
                                              borderRadius:
                                                  BorderRadius.circular(10),
                                            ),
                                          ),
                                          icon: const Icon(
                                              Icons.add_circle_outline_rounded,
                                              size: 16),
                                          label: const Text(
                                            '+ Credit (àªœàª®àª¾)',
                                            style: TextStyle(
                                                fontSize: 12,
                                                fontWeight: FontWeight.bold),
                                          ),
                                          onPressed: () => _showAddTransaction(
                                              account,
                                              BankTransactionType.credit),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: OutlinedButton.icon(
                                          style: OutlinedButton.styleFrom(
                                            foregroundColor:
                                                const Color(0xffDC2626),
                                            side: const BorderSide(
                                                color: Color(0xffDC2626)),
                                            padding: const EdgeInsets.symmetric(
                                                vertical: 8),
                                            shape: RoundedRectangleBorder(
                                              borderRadius:
                                                  BorderRadius.circular(10),
                                            ),
                                          ),
                                          icon: const Icon(
                                              Icons.remove_circle_outline_rounded,
                                              size: 16),
                                          label: const Text(
                                            '- Debit (àª‰àªªàª¾àª¡)',
                                            style: TextStyle(
                                                fontSize: 12,
                                                fontWeight: FontWeight.bold),
                                          ),
                                          onPressed: () => _showAddTransaction(
                                              account,
                                              BankTransactionType.debit),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      IconButton.filledTonal(
                                        tooltip: 'View Passbook / Statement',
                                        icon: const Icon(
                                            Icons.receipt_long_rounded,
                                            size: 18),
                                        onPressed: () =>
                                            _openPassbook(account),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      }),
                    ],
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _BankAccountPassbookSheet extends StatefulWidget {
  const _BankAccountPassbookSheet({
    required this.account,
    required this.onUpdateAccount,
  });

  final BankAccount account;
  final ValueChanged<BankAccount> onUpdateAccount;

  @override
  State<_BankAccountPassbookSheet> createState() =>
      _BankAccountPassbookSheetState();
}

class _BankAccountPassbookSheetState extends State<_BankAccountPassbookSheet> {
  late BankAccount _account;

  @override
  void initState() {
    super.initState();
    _account = widget.account;
  }

  Future<void> _addTransaction(BankTransactionType type) async {
    final result = await showDialog<BankTransaction>(
      context: context,
      builder: (ctx) => _BankTransactionDialog(
        bankName: _account.bankName,
        initialType: type,
      ),
    );
    if (result == null) return;

    final updatedTx = [result, ..._account.transactions];
    final updated = _account.copyWith(transactions: updatedTx);
    setState(() => _account = updated);
    widget.onUpdateAccount(updated);
  }

  Future<void> _deleteTransaction(BankTransaction tx) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Entry'),
        content: Text(
            'Delete "${tx.title}" (${tx.type == BankTransactionType.credit ? '+' : '-'}${money(tx.amount)})?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirm != true) return;

    final updatedTx = _account.transactions.where((t) => t.id != tx.id).toList();
    final updated = _account.copyWith(transactions: updatedTx);
    setState(() => _account = updated);
    widget.onUpdateAccount(updated);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    const accentColor = Color(0xff4F46E5);

    final sortedTransactions = List<BankTransaction>.from(_account.transactions)
      ..sort((a, b) => b.dateTime.compareTo(a.dateTime));

    return DraggableScrollableSheet(
      initialChildSize: 0.90,
      minChildSize: 0.5,
      maxChildSize: 0.95,
      expand: false,
      builder: (context, scrollController) {
        return Container(
          decoration: BoxDecoration(
            color: isDark ? const Color(0xff18181b) : Colors.white,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
          ),
          child: Column(
            children: [
              // Handle
              const SizedBox(height: 12),
              Center(
                child: Container(
                  width: 44,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey.withOpacity(0.3),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: accentColor.withOpacity(0.12),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Icon(
                        Icons.account_balance_rounded,
                        color: accentColor,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${_account.bankName} Passbook',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          if (_account.accountNumber.isNotEmpty)
                            Text(
                              'A/c: ${_account.accountNumber}',
                              style: TextStyle(
                                fontSize: 12,
                                color: _mutedTextColor(context),
                              ),
                            ),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),

              Expanded(
                child: ListView(
                  controller: scrollController,
                  padding: const EdgeInsets.all(20),
                  children: [
                    // Balance Header Banner
                    Container(
                      padding: const EdgeInsets.all(18),
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          colors: [Color(0xff4338CA), Color(0xff6366F1)],
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                        ),
                        borderRadius: BorderRadius.circular(20),
                        boxShadow: [
                          BoxShadow(
                            color: const Color(0xff4338CA).withOpacity(0.25),
                            blurRadius: 16,
                            offset: const Offset(0, 6),
                          ),
                        ],
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'CURRENT BALANCE',
                            style: TextStyle(
                              color: Colors.white.withOpacity(0.8),
                              fontWeight: FontWeight.w700,
                              fontSize: 11,
                              letterSpacing: 1.1,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            money(_account.balance),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 26,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                          const SizedBox(height: 14),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text('Opening',
                                      style: TextStyle(
                                          color: Colors.white.withOpacity(0.75),
                                          fontSize: 10)),
                                  const SizedBox(height: 2),
                                  Text(money(_account.openingBalance),
                                      style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 13,
                                          fontWeight: FontWeight.bold)),
                                ],
                              ),
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.center,
                                children: [
                                  Text('Credit (àªœàª®àª¾)',
                                      style: TextStyle(
                                          color: Colors.white.withOpacity(0.75),
                                          fontSize: 10)),
                                  const SizedBox(height: 2),
                                  Text('+ ${money(_account.totalCredit)}',
                                      style: const TextStyle(
                                          color: Color(0xffA7F3D0),
                                          fontSize: 13,
                                          fontWeight: FontWeight.bold)),
                                ],
                              ),
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  Text('Debit (àª‰àªªàª¾àª¡)',
                                      style: TextStyle(
                                          color: Colors.white.withOpacity(0.75),
                                          fontSize: 10)),
                                  const SizedBox(height: 2),
                                  Text('- ${money(_account.totalDebit)}',
                                      style: const TextStyle(
                                          color: Color(0xffFECDD3),
                                          fontSize: 13,
                                          fontWeight: FontWeight.bold)),
                                ],
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),

                    // 2 Big Buttons: + Add Credit & - Add Debit
                    Row(
                      children: [
                        Expanded(
                          child: FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: const Color(0xff059669),
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                            icon: const Icon(Icons.add_rounded, size: 20),
                            label: const Text(
                              '+ Add Credit (àªœàª®àª¾)',
                              style: TextStyle(
                                  fontWeight: FontWeight.bold, fontSize: 13),
                            ),
                            onPressed: () =>
                                _addTransaction(BankTransactionType.credit),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: const Color(0xffDC2626),
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                            icon: const Icon(Icons.remove_rounded, size: 20),
                            label: const Text(
                              '- Add Debit (àª‰àªªàª¾àª¡)',
                              style: TextStyle(
                                  fontWeight: FontWeight.bold, fontSize: 13),
                            ),
                            onPressed: () =>
                                _addTransaction(BankTransactionType.debit),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 22),

                    // Section Title
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Transaction History',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w800,
                            fontSize: 15,
                          ),
                        ),
                        Text(
                          '${sortedTransactions.length} transaction${sortedTransactions.length == 1 ? '' : 's'}',
                          style: TextStyle(
                            fontSize: 12,
                            color: _mutedTextColor(context),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),

                    // Transaction List
                    if (sortedTransactions.isEmpty) ...[
                      const SizedBox(height: 30),
                      Center(
                        child: Column(
                          children: [
                            Icon(Icons.history_rounded,
                                size: 48, color: Colors.grey.shade400),
                            const SizedBox(height: 12),
                            const Text(
                              'No Transactions Yet',
                              style: TextStyle(
                                  fontWeight: FontWeight.bold, fontSize: 15),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Use "+ Add Credit" or "- Add Debit" above to record money in or out.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                  fontSize: 12,
                                  color: _mutedTextColor(context)),
                            ),
                          ],
                        ),
                      ),
                    ] else ...[
                      ...sortedTransactions.map((tx) {
                        final isCredit =
                            tx.type == BankTransactionType.credit;
                        final color = isCredit
                            ? const Color(0xff059669)
                            : const Color(0xffDC2626);
                        final dateStr =
                            '${tx.dateTime.day.toString().padLeft(2, '0')}/${tx.dateTime.month.toString().padLeft(2, '0')}/${tx.dateTime.year}';
                        final timeStr =
                            TimeOfDay.fromDateTime(tx.dateTime).format(context);

                        return Container(
                          margin: const EdgeInsets.only(bottom: 10),
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: _cardColor(context),
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(
                              color: theme.dividerColor.withOpacity(0.12),
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: _softShadowColor(context),
                                blurRadius: 8,
                                offset: const Offset(0, 3),
                              ),
                            ],
                          ),
                          child: Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.all(10),
                                decoration: BoxDecoration(
                                  color: color.withOpacity(0.1),
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Icon(
                                  isCredit
                                      ? Icons.arrow_downward_rounded
                                      : Icons.arrow_upward_rounded,
                                  color: color,
                                  size: 20,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      tx.title,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 14,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      '$dateStr \u2022 $timeStr',
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: _mutedTextColor(context),
                                      ),
                                    ),
                                    if (tx.note.trim().isNotEmpty) ...[
                                      const SizedBox(height: 2),
                                      Text(
                                        'Note: ${tx.note.trim()}',
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontStyle: FontStyle.italic,
                                          color: _mutedTextColor(context),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  Text(
                                    '${isCredit ? '+' : '-'}${money(tx.amount)}',
                                    style: TextStyle(
                                      fontWeight: FontWeight.w900,
                                      fontSize: 15,
                                      color: color,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  InkWell(
                                    onTap: () => _deleteTransaction(tx),
                                    borderRadius: BorderRadius.circular(6),
                                    child: const Padding(
                                      padding: EdgeInsets.all(2),
                                      child: Icon(
                                        Icons.delete_outline_rounded,
                                        size: 16,
                                        color: Colors.red,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        );
                      }),
                    ],
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _BankTransactionDialog extends StatefulWidget {
  const _BankTransactionDialog({
    required this.bankName,
    this.initialType = BankTransactionType.credit,
  });

  final String bankName;
  final BankTransactionType initialType;

  @override
  State<_BankTransactionDialog> createState() => _BankTransactionDialogState();
}

class _BankTransactionDialogState extends State<_BankTransactionDialog> {
  final _formKey = GlobalKey<FormState>();
  late BankTransactionType _type;
  final _amountController = TextEditingController();
  final _titleController = TextEditingController();
  final _noteController = TextEditingController();
  DateTime _dateTime = DateTime.now();

  static const _creditChips = [
    'Cash Deposit',
    'UPI / Online Received',
    'Bill Payment',
    'Personal Fund',
    'Other Credit',
  ];

  static const _debitChips = [
    'Cash Withdrawal',
    'UPI / Online Paid',
    'Product / Material',
    'Shop Expense',
    'Personal Use',
    'Other Debit',
  ];

  @override
  void initState() {
    super.initState();
    _type = widget.initialType;
    _titleController.text =
        _type == BankTransactionType.credit ? 'Cash Deposit' : 'Cash Withdrawal';
  }

  @override
  void dispose() {
    _amountController.dispose();
    _titleController.dispose();
    _noteController.dispose();
    super.dispose();
  }

  void _submit() {
    if (!_formKey.currentState!.validate()) return;

    final amount = double.tryParse(_amountController.text.trim()) ?? 0.0;
    final title = _titleController.text.trim();
    final note = _noteController.text.trim();

    final tx = BankTransaction(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      type: _type,
      amount: amount,
      title: title,
      note: note,
      dateTime: _dateTime,
    );

    Navigator.pop(context, tx);
  }

  @override
  Widget build(BuildContext context) {
    final isCredit = _type == BankTransactionType.credit;
    final activeColor =
        isCredit ? const Color(0xff059669) : const Color(0xffDC2626);

    final chips = isCredit ? _creditChips : _debitChips;

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: activeColor.withOpacity(0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              isCredit
                  ? Icons.arrow_downward_rounded
                  : Icons.arrow_upward_rounded,
              color: activeColor,
              size: 20,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  isCredit ? 'Add Credit (àªœàª®àª¾)' : 'Add Debit (àª‰àªªàª¾àª¡)',
                  style: const TextStyle(
                      fontWeight: FontWeight.bold, fontSize: 16),
                ),
                Text(
                  widget.bankName,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.normal,
                    color: _mutedTextColor(context),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      content: SingleChildScrollView(
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Segmented type toggle
              Row(
                children: [
                  Expanded(
                    child: InkWell(
                      onTap: () {
                        setState(() {
                          _type = BankTransactionType.credit;
                          if (_titleController.text.isEmpty ||
                              _debitChips.contains(_titleController.text)) {
                            _titleController.text = 'Cash Deposit';
                          }
                        });
                      },
                      borderRadius: BorderRadius.circular(10),
                      child: Container(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        decoration: BoxDecoration(
                          color: isCredit
                              ? const Color(0xff059669)
                              : const Color(0xff059669).withOpacity(0.08),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          '+ Credit (àªœàª®àª¾)',
                          style: TextStyle(
                            color: isCredit
                                ? Colors.white
                                : const Color(0xff059669),
                            fontWeight: FontWeight.bold,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: InkWell(
                      onTap: () {
                        setState(() {
                          _type = BankTransactionType.debit;
                          if (_titleController.text.isEmpty ||
                              _creditChips.contains(_titleController.text)) {
                            _titleController.text = 'Cash Withdrawal';
                          }
                        });
                      },
                      borderRadius: BorderRadius.circular(10),
                      child: Container(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        decoration: BoxDecoration(
                          color: !isCredit
                              ? const Color(0xffDC2626)
                              : const Color(0xffDC2626).withOpacity(0.08),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          '- Debit (àª‰àªªàª¾àª¡)',
                          style: TextStyle(
                            color: !isCredit
                                ? Colors.white
                                : const Color(0xffDC2626),
                            fontWeight: FontWeight.bold,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              // Amount field
              TextFormField(
                controller: _amountController,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                autofocus: true,
                style: const TextStyle(
                    fontSize: 20, fontWeight: FontWeight.bold),
                decoration: InputDecoration(
                  labelText: 'Amount (Rs.) *',
                  hintText: '0.00',
                  prefixIcon: Icon(Icons.currency_rupee_rounded,
                      color: activeColor),
                ),
                validator: (val) {
                  if (val == null || val.trim().isEmpty) {
                    return 'Please enter amount';
                  }
                  final parsed = double.tryParse(val.trim());
                  if (parsed == null || parsed <= 0) {
                    return 'Please enter valid positive amount';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 14),

              // Quick Chips
              Text(
                'Quick Reason:',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: _mutedTextColor(context),
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: chips.map((c) {
                  final isSel = _titleController.text == c;
                  return InkWell(
                    onTap: () => setState(() => _titleController.text = c),
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: isSel ? activeColor : activeColor.withOpacity(0.08),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        c,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: isSel ? Colors.white : activeColor,
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
              const SizedBox(height: 14),

              // Title / Description
              TextFormField(
                controller: _titleController,
                decoration: const InputDecoration(
                  labelText: 'Reason / Title *',
                  hintText: 'e.g. Cash Deposit, UPI Paid',
                  prefixIcon: Icon(Icons.label_outline_rounded),
                ),
                validator: (val) {
                  if (val == null || val.trim().isEmpty) {
                    return 'Please enter title/reason';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 14),

              // Note (Optional)
              TextFormField(
                controller: _noteController,
                decoration: const InputDecoration(
                  labelText: 'Note (Optional)',
                  hintText: 'Additional details or memo',
                  prefixIcon: Icon(Icons.notes_rounded),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: activeColor),
          onPressed: _submit,
          child: const Text('Save Entry'),
        ),
      ],
    );
  }
}

class _BankAccountDialog extends StatefulWidget {
  const _BankAccountDialog({this.account});

  final BankAccount? account;

  @override
  State<_BankAccountDialog> createState() => _BankAccountDialogState();
}

class _BankAccountDialogState extends State<_BankAccountDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController;
  late final TextEditingController _balanceController;
  late final TextEditingController _acctNoController;
  late final TextEditingController _noteController;

  static const _quickBanks = [
    'State Bank of India (SBI)',
    'Bank of Baroda (BoB)',
    'HDFC Bank',
    'ICICI Bank',
    'Axis Bank',
    'Kotak Bank',
    'Cash in Hand',
  ];

  @override
  void initState() {
    super.initState();
    final acc = widget.account;
    _nameController = TextEditingController(text: acc?.bankName ?? '');
    _balanceController = TextEditingController(
      text: acc != null
          ? acc.openingBalance.toStringAsFixed(acc.openingBalance % 1 == 0 ? 0 : 2)
          : '',
    );
    _acctNoController = TextEditingController(text: acc?.accountNumber ?? '');
    _noteController = TextEditingController(text: acc?.note ?? '');
  }

  @override
  void dispose() {
    _nameController.dispose();
    _balanceController.dispose();
    _acctNoController.dispose();
    _noteController.dispose();
    super.dispose();
  }

  void _submit() {
    if (!_formKey.currentState!.validate()) return;

    final name = _nameController.text.trim();
    final openingBalance = double.tryParse(_balanceController.text.trim()) ?? 0.0;
    final acctNo = _acctNoController.text.trim();
    final note = _noteController.text.trim();

    final result = BankAccount(
      id: widget.account?.id ?? DateTime.now().millisecondsSinceEpoch.toString(),
      bankName: name,
      openingBalance: openingBalance,
      accountNumber: acctNo,
      note: note,
      updatedAt: DateTime.now(),
      transactions: widget.account?.transactions ?? const [],
    );

    Navigator.pop(context, result);
  }

  @override
  Widget build(BuildContext context) {
    final isEditing = widget.account != null;
    const accentColor = Color(0xff4F46E5);

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: accentColor.withOpacity(0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Icon(Icons.account_balance_rounded,
                color: accentColor, size: 20),
          ),
          const SizedBox(width: 10),
          Text(
            isEditing ? 'Edit Bank Account' : 'Add Bank Account',
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 17),
          ),
        ],
      ),
      content: SingleChildScrollView(
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Quick suggestions
              Text(
                'Quick Select Bank:',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: _mutedTextColor(context),
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: _quickBanks.map((b) {
                  final isSelected = _nameController.text == b;
                  return InkWell(
                    onTap: () {
                      setState(() {
                        _nameController.text = b;
                      });
                    },
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: isSelected
                            ? accentColor
                            : accentColor.withOpacity(0.08),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        b,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: isSelected ? Colors.white : accentColor,
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
              const SizedBox(height: 16),

              TextFormField(
                controller: _nameController,
                decoration: const InputDecoration(
                  labelText: 'Bank / Account Name *',
                  hintText: 'e.g. SBI, Bank of Baroda, Cash',
                  prefixIcon: Icon(Icons.account_balance_outlined),
                ),
                validator: (val) {
                  if (val == null || val.trim().isEmpty) {
                    return 'Please enter bank name';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 14),

              TextFormField(
                controller: _balanceController,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(
                  labelText: 'Opening / Old Balance (Rs.) *',
                  hintText: 'e.g. 50000',
                  prefixIcon: Icon(Icons.currency_rupee_rounded),
                ),
                validator: (val) {
                  if (val == null || val.trim().isEmpty) {
                    return 'Please enter opening balance';
                  }
                  if (double.tryParse(val.trim()) == null) {
                    return 'Please enter a valid number';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 14),

              TextFormField(
                controller: _acctNoController,
                decoration: const InputDecoration(
                  labelText: 'Account Number (Optional)',
                  hintText: 'e.g. Last 4 digits or full A/c no',
                  prefixIcon: Icon(Icons.pin_outlined),
                ),
              ),
              const SizedBox(height: 14),

              TextFormField(
                controller: _noteController,
                decoration: const InputDecoration(
                  labelText: 'Note (Optional)',
                  hintText: 'e.g. Savings A/c, Mummy A/c',
                  prefixIcon: Icon(Icons.notes_rounded),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: accentColor),
          onPressed: _submit,
          child: const Text('Save'),
        ),
      ],
    );
  }
}



class _CustomersPage extends StatefulWidget {
  const _CustomersPage({
    required this.customers,
    required this.bills,
    required this.onAddCustomer,
    required this.onImportCustomers,
    required this.onImportPhoneContacts,
    required this.onEditCustomer,
    required this.onDeleteCustomer,
    required this.onDeleteAllCustomers,
    required this.onDeleteMultiple,
    required this.onUpdateCustomer,
    this.onAddBill,
    this.isStaffMode = false,
  });

  final List<Customer> customers;
  final List<Bill> bills;
  final VoidCallback onAddCustomer;
  final Future<void> Function() onImportCustomers;
  final Future<void> Function() onImportPhoneContacts;
  final ValueChanged<Customer> onEditCustomer;
  final ValueChanged<Customer> onDeleteCustomer;
  final VoidCallback onDeleteAllCustomers;
  final void Function(List<Customer> customers) onDeleteMultiple;
  final Future<void> Function(Customer customer, Customer updatedCustomer)
      onUpdateCustomer;
  final void Function(Customer customer)? onAddBill;
  final bool isStaffMode;

  @override
  State<_CustomersPage> createState() => _CustomersPageState();
}

class _CustomersPageState extends State<_CustomersPage> {
  String _query = '';
  bool _isImporting = false;
  bool _isImportingPhoneContacts = false;

  // â”€â”€ Multi-select state â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
  final Set<String> _selectedIds = {};
  bool get _isSelecting => _selectedIds.isNotEmpty;

  void _toggleSelect(String id) {
    setState(() {
      if (_selectedIds.contains(id)) {
        _selectedIds.remove(id);
      } else {
        _selectedIds.add(id);
      }
    });
  }

  void _selectAll(List<Customer> filtered) {
    setState(() {
      _selectedIds.addAll(filtered.map((c) => c.id));
    });
  }

  void _clearSelection() {
    setState(() => _selectedIds.clear());
  }

  Future<void> _deleteSelected() async {
    final count = _selectedIds.length;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.warning_amber_rounded,
            color: Colors.red, size: 40),
        title: Text('Delete $count client${count == 1 ? '' : 's'}?'),
        content: Text(
          'This will permanently delete $count selected client${count == 1 ? '' : 's'}. '
          'This action cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    final toDelete =
        widget.customers.where((c) => _selectedIds.contains(c.id)).toList();
    _clearSelection();
    widget.onDeleteMultiple(toDelete);
  }

  @override
  Widget build(BuildContext context) {
    final filtered = widget.customers.where((customer) {
      final text = '${customer.name} ${customer.phone}'.toLowerCase();
      return text.contains(_query.toLowerCase());
    }).toList()
      ..sort((a, b) {
        // IDs are millisecond timestamps â€” higher = newer, show first
        final aTs = int.tryParse(a.id) ?? 0;
        final bTs = int.tryParse(b.id) ?? 0;
        return bTs.compareTo(aTs);
      });

    final primary = Theme.of(context).colorScheme.primary;

    return Stack(
      children: [
        ListView(
          padding: EdgeInsets.only(
            left: 16, right: 16, top: 16,
            // Extra bottom padding when action bar is visible
            bottom: _isSelecting ? 88 : 16,
          ),
          children: [
            // â”€â”€ Header â€” swaps to selection count when selecting â”€â”€â”€â”€â”€â”€â”€â”€
            if (_isSelecting)
              Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: Row(
                  children: [
                    IconButton(
                      icon: const Icon(Icons.close),
                      tooltip: 'Cancel selection',
                      onPressed: _clearSelection,
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        '${_selectedIds.length} selected',
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: () => _selectAll(filtered),
                      child: const Text('Select All'),
                    ),
                  ],
                ),
              )
            else ...[
              _Header(
                  title: 'Clients',
                  subtitle: 'Search customers, notes, and pending dues.'),
              const SizedBox(height: 16),
              // â”€â”€ Search + overflow menu row â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      decoration: const InputDecoration(
                          prefixIcon: Icon(Icons.search),
                          hintText: 'Search name or phone'),
                      onChanged: (value) => setState(() => _query = value),
                    ),
                  ),
                  if (!widget.isStaffMode)
                    PopupMenuButton<String>(
                      tooltip: 'More options',
                      onSelected: (value) {
                        if (value == 'delete_all') _deleteAllCustomers();
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(
                          value: 'delete_all',
                          child: Row(
                            children: [
                              Icon(Icons.delete_sweep_outlined,
                                  color: Colors.red),
                              SizedBox(width: 12),
                              Text('Delete All Clients',
                                  style: TextStyle(color: Colors.red)),
                            ],
                          ),
                        ),
                      ],
                    ),
                ],
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  FilledButton.icon(
                    onPressed: widget.onAddCustomer,
                    icon: const Icon(Icons.person_add_alt),
                    label: const Text('Add Customer'),
                  ),
                  if (!widget.isStaffMode) ...[
                    OutlinedButton.icon(
                      onPressed: _isImporting ? null : _importCustomers,
                      icon: _isImporting
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.upload_file_outlined),
                      label: const Text('Upload Excel'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _isImportingPhoneContacts
                          ? null
                          : _importPhoneContacts,
                      icon: _isImportingPhoneContacts
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.contact_phone_outlined),
                      label: const Text('Phone Contacts'),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 16),
            ],

            // â”€â”€ Customer tiles â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
            ...filtered.map((customer) {
              final isSelected = _selectedIds.contains(customer.id);
              return GestureDetector(
                onLongPress: widget.isStaffMode
                    ? null
                    : () => _toggleSelect(customer.id),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(
                    color: isSelected
                        ? primary.withValues(alpha: 0.1)
                        : _cardColor(context),
                    borderRadius: BorderRadius.circular(20),
                    border: isSelected
                        ? Border.all(color: primary, width: 2)
                        : null,
                    boxShadow: [
                      BoxShadow(
                        color: _softShadowColor(context),
                        blurRadius: 10,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: ListTile(
                    onTap: _isSelecting
                        ? () => _toggleSelect(customer.id)
                        : () => Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => _CustomerDetailsPage(
                                  customer: customer,
                                  bills: widget.bills,
                                  onUpdated: (updated) async => widget
                                      .onUpdateCustomer(customer, updated),
                                  onAddBill: widget.onAddBill != null
                                      ? () => widget.onAddBill!(customer)
                                      : null,
                                  isStaffMode: widget.isStaffMode,
                                ),
                              ),
                            ),
                    onLongPress: widget.isStaffMode
                        ? null
                        : () => _toggleSelect(customer.id),
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
                    leading: isSelected
                        ? CircleAvatar(
                            radius: 24,
                            backgroundColor: primary,
                            child: const Icon(Icons.check,
                                color: Colors.white, size: 20),
                          )
                        : CircleAvatar(
                            radius: 24,
                            backgroundColor: primary.withValues(alpha: 0.1),
                            child: Text(
                              customer.name.isEmpty
                                  ? '?'
                                  : customer.name[0].toUpperCase(),
                              style: TextStyle(
                                  fontWeight: FontWeight.bold, color: primary),
                            ),
                          ),
                    title: Text(customer.name,
                        style: const TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 16)),
                    subtitle: Text(
                      '${[customer.phone, customer.note].where((s) => s.trim().isNotEmpty).join(' \u2022 ')}${customer.referredBy.isNotEmpty ? '\nReferred by: ${customer.referredBy}' : ''}',
                      style: TextStyle(
                          height: 1.4, color: _mutedTextColor(context)),
                    ),
                    trailing: _isSelecting
                        ? null
                        : Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (!widget.isStaffMode) ...[
                                IconButton(
                                  tooltip: 'Edit client',
                                  icon: const Icon(Icons.edit_outlined),
                                  onPressed: () =>
                                      widget.onEditCustomer(customer),
                                ),
                                IconButton(
                                  tooltip: 'Delete client',
                                  icon: const Icon(Icons.delete_outline),
                                  color: Colors.red,
                                  onPressed: () =>
                                      widget.onDeleteCustomer(customer),
                                ),
                              ],
                              IconButton(
                                icon: Container(
                                  padding: const EdgeInsets.all(8),
                                  decoration: BoxDecoration(
                                      color: Colors.green.shade50,
                                      shape: BoxShape.circle),
                                  child: Icon(Icons.call,
                                      color: Colors.green.shade700, size: 20),
                                ),
                                onPressed: () async {
                                  final url =
                                      Uri.parse('tel:${customer.phone}');
                                  if (await canLaunchUrl(url)) {
                                    await launchUrl(url);
                                  }
                                },
                              ),
                            ],
                          ),
                  ),
                ),
              );
            }),
          ],
        ),

        // â”€â”€ Floating action bar shown during multi-select â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
        if (_isSelecting)
          Positioned(
            left: 16,
            right: 16,
            bottom: 16,
            child: SafeArea(
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surface,
                  borderRadius: BorderRadius.circular(20),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.18),
                      blurRadius: 16,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: Row(
                  children: [
                    Text(
                      '${_selectedIds.length} selected',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const Spacer(),
                    FilledButton.icon(
                      onPressed: _selectedIds.isEmpty ? null : _deleteSelected,
                      style: FilledButton.styleFrom(
                        backgroundColor: Theme.of(context).colorScheme.error,
                        foregroundColor: Theme.of(context).colorScheme.onError,
                      ),
                      icon: const Icon(Icons.delete_sweep_outlined),
                      label: Text('Delete (${_selectedIds.length})'),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }

  Future<void> _deleteAllCustomers() async {
    final count = widget.customers.length;
    if (count == 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No clients to delete')),
      );
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.warning_amber_rounded,
            color: Colors.red, size: 40),
        title: const Text('Delete all clients?'),
        content: Text(
          'This will permanently delete all $count client${count == 1 ? '' : 's'}.\n\nThis action cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete All'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    _clearSelection();
    widget.onDeleteAllCustomers();

    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('All $count client${count == 1 ? '' : 's'} deleted'),
        backgroundColor: Colors.green,
      ),
    );
  }

  Future<void> _importCustomers() async {
    setState(() => _isImporting = true);
    try {
      await widget.onImportCustomers();
    } finally {
      if (mounted) {
        setState(() => _isImporting = false);
      }
    }
  }

  Future<void> _importPhoneContacts() async {
    setState(() => _isImportingPhoneContacts = true);
    try {
      await widget.onImportPhoneContacts();
    } finally {
      if (mounted) {
        setState(() => _isImportingPhoneContacts = false);
      }
    }
  }
}

class _PhoneContactImportDialog extends StatefulWidget {
  const _PhoneContactImportDialog({
    required this.contacts,
    required this.existingCustomers,
    required this.normalizePhone,
  });

  final List<_PhoneContactCustomer> contacts;
  final List<Customer> existingCustomers;
  final String Function(String value) normalizePhone;

  @override
  State<_PhoneContactImportDialog> createState() =>
      _PhoneContactImportDialogState();
}

class _PhoneContactImportDialogState extends State<_PhoneContactImportDialog> {
  String _query = '';
  late final Set<String> _existingPhones;
  late final Set<String> _existingNamePhone;
  final Set<String> _selectedPhones = {};

  @override
  void initState() {
    super.initState();
    _existingPhones = widget.existingCustomers
        .map((customer) => widget.normalizePhone(customer.phone))
        .where((phone) => phone.isNotEmpty)
        .toSet();
    _existingNamePhone = widget.existingCustomers
        .map((customer) =>
            '${customer.name.trim().toLowerCase()}|${widget.normalizePhone(customer.phone)}')
        .toSet();
  }

  @override
  Widget build(BuildContext context) {
    final query = _query.trim().toLowerCase();
    final filtered = widget.contacts.where((contact) {
      final text = '${contact.name} ${contact.phone}'.toLowerCase();
      return query.isEmpty || text.contains(query);
    }).toList();

    final selectedContacts = widget.contacts
        .where((contact) =>
            _selectedPhones.contains(widget.normalizePhone(contact.phone)))
        .toList();

    return AlertDialog(
      title: const Text('Add Phone Contacts'),
      content: SizedBox(
        width: double.maxFinite,
        height: 420,
        child: Column(
          children: [
            TextField(
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: 'Search phone contacts',
              ),
              onChanged: (value) => setState(() => _query = value),
            ),
            const SizedBox(height: 12),
            Expanded(
              child: filtered.isEmpty
                  ? const Center(
                      child: Padding(
                        padding: EdgeInsets.all(24),
                        child: Text('No matching contacts'),
                      ),
                    )
                  : ListView.builder(
                      itemCount: filtered.length,
                      itemBuilder: (context, index) {
                        final contact = filtered[index];
                        final normalizedPhone =
                            widget.normalizePhone(contact.phone);
                        final isDuplicate = _isDuplicate(contact);
                        final isSelected =
                            _selectedPhones.contains(normalizedPhone);
                        final initial = contact.name.isEmpty
                            ? '?'
                            : contact.name[0].toUpperCase();

                        return CheckboxListTile(
                          value: isSelected,
                          onChanged: isDuplicate
                              ? null
                              : (value) {
                                  setState(() {
                                    if (value == true) {
                                      _selectedPhones.add(normalizedPhone);
                                    } else {
                                      _selectedPhones.remove(normalizedPhone);
                                    }
                                  });
                                },
                          secondary: CircleAvatar(
                            radius: 16,
                            child: Text(
                              initial,
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                          title: Text(
                            contact.name,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            isDuplicate
                                ? '${contact.phone} - Already in app'
                                : contact.phone,
                            overflow: TextOverflow.ellipsis,
                          ),
                          controlAffinity: ListTileControlAffinity.trailing,
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton.icon(
          onPressed: selectedContacts.isEmpty
              ? null
              : () => Navigator.pop(context, selectedContacts),
          icon: const Icon(Icons.person_add_alt_1),
          label: Text('Add (${selectedContacts.length})'),
        ),
      ],
    );
  }

  bool _isDuplicate(_PhoneContactCustomer contact) {
    final phone = widget.normalizePhone(contact.phone);
    final namePhone = '${contact.name.trim().toLowerCase()}|$phone';
    return phone.isNotEmpty
        ? _existingPhones.contains(phone)
        : _existingNamePhone.contains(namePhone);
  }
}

class _PhoneContactCustomer {
  const _PhoneContactCustomer({
    required this.name,
    required this.phone,
  });

  final String name;
  final String phone;
}

class _AppointmentsPage extends StatefulWidget {
  const _AppointmentsPage({
    required this.appointments,
    required this.onAddAppointment,
    required this.onAddAppointmentForDate,
    this.onOpenOnlineBookings,
    this.onAddConfirmedOnlineBooking,
    this.parlourName = '',
    this.shopPhone = '',
    this.shopAddress = '',
    required this.onEditAppointment,
    required this.onConfirmAppointment,
    required this.onMarkArrived,
    required this.onDeleteAppointment,
    this.onWhatsAppAppointment,
  });

  final List<Appointment> appointments;
  final VoidCallback onAddAppointment;
  final ValueChanged<DateTime> onAddAppointmentForDate;
  final VoidCallback? onOpenOnlineBookings;
  final Future<void> Function({
    required String customerName,
    required String customerPhone,
    required String serviceName,
    required DateTime date,
    required TimeOfDay time,
    required double amount,
  })? onAddConfirmedOnlineBooking;
  final String parlourName;
  final String shopPhone;
  final String shopAddress;
  final ValueChanged<Appointment> onEditAppointment;
  final ValueChanged<Appointment> onConfirmAppointment;
  final ValueChanged<Appointment> onMarkArrived;
  final ValueChanged<Appointment> onDeleteAppointment;
  final ValueChanged<Appointment>? onWhatsAppAppointment;

  @override
  State<_AppointmentsPage> createState() => _AppointmentsPageState();
}

class _AppointmentsPageState extends State<_AppointmentsPage> {
  late DateTime _visibleMonth;
  late DateTime _selectedDate;
  late DateTime _rangeStart;
  late DateTime _rangeEnd;
  List<OnlineBooking> _onlineBookings = [];
  Timer? _onlinePollingTimer;

  @override
  void initState() {
    super.initState();
    final today = DateTime.now();
    _visibleMonth = DateTime(today.year, today.month);
    _selectedDate = DateTime(today.year, today.month, today.day);
    _rangeStart = DateTime(2000, 1, 1);
    _rangeEnd = DateTime(today.year, today.month, today.day);
    _loadOnlineBookings();
    _onlinePollingTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (mounted) _loadOnlineBookings(silent: true);
    });
  }

  @override
  void dispose() {
    _onlinePollingTimer?.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _AppointmentsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_isSameMonth(_selectedDate, _visibleMonth)) {
      _selectedDate = DateTime(_visibleMonth.year, _visibleMonth.month, 1);
    }
  }

  Future<void> _loadOnlineBookings({bool silent = false}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('nupur_online_bookings_list');
      List<OnlineBooking> list = [];
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw) as List<dynamic>;
        list = decoded.map((e) => OnlineBooking.fromJson(Map<String, dynamic>.from(e as Map))).toList();
      }

      // 1. Fetch from Firestore if configured
      final projId = await FirestoreBookingService.getProjectId();
      if (projId.isNotEmpty && projId != FirestoreBookingService.defaultProjectId) {
        try {
          final live = await FirestoreBookingService.fetchFromFirestore(projId);
          if (live.isNotEmpty) {
            final map = {for (var b in list) b.id: b};
            for (var b in live) {
              map[b.id] = b;
            }
            list = map.values.toList();
          }
        } catch (_) {}
      }

      await prefs.setString(
          'nupur_online_bookings_list', jsonEncode(list.map((e) => e.toJson()).toList()));

      if (mounted) {
        setState(() {
          _onlineBookings = list;
        });
      }
    } catch (_) {}
  }

  String _cleanPhoneForWhatsApp(String phone) {
    final digits = phone.replaceAll(RegExp(r'\D'), '');
    if (digits.length == 10) return '91$digits';
    return digits;
  }

  TimeOfDay _parseTimeOfDay(String timeSlot) {
    try {
      final parts = timeSlot.split(' ');
      final timeParts = parts[0].split(':');
      int hour = int.parse(timeParts[0]);
      final int minute = int.parse(timeParts[1]);
      if (parts.length > 1 && parts[1].toUpperCase() == 'PM' && hour < 12) {
        hour += 12;
      }
      if (parts.length > 1 && parts[1].toUpperCase() == 'AM' && hour == 12) {
        hour = 0;
      }
      return TimeOfDay(hour: hour, minute: minute);
    } catch (_) {
      return const TimeOfDay(hour: 10, minute: 0);
    }
  }

  Future<void> _confirmOnlineBookingDirectly(OnlineBooking booking) async {
    final timeOfDay = _parseTimeOfDay(booking.timeSlot);

    if (widget.onAddConfirmedOnlineBooking != null) {
      await widget.onAddConfirmedOnlineBooking!(
        customerName: booking.customerName,
        customerPhone: booking.customerPhone,
        serviceName: booking.serviceNames,
        date: booking.bookingDate,
        time: timeOfDay,
        amount: booking.totalAmount,
      );
    }

    // 1. Update status in Firestore
    final projId = await FirestoreBookingService.getProjectId();
    if (projId.isNotEmpty && projId != FirestoreBookingService.defaultProjectId) {
      await FirestoreBookingService.updateStatusInFirestore(
        projectId: projId,
        docId: booking.id,
        newStatus: 'Confirmed',
      );
    }

    final updated = _onlineBookings
        .map((b) => b.id == booking.id ? b.copyWith(status: 'Confirmed') : b)
        .toList();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        'nupur_online_bookings_list', jsonEncode(updated.map((e) => e.toJson()).toList()));

    setState(() {
      _onlineBookings = updated;
    });

    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('âœ… àª¬à«àª•àª¿àª‚àª— àª•àª¨à«àª«àª°à«àª® àª¥àª¯à«àª‚: ${booking.customerName}! WhatsApp àª–à«‹àª²à«€ àª°àª¹à«àª¯à«àª‚ àª›à«‡...'),
        backgroundColor: Colors.green.shade700,
      ),
    );

    if (booking.customerPhone.isNotEmpty) {
      final phone = _cleanPhoneForWhatsApp(booking.customerPhone);
      final dateFormatted = DateFormat('dd/MM/yyyy').format(booking.bookingDate);
      final parlour = widget.parlourName.isNotEmpty ? widget.parlourName : 'Nupur Beauty Parlour';
      final address = widget.shopAddress.isNotEmpty
          ? widget.shopAddress
          : 'Nupur Beauty Parlour (Only for Ladies)';

      final message = '''
ðŸŒ¸ *${parlour}* ðŸŒ¸
âœ¨ *àª¬à«àª•àª¿àª‚àª— àª•àª¨à«àª«àª°à«àª®à«‡àª¶àª¨ / Booking Confirmed* âœ¨

àª¨àª®àª¸à«àª¤à«‡ *${booking.customerName}* àªœà«€! ðŸ™
àª¤àª®àª¾àª°à«àª‚ àª¬à«àª¯à«àªŸà«€ àªªàª¾àª°à«àª²àª° àªàªªà«‹àª‡àª¨à«àªŸàª®à«‡àª¨à«àªŸ àª¬à«àª•àª¿àª‚àª— àª•àª¨à«àª«àª°à«àª® àª¥àªˆ àª—àª¯à«àª‚ àª›à«‡.
(Your appointment has been *CONFIRMED*!)

ðŸ“‹ *àª¬à«àª•àª¿àª‚àª— àª†àªˆàª¡à«€ / Booking ID:* #${booking.bookingRef}
ðŸ“… *àª¤àª¾àª°à«€àª– / Date:* $dateFormatted
â° *àª¸àª®àª¯ àª¸à«àª²à«‹àªŸ / Time Slot:* ${booking.timeSlot}
ðŸ’… *àª¸àª°à«àªµàª¿àª¸ / Services:* ${booking.serviceNames}
ðŸ’° *àª•à«àª² àª…àª‚àª¦àª¾àªœàª¿àª¤ àª°àª•àª® / Estimated Total:* â‚¹${booking.totalAmount.toStringAsFixed(0)}

ðŸ“ *àª¸à«àª¥àª³ / Address:* $address
ðŸ“ž *àª¸àª‚àªªàª°à«àª• / Phone:* ${widget.shopPhone}

àªœà«‹ àª¤àª®àª¾àª°à«‡ àª¸àª®àª¯àª®àª¾àª‚ àª•à«‹àªˆ àª«à«‡àª°àª«àª¾àª° àª•àª°àªµà«‹ àª¹à«‹àª¯ àª¤à«‹ àª•à«ƒàªªàª¾ àª•àª°à«€àª¨à«‡ àª† àª¨àª‚àª¬àª° àªªàª° àªœàª¾àª£ àª•àª°àª¶à«‹.
àª…àª®à«‡ àª¤àª®àª¾àª°à«€ àª¸à«‡àªµàª¾àª®àª¾àª‚ àª¹àª¾àªœàª° àª°àª¹à«€àª¶à«àª‚! àª†àª­àª¾àª°! ðŸ’–
''';

      final uri = Uri.parse('https://wa.me/$phone?text=${Uri.encodeComponent(message)}');
      if (await canLaunchUrl(uri)) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
      }
    }
  }

  Future<void> _rejectOnlineBookingDirectly(OnlineBooking booking) async {
    // 1. Update status in Firestore
    final projId = await FirestoreBookingService.getProjectId();
    if (projId.isNotEmpty && projId != FirestoreBookingService.defaultProjectId) {
      await FirestoreBookingService.updateStatusInFirestore(
        projectId: projId,
        docId: booking.id,
        newStatus: 'Cancelled',
      );
    }

    final updated = _onlineBookings
        .map((b) => b.id == booking.id ? b.copyWith(status: 'Cancelled') : b)
        .toList();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        'nupur_online_bookings_list', jsonEncode(updated.map((e) => e.toJson()).toList()));

    setState(() {
      _onlineBookings = updated;
    });

    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('âŒ àª°àª¿àª•à«àªµà«‡àª¸à«àªŸ àª°àª¦ àª¥àªˆ. àªµà«‡àª¬àª¸àª¾àª‡àªŸ àªªàª° àª¸à«àª²à«‹àªŸ àª«àª°à«€àª¥à«€ Free àª¥àªˆ àª—àª¯à«‹ àª›à«‡.'),
        backgroundColor: Colors.red,
      ),
    );
  }

  Widget _buildDirectOnlineRequestTile(OnlineBooking req) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xffFFFBEB),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.amber.shade400, width: 1.8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(5),
                    decoration: BoxDecoration(
                      color: Colors.amber.shade100,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Icon(Icons.language_rounded, color: Colors.amber, size: 16),
                  ),
                  const SizedBox(width: 8),
                  const Text(
                    'ðŸŒ àª¨àªµà«€ àª“àª¨àª²àª¾àª‡àª¨ àª¬à«àª•àª¿àª‚àª— àªµàª¿àª¨àª‚àª¤à«€',
                    style: TextStyle(
                        fontWeight: FontWeight.bold, fontSize: 13, color: Color(0xff92400E)),
                  ),
                ],
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.amber.shade200,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Text(
                  'Pending',
                  style:
                      TextStyle(fontWeight: FontWeight.bold, fontSize: 11, color: Color(0xff78350F)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            req.customerName,
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15.5),
          ),
          Text(
            '${req.customerPhone} \u2022 #${req.bookingRef}',
            style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
          ),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.amber.shade200),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  children: [
                    const Icon(Icons.access_time_rounded, size: 15, color: Color(0xff18181B)),
                    const SizedBox(width: 4),
                    Text(
                      req.timeSlot,
                      style: const TextStyle(
                          fontWeight: FontWeight.bold, fontSize: 13, color: Color(0xff18181B)),
                    ),
                  ],
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Text(
                      req.serviceNames,
                      style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
                Text(
                  'Rs. ${req.totalAmount.toStringAsFixed(0)}',
                  style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14, color: Colors.green),
                ),
              ],
            ),
          ),
          if (req.notes.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              'ðŸ“ àª¨à«‹àª‚àª§: ${req.notes}',
              style: TextStyle(
                  fontSize: 11.5, fontStyle: FontStyle.italic, color: Colors.amber.shade900),
            ),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                flex: 4,
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.red.shade700,
                    side: BorderSide(color: Colors.red.shade300),
                    visualDensity: VisualDensity.compact,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  onPressed: () => _rejectOnlineBookingDirectly(req),
                  child: const Text('âŒ àª°àª¦ àª•àª°à«‹ (Reject)',
                      style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 5,
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xff18181B),
                    visualDensity: VisualDensity.compact,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  onPressed: () => _confirmOnlineBookingDirectly(req),
                  icon: const Icon(Icons.check_circle_outline_rounded, size: 16),
                  label: const Text('âœ… àª•àª¨à«àª«àª°à«àª® & WhatsApp',
                      style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final selectedAppointments = _appointmentsForDate(_selectedDate);
    final rangeAppointments = _appointmentsForRange(_rangeStart, _rangeEnd);
    final todayAppointments = _appointmentsForDate(DateTime.now());
    final monthAppointments = widget.appointments
        .where((appointment) => _isSameMonth(appointment.date, _visibleMonth))
        .toList();
    final daysInMonth =
        DateTime(_visibleMonth.year, _visibleMonth.month + 1, 0).day;
    final bookedDays = {
      for (final appointment in monthAppointments) appointment.date.day,
    }.length;
    final freeDays = daysInMonth - bookedDays;

    final datePendingRequests = _onlineBookings
        .where((b) =>
            b.status.toLowerCase() == 'pending' &&
            _isSameDay(b.bookingDate, _selectedDate))
        .toList();

    final allPendingRequests = _onlineBookings
        .where((b) => b.status.toLowerCase() == 'pending')
        .toList();

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Bookings',
                    style: TextStyle(
                      fontSize: 34,
                      fontWeight: FontWeight.w900,
                      color: Theme.of(context).colorScheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'See busy days, free days, and appointment times.',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                      color: _mutedTextColor(context),
                    ),
                  ),
                ],
              ),
            ),
            if (widget.onOpenOnlineBookings != null) ...[
              IconButton.filledTonal(
                tooltip: 'Online Bookings (àªµà«‡àª¬àª¸àª¾àª‡àªŸ àª¬à«àª•àª¿àª‚àª—)',
                style: IconButton.styleFrom(
                  backgroundColor: const Color(0xff18181B).withOpacity(0.12),
                  foregroundColor: const Color(0xff18181B),
                  padding: const EdgeInsets.all(12),
                ),
                onPressed: widget.onOpenOnlineBookings,
                icon: const Icon(Icons.language_rounded),
              ),
              const SizedBox(width: 8),
            ],
            IconButton.filledTonal(
              tooltip: 'Refresh Bookings (àª°à«€àª«à«àª°à«‡àª¶)',
              style: IconButton.styleFrom(
                backgroundColor: Colors.blue.shade50,
                foregroundColor: const Color(0xff18181B),
                padding: const EdgeInsets.all(12),
              ),
              onPressed: () async {
                await _loadOnlineBookings();
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('ðŸ”„ àª“àª¨àª²àª¾àª‡àª¨ àª¬à«àª•àª¿àª‚àª— àª°à«€àª«à«àª°à«‡àª¶ àª¥àªˆ àª—àª¯à«àª‚!'),
                      duration: Duration(seconds: 1),
                    ),
                  );
                }
              },
              icon: const Icon(Icons.refresh_rounded),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: widget.onAddAppointment,
              style: FilledButton.styleFrom(
                shape: const CircleBorder(),
                padding: const EdgeInsets.all(14),
              ),
              child: const Icon(Icons.add),
            ),
          ],
        ),
        if (allPendingRequests.isNotEmpty) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: const Color(0xffFFFBEB),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: Colors.amber.shade400, width: 1.5),
            ),
            child: Row(
              children: [
                Icon(Icons.notification_important_rounded,
                    color: Colors.amber.shade800, size: 24),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'ðŸ”” ${allPendingRequests.length} àª¨àªµà«€ àª“àª¨àª²àª¾àª‡àª¨ àª¬à«àª•àª¿àª‚àª— àªµàª¿àª¨àª‚àª¤à«€!',
                        style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 13.5,
                            color: Colors.amber.shade900),
                      ),
                      Text(
                        'àª—à«àª°àª¾àª¹àª•: ${allPendingRequests.first.customerName} (${DateFormat('dd-MMM').format(allPendingRequests.first.bookingDate)} - ${allPendingRequests.first.timeSlot})',
                        style: const TextStyle(fontSize: 11.5, color: Colors.black87),
                      ),
                    ],
                  ),
                ),
                FilledButton.tonal(
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  ),
                  onPressed: () {
                    final req = allPendingRequests.first;
                    setState(() {
                      _selectedDate = req.bookingDate;
                      _visibleMonth =
                          DateTime(req.bookingDate.year, req.bookingDate.month);
                    });
                  },
                  child: const Text('àª¤àªªàª¾àª¸à«‹', style: TextStyle(fontSize: 12)),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: _BookingSummaryTile(
                label: 'Today',
                value: '${todayAppointments.length}',
                icon: Icons.today_outlined,
                color: const Color(0xff2563EB),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _BookingSummaryTile(
                label: 'Range',
                value: '${rangeAppointments.length}',
                icon: Icons.date_range,
                color: const Color(0xff18181B),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _BookingSummaryTile(
                label: 'Free',
                value: '$freeDays',
                icon: Icons.event_available_outlined,
                color: const Color(0xff059669),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        _DateRangeField(
          start: _rangeStart,
          end: _rangeEnd,
          onTap: _openDateRangePicker,
        ),
        const SizedBox(height: 16),
        _BookingCalendar(
          visibleMonth: _visibleMonth,
          selectedDate: _selectedDate,
          appointments: widget.appointments,
          bookedDays: bookedDays,
          freeDays: freeDays,
          onPreviousMonth: () => setState(() {
            _visibleMonth =
                DateTime(_visibleMonth.year, _visibleMonth.month - 1);
            _selectedDate =
                DateTime(_visibleMonth.year, _visibleMonth.month, 1);
          }),
          onNextMonth: () => setState(() {
            _visibleMonth =
                DateTime(_visibleMonth.year, _visibleMonth.month + 1);
            _selectedDate =
                DateTime(_visibleMonth.year, _visibleMonth.month, 1);
          }),
          onSelectDate: (date) => setState(() => _selectedDate = date),
          onOpenDate: (date) {
            setState(() => _selectedDate = date);
            widget.onAddAppointmentForDate(date);
          },
        ),
        const SizedBox(height: 16),
        _SectionTitle(_selectedDateLabel(context, _selectedDate)),
        const SizedBox(height: 8),

        // 1. Direct Online Booking Requests on this selected day
        ...datePendingRequests.map((req) => _buildDirectOnlineRequestTile(req)),

        // 2. Confirmed / existing appointments on this selected day
        if (selectedAppointments.isEmpty && datePendingRequests.isEmpty)
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: _cardColor(context),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Row(
              children: [
                Icon(Icons.event_available_outlined,
                    color: Colors.green.shade700),
                const SizedBox(width: 12),
                const Expanded(
                  child: Text(
                    'No bookings. This day is free.',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
          )
        else
          ...selectedAppointments.map((appointment) => _AppointmentTile(
                appointment: appointment,
                onEdit: () => widget.onEditAppointment(appointment),
                onConfirm: () => widget.onConfirmAppointment(appointment),
                onArrived: () => widget.onMarkArrived(appointment),
                onDelete: () => widget.onDeleteAppointment(appointment),
                onWhatsApp: widget.onWhatsAppAppointment != null
                    ? () => widget.onWhatsAppAppointment!(appointment)
                    : null,
              )),
      ],
    );
  }

  List<Appointment> _appointmentsForDate(DateTime date) {
    return widget.appointments
        .where((appointment) => _isSameDay(appointment.date, date))
        .toList()
      ..sort((a, b) {
        final aMinutes = a.time.hour * 60 + a.time.minute;
        final bMinutes = b.time.hour * 60 + b.time.minute;
        return aMinutes.compareTo(bMinutes);
      });
  }

  List<Appointment> _appointmentsForRange(DateTime start, DateTime end) {
    final normalizedStart = DateTime(start.year, start.month, start.day);
    final normalizedEnd = DateTime(end.year, end.month, end.day);
    return widget.appointments.where((appointment) {
      final date = DateTime(
        appointment.date.year,
        appointment.date.month,
        appointment.date.day,
      );
      return !date.isBefore(normalizedStart) && !date.isAfter(normalizedEnd);
    }).toList()
      ..sort((a, b) {
        final dateCompare = a.date.compareTo(b.date);
        if (dateCompare != 0) return dateCompare;
        final aMinutes = a.time.hour * 60 + a.time.minute;
        final bMinutes = b.time.hour * 60 + b.time.minute;
        return aMinutes.compareTo(bMinutes);
      });
  }

  Future<void> _openDateRangePicker() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final allDates = widget.appointments.map((a) => a.date).toList();
    final earliest = allDates.isEmpty
        ? null
        : allDates.reduce((a, b) => a.isBefore(b) ? a : b);

    final result = await showDialog<DateTimeRange>(
      context: context,
      builder: (context) => _BookingDateRangeDialog(
        initialStart: _rangeStart,
        initialEnd: _rangeEnd,
        initialPreset: 'All Time',
        earliestDate: earliest != null
            ? DateTime(earliest.year, earliest.month, earliest.day)
            : null,
      ),
    );
    if (result == null) return;

    setState(() {
      _rangeStart = DateTime(
        result.start.year,
        result.start.month,
        result.start.day,
      );
      _rangeEnd = DateTime(result.end.year, result.end.month, result.end.day);
      _selectedDate = _rangeStart;
      _visibleMonth = DateTime(_rangeStart.year, _rangeStart.month);
    });
  }

  bool _isSameDay(DateTime a, DateTime b) {
    return a.year == b.year && a.month == b.month && a.day == b.day;
  }

  bool _isSameMonth(DateTime a, DateTime b) {
    return a.year == b.year && a.month == b.month;
  }

  String _selectedDateLabel(BuildContext context, DateTime date) {
    return '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year} bookings';
  }
}

class _BookingSummaryTile extends StatelessWidget {
  const _BookingSummaryTile({
    required this.label,
    required this.value,
    required this.icon,
    required this.color,
  });

  final String label;
  final String value;
  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(minHeight: 86),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: _cardColor(context),
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: _isDarkMode(context)
                ? Colors.black.withOpacity(0.24)
                : color.withOpacity(0.08),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 22, color: color),
          const SizedBox(height: 8),
          Text(
            value,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w900,
              color: color,
            ),
          ),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              color: _mutedTextColor(context),
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

class _DateRangeField extends StatelessWidget {
  const _DateRangeField({
    required this.start,
    required this.end,
    required this.onTap,
  });

  final DateTime start;
  final DateTime end;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _cardColor(context),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.filter_alt_outlined,
                  color: Theme.of(context).colorScheme.primary),
              const SizedBox(width: 8),
              const Text(
                'Date Range',
                style: TextStyle(fontWeight: FontWeight.w900, fontSize: 16),
              ),
            ],
          ),
          const SizedBox(height: 10),
          InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: onTap,
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
              decoration: BoxDecoration(
                color: _cardColor(context),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: _isDarkMode(context)
                      ? Colors.white.withOpacity(0.1)
                      : Colors.grey.shade300,
                ),
              ),
              child: Row(
                children: [
                  const Icon(Icons.date_range, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      '${_formatDate(start)} - ${_formatDate(end)}',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                  const Icon(Icons.arrow_drop_down),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _formatDate(DateTime date) {
    return '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year}';
  }
}

class _BookingDateRangeDialog extends StatefulWidget {
  const _BookingDateRangeDialog({
    required this.initialStart,
    required this.initialEnd,
    this.earliestDate,
    this.initialPreset,
  });

  final DateTime initialStart;
  final DateTime initialEnd;
  final DateTime? earliestDate;
  final String? initialPreset;

  @override
  State<_BookingDateRangeDialog> createState() =>
      _BookingDateRangeDialogState();
}

class _BookingDateRangeDialogState extends State<_BookingDateRangeDialog> {
  late DateTime _start;
  late DateTime _end;
  late DateTime _visibleMonth;
  late String _selectedPreset;

  static const _presets = [
    'All Time',
    'Today',
    'Yesterday',
    'Last 7 Days',
    'Last 30 Days',
    'This Month',
    'Last Month',
    'This Month Last Year',
    'This Year',
    'Last Year',
    'This Financial Year',
    'Last Financial Year',
    'Custom Range',
  ];

  @override
  void initState() {
    super.initState();
    _start = _onlyDate(widget.initialStart);
    _end = _onlyDate(widget.initialEnd);
    _visibleMonth = DateTime(_start.year, _start.month);
    _selectedPreset = widget.initialPreset ?? 'Custom Range';
  }

  @override
  Widget build(BuildContext context) {
    final nextMonth = DateTime(_visibleMonth.year, _visibleMonth.month + 1);

    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final wide = constraints.maxWidth >= 620;
                final presets = _PresetList(
                  presets: _presets,
                  selectedPreset: _selectedPreset,
                  onSelected: _applyPreset,
                );
                final calendars = Expanded(
                  child: Column(
                    children: [
                      const SizedBox(height: 8),
                      wide
                          ? Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(child: _monthGrid(_visibleMonth, showPrev: true, showNext: false)),
                                const SizedBox(width: 14),
                                Expanded(child: _monthGrid(nextMonth, showPrev: false, showNext: true)),
                              ],
                            )
                          : _monthGrid(_visibleMonth),
                    ],
                  ),
                );

                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Date Range:',
                      style: TextStyle(fontWeight: FontWeight.w900),
                    ),
                    const SizedBox(height: 8),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        border: Border.all(color: Colors.grey.shade300),
                      ),
                      child: Text(
                        '${_formatDate(_start)} - ${_formatDate(_end)}',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                    const SizedBox(height: 12),
                    if (wide)
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(width: 190, child: presets),
                          const SizedBox(width: 16),
                          calendars,
                        ],
                      )
                    else ...[
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            for (final preset in _presets) ...[
                              ChoiceChip(
                                label: Text(preset),
                                selected: _selectedPreset == preset,
                                onSelected: (_) => _applyPreset(preset),
                              ),
                              const SizedBox(width: 6),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                      _monthGrid(_visibleMonth),
                    ],
                    const Divider(height: 24),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '${_formatDate(_start)} - ${_formatDate(_end)}',
                            textAlign: TextAlign.right,
                          ),
                        ),
                        const SizedBox(width: 12),
                        TextButton(
                          onPressed: () => Navigator.pop(context),
                          child: const Text('Cancel'),
                        ),
                        FilledButton(
                          onPressed: () => Navigator.pop(
                            context,
                            DateTimeRange(start: _start, end: _end),
                          ),
                          child: const Text('Apply'),
                        ),
                      ],
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _monthGrid(DateTime month, {bool showPrev = true, bool showNext = true}) {
    return _RangeMonthGrid(
      month: month,
      start: _start,
      end: _end,
      onSelect: _selectDate,
      onPrevMonth: showPrev
          ? () => setState(() {
                _visibleMonth = DateTime(
                  _visibleMonth.year,
                  _visibleMonth.month - 1,
                );
              })
          : null,
      onNextMonth: showNext
          ? () => setState(() {
                _visibleMonth = DateTime(
                  _visibleMonth.year,
                  _visibleMonth.month + 1,
                );
              })
          : null,
    );
  }

  void _selectDate(DateTime date) {
    setState(() {
      _selectedPreset = 'Custom Range';
      final selected = _onlyDate(date);
      if (selected.isBefore(_start) || !_start.isAtSameMomentAs(_end)) {
        _start = selected;
        _end = selected;
      } else {
        _end = selected;
      }
      if (_end.isBefore(_start)) {
        final oldStart = _start;
        _start = _end;
        _end = oldStart;
      }
    });
  }

  void _applyPreset(String preset) {
    final now = _onlyDate(DateTime.now());
    late DateTime start;
    late DateTime end;

    switch (preset) {
      case 'All Time':
        start = widget.earliestDate ?? DateTime(2000, 1, 1);
        end = now;
        break;
      case 'Today':
        start = now;
        end = now;
        break;
      case 'Yesterday':
        start = now.subtract(const Duration(days: 1));
        end = start;
        break;
      case 'Last 7 Days':
        start = now.subtract(const Duration(days: 6));
        end = now;
        break;
      case 'Last 30 Days':
        start = now.subtract(const Duration(days: 29));
        end = now;
        break;
      case 'This Month':
        start = DateTime(now.year, now.month, 1);
        end = DateTime(now.year, now.month + 1, 0);
        break;
      case 'Last Month':
        start = DateTime(now.year, now.month - 1, 1);
        end = DateTime(now.year, now.month, 0);
        break;
      case 'This Month Last Year':
        start = DateTime(now.year - 1, now.month, 1);
        end = DateTime(now.year - 1, now.month + 1, 0);
        break;
      case 'This Year':
        start = DateTime(now.year, 1, 1);
        end = DateTime(now.year, 12, 31);
        break;
      case 'Last Year':
        start = DateTime(now.year - 1, 1, 1);
        end = DateTime(now.year - 1, 12, 31);
        break;
      case 'This Financial Year':
        final fyStart = now.month >= 4 ? now.year : now.year - 1;
        start = DateTime(fyStart, 4, 1);
        end = DateTime(fyStart + 1, 3, 31);
        break;
      case 'Last Financial Year':
        final currentFyStart = now.month >= 4 ? now.year : now.year - 1;
        start = DateTime(currentFyStart - 1, 4, 1);
        end = DateTime(currentFyStart, 3, 31);
        break;
      default:
        start = _start;
        end = _end;
        break;
    }

    setState(() {
      _selectedPreset = preset;
      _start = start;
      _end = end;
      _visibleMonth = DateTime(start.year, start.month);
    });
  }

  DateTime _onlyDate(DateTime date) {
    return DateTime(date.year, date.month, date.day);
  }

  String _formatDate(DateTime date) {
    return '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year}';
  }
}

class _PresetList extends StatelessWidget {
  const _PresetList({
    required this.presets,
    required this.selectedPreset,
    required this.onSelected,
  });

  final List<String> presets;
  final String selectedPreset;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        border: Border.all(
          color: Theme.of(context).colorScheme.primary.withOpacity(0.2),
        ),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final preset in presets)
            InkWell(
              onTap: () => onSelected(preset),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                color: selectedPreset == preset
                    ? Theme.of(context).colorScheme.primary
                    : Colors.transparent,
                child: Text(
                  preset,
                  style: TextStyle(
                    color: selectedPreset == preset
                        ? Colors.white
                        : Theme.of(context).colorScheme.onSurface,
                    fontWeight: selectedPreset == preset
                        ? FontWeight.w800
                        : FontWeight.w500,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _RangeMonthGrid extends StatelessWidget {
  const _RangeMonthGrid({
    required this.month,
    required this.start,
    required this.end,
    required this.onSelect,
    this.onPrevMonth,
    this.onNextMonth,
  });

  final DateTime month;
  final DateTime start;
  final DateTime end;
  final ValueChanged<DateTime> onSelect;
  final VoidCallback? onPrevMonth;
  final VoidCallback? onNextMonth;

  static const _monthNames = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];

  @override
  Widget build(BuildContext context) {
    final firstDay = DateTime(month.year, month.month, 1);
    final daysInMonth = DateTime(month.year, month.month + 1, 0).day;
    final leading = firstDay.weekday % 7;
    final totalCells = ((leading + daysInMonth) / 7).ceil() * 7;

    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (onPrevMonth != null)
              IconButton(
                icon: const Icon(Icons.chevron_left),
                tooltip: 'Previous month',
                onPressed: onPrevMonth,
                iconSize: 20,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              )
            else
              const SizedBox(width: 32),
            Text(
              '${_monthNames[month.month - 1]} ${month.year}',
              style: const TextStyle(fontWeight: FontWeight.w900),
            ),
            if (onNextMonth != null)
              IconButton(
                icon: const Icon(Icons.chevron_right),
                tooltip: 'Next month',
                onPressed: onNextMonth,
                iconSize: 20,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              )
            else
              const SizedBox(width: 32),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: const [
            _WeekdayLabel('Su'),
            _WeekdayLabel('Mo'),
            _WeekdayLabel('Tu'),
            _WeekdayLabel('We'),
            _WeekdayLabel('Th'),
            _WeekdayLabel('Fr'),
            _WeekdayLabel('Sa'),
          ],
        ),
        const SizedBox(height: 6),
        // Build the calendar grid manually to avoid GridView sizing issues
        // inside scrollable dialogs.
        Builder(builder: (context) {
          final rows = <Widget>[];
          for (int rowStart = 0; rowStart < totalCells; rowStart += 7) {
            final cells = <Widget>[];
            for (int col = 0; col < 7; col++) {
              final index = rowStart + col;
              final day = index - leading + 1;
              if (day < 1 || day > daysInMonth) {
                cells.add(const Expanded(child: SizedBox()));
              } else {
                final date = DateTime(month.year, month.month, day);
                final selected =
                    _isSameDay(date, start) || _isSameDay(date, end);
                final inRange = !date.isBefore(start) && !date.isAfter(end);
                final primary = Theme.of(context).colorScheme.primary;
                cells.add(
                  Expanded(
                    child: InkWell(
                      borderRadius: BorderRadius.circular(6),
                      onTap: () => onSelect(date),
                      child: Container(
                        height: 36,
                        alignment: Alignment.center,
                        margin: const EdgeInsets.symmetric(
                            horizontal: 2, vertical: 2),
                        decoration: BoxDecoration(
                          color: selected
                              ? primary
                              : inRange
                                  ? primary.withValues(alpha: 0.12)
                                  : Colors.transparent,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          '$day',
                          style: TextStyle(
                            color: selected
                                ? Colors.white
                                : Theme.of(context).colorScheme.onSurface,
                            fontWeight:
                                selected ? FontWeight.w900 : FontWeight.w500,
                            fontSize: 13,
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              }
            }
            rows.add(Row(children: cells));
          }
          return Column(children: rows);
        }),
      ],
    );
  }

  bool _isSameDay(DateTime a, DateTime b) {
    return a.year == b.year && a.month == b.month && a.day == b.day;
  }
}

class _CompactAppointmentRow extends StatelessWidget {
  const _CompactAppointmentRow({required this.appointment});

  final Appointment appointment;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _cardColor(context),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Icon(Icons.schedule, color: Theme.of(context).colorScheme.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '${appointment.date.day.toString().padLeft(2, '0')}/${appointment.date.month.toString().padLeft(2, '0')} '
              '${appointment.time.format(context)} - ${appointment.customerName} (${appointment.serviceName})',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }
}

class _BookingCalendar extends StatelessWidget {
  const _BookingCalendar({
    required this.visibleMonth,
    required this.selectedDate,
    required this.appointments,
    required this.bookedDays,
    required this.freeDays,
    required this.onPreviousMonth,
    required this.onNextMonth,
    required this.onSelectDate,
    required this.onOpenDate,
  });

  final DateTime visibleMonth;
  final DateTime selectedDate;
  final List<Appointment> appointments;
  final int bookedDays;
  final int freeDays;
  final VoidCallback onPreviousMonth;
  final VoidCallback onNextMonth;
  final ValueChanged<DateTime> onSelectDate;
  final ValueChanged<DateTime> onOpenDate;

  static const _monthNames = [
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];

  @override
  Widget build(BuildContext context) {
    final firstDay = DateTime(visibleMonth.year, visibleMonth.month, 1);
    final daysInMonth =
        DateTime(visibleMonth.year, visibleMonth.month + 1, 0).day;
    final leadingEmptyCells = firstDay.weekday % 7;
    final totalCells = leadingEmptyCells + daysInMonth;
    final rowCount = (totalCells / 7).ceil();
    final cellCount = rowCount * 7;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _cardColor(context),
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: _softShadowColor(context),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        children: [
          Row(
            children: [
              IconButton(
                tooltip: 'Previous month',
                icon: const Icon(Icons.chevron_left),
                onPressed: onPreviousMonth,
              ),
              Expanded(
                child: Column(
                  children: [
                    Text(
                      '${_monthNames[visibleMonth.month - 1]} ${visibleMonth.year}',
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '$bookedDays booked days \u2022 $freeDays free days',
                      style: TextStyle(color: _mutedTextColor(context)),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Next month',
                icon: const Icon(Icons.chevron_right),
                onPressed: onNextMonth,
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: const [
              _WeekdayLabel('S'),
              _WeekdayLabel('M'),
              _WeekdayLabel('T'),
              _WeekdayLabel('W'),
              _WeekdayLabel('T'),
              _WeekdayLabel('F'),
              _WeekdayLabel('S'),
            ],
          ),
          const SizedBox(height: 8),
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: cellCount,
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 7,
              mainAxisSpacing: 6,
              crossAxisSpacing: 6,
              childAspectRatio: 0.62,
            ),
            itemBuilder: (context, index) {
              final dayNumber = index - leadingEmptyCells + 1;
              if (dayNumber < 1 || dayNumber > daysInMonth) {
                return const SizedBox.shrink();
              }

              final date =
                  DateTime(visibleMonth.year, visibleMonth.month, dayNumber);
              final dayAppointments = appointments
                  .where((appointment) => _isSameDay(appointment.date, date))
                  .toList()
                ..sort((a, b) {
                  final aMinutes = a.time.hour * 60 + a.time.minute;
                  final bMinutes = b.time.hour * 60 + b.time.minute;
                  return aMinutes.compareTo(bMinutes);
                });

              return _CalendarDayTile(
                date: date,
                appointments: dayAppointments,
                selected: _isSameDay(date, selectedDate),
                today: _isSameDay(date, DateTime.now()),
                onTap: () => onSelectDate(date),
                onDoubleTap: () => onOpenDate(date),
              );
            },
          ),
        ],
      ),
    );
  }

  bool _isSameDay(DateTime a, DateTime b) {
    return a.year == b.year && a.month == b.month && a.day == b.day;
  }
}

class _WeekdayLabel extends StatelessWidget {
  const _WeekdayLabel(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Center(
        child: Text(
          label,
          style: TextStyle(
            color: _mutedTextColor(context),
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
    );
  }
}

class _CalendarDayTile extends StatelessWidget {
  const _CalendarDayTile({
    required this.date,
    required this.appointments,
    required this.selected,
    required this.today,
    required this.onTap,
    required this.onDoubleTap,
  });

  final DateTime date;
  final List<Appointment> appointments;
  final bool selected;
  final bool today;
  final VoidCallback onTap;
  final VoidCallback onDoubleTap;

  @override
  Widget build(BuildContext context) {
    final hasBookings = appointments.isNotEmpty;
    final primary = Theme.of(context).colorScheme.primary;
    final firstTime =
        hasBookings ? appointments.first.time.format(context) : 'Free';

    return Material(
      color: selected
          ? primary
          : hasBookings
              ? const Color(0xffEFF6FF)
              : Colors.white,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        onDoubleTap: onDoubleTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 5),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected
                  ? primary
                  : today
                      ? primary
                      : const Color(0xffCBD5E1),
              width: selected || today ? 1.8 : 1,
            ),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '${date.day}',
                style: TextStyle(
                  color: selected
                      ? Colors.white
                      : const Color(0xff0F172A),
                  fontWeight: FontWeight.w900,
                  fontSize: 13,
                ),
              ),
              const SizedBox(height: 2),
              Container(
                constraints: const BoxConstraints(minWidth: 18),
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                decoration: hasBookings
                    ? BoxDecoration(
                        color: selected
                            ? Colors.white.withOpacity(0.22)
                            : const Color(0xff18181B).withOpacity(0.15),
                        borderRadius: BorderRadius.circular(999),
                      )
                    : null,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    hasBookings ? '${appointments.length}' : 'Free',
                    maxLines: 1,
                    style: TextStyle(
                      color: selected
                          ? Colors.white
                          : hasBookings
                              ? const Color(0xff18181B)
                              : const Color(0xff334155),
                      fontWeight: FontWeight.w800,
                      fontSize: 10,
                    ),
                  ),
                ),
              ),
              if (hasBookings) ...[
                const SizedBox(height: 1),
                Flexible(
                  child: Text(
                    firstTime,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: selected
                          ? Colors.white.withOpacity(0.9)
                          : const Color(0xff18181B),
                      fontSize: 8.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _BillingPage extends StatefulWidget {
  const _BillingPage({
    required this.bills,
    required this.onAddBill,
    required this.onEditBill,
    required this.onDeleteBill,
    required this.onShareBill,
    required this.onExportBill,
    required this.onPrintBill,
    this.isStaffMode = false,
  });

  final List<Bill> bills;
  final VoidCallback onAddBill;
  final ValueChanged<Bill> onEditBill;
  final ValueChanged<Bill> onDeleteBill;
  final ValueChanged<Bill> onShareBill;
  final ValueChanged<Bill> onExportBill;
  final ValueChanged<Bill> onPrintBill;
  final bool isStaffMode;

  @override
  State<_BillingPage> createState() => _BillingPageState();
}

class _BillingPageState extends State<_BillingPage> {
  String _filterType = 'All Time';
  DateTime _selectedDate = DateTime.now();

  @override
  Widget build(BuildContext context) {
    List<Bill> filteredBills = widget.bills;

    if (_filterType == 'Daily') {
      filteredBills = widget.bills
          .where((b) =>
              b.date.year == _selectedDate.year &&
              b.date.month == _selectedDate.month &&
              b.date.day == _selectedDate.day)
          .toList();
    } else if (_filterType == 'Monthly') {
      filteredBills = widget.bills
          .where((b) =>
              b.date.year == _selectedDate.year &&
              b.date.month == _selectedDate.month)
          .toList();
    } else if (_filterType == 'Yearly') {
      filteredBills =
          widget.bills.where((b) => b.date.year == _selectedDate.year).toList();
    }

    // Newest first
    filteredBills = [...filteredBills]..sort((a, b) => b.date.compareTo(a.date));

    final totalIncome = filteredBills
        .where((b) => !b.isCancelled)
        .fold<double>(0, (total, bill) => total + bill.total);

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _Header(
            title: 'Bills',
            subtitle: 'Filter by date/month and track total income.'),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: DropdownButtonFormField<String>(
                value: _filterType,
                items: ['All Time', 'Daily', 'Monthly', 'Yearly']
                    .map((type) =>
                        DropdownMenuItem(value: type, child: Text(type)))
                    .toList(),
                onChanged: (value) => setState(() => _filterType = value!),
                decoration: InputDecoration(
                  labelText: 'Filter By',
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(16)),
                ),
              ),
            ),
            if (_filterType != 'All Time') ...[
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () async {
                    final picked = await showDatePicker(
                        context: context,
                        initialDate: _selectedDate,
                        firstDate: DateTime(2020),
                        lastDate: DateTime(2030));
                    if (picked != null) setState(() => _selectedDate = picked);
                  },
                  icon: const Icon(Icons.calendar_today, size: 18),
                  label: Text(_filterType == 'Yearly'
                      ? '${_selectedDate.year}'
                      : _filterType == 'Monthly'
                          ? '${_selectedDate.month.toString().padLeft(2, '0')}/${_selectedDate.year}'
                          : '${_selectedDate.day.toString().padLeft(2, '0')}/${_selectedDate.month.toString().padLeft(2, '0')}/${_selectedDate.year}'),
                  style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16))),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: widget.onAddBill,
          icon: const Icon(Icons.receipt_long),
          label: const Text('Create New Bill'),
          style: FilledButton.styleFrom(padding: const EdgeInsets.all(16)),
        ),
        const SizedBox(height: 16),
        ...filteredBills.map((bill) => _BillTileV2(
              bill: bill,
              onEdit: widget.isStaffMode ? null : () => widget.onEditBill(bill),
              onDelete: widget.isStaffMode ? null : () => widget.onDeleteBill(bill),
              onShare: () => widget.onShareBill(bill),
              onExportPdf: () => widget.onExportBill(bill),
              onPrint: () => widget.onPrintBill(bill),
            )),
        if (filteredBills.isNotEmpty && !widget.isStaffMode) ...[
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.primary.withOpacity(0.08),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                  color:
                      Theme.of(context).colorScheme.primary.withOpacity(0.2)),
            ),
            child: Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('Total Income',
                        style: TextStyle(
                            fontSize: 18, fontWeight: FontWeight.bold)),
                    Text(money(totalIncome),
                        style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w900,
                            color: Theme.of(context).colorScheme.primary)),
                  ],
                ),
              ],
            ),
          ),
        ],
        if (filteredBills.isEmpty)
          const Center(
              child: Padding(
                  padding: EdgeInsets.all(32),
                  child: Text('No bills found for this period.'))),
      ],
    );
  }
}

class _ServicesPage extends StatelessWidget {
  const _ServicesPage({
    required this.services,
    required this.onAddService,
    required this.onEditService,
    required this.onDeleteService,
  });

  final List<ParlourService> services;
  final VoidCallback onAddService;
  final ValueChanged<ParlourService> onEditService;
  final ValueChanged<ParlourService> onDeleteService;

  @override
  Widget build(BuildContext context) {
    final categories =
        services.map((service) => service.category).toSet().toList();

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _Header(
            title: 'Services',
            subtitle: 'Your price list with duration and categories.'),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: onAddService,
          icon: const Icon(Icons.add),
          label: const Text('Add Service'),
        ),
        const SizedBox(height: 16),
        for (final category in categories) ...[
          _SectionTitle(category),
          const SizedBox(height: 8),
          ...services
              .where((service) => service.category == category)
              .map((service) => _ServiceTile(
                    service: service,
                    onEdit: () => onEditService(service),
                    onDelete: () => onDeleteService(service),
                  )),
          const SizedBox(height: 16),
        ],
      ],
    );
  }
}

class _PurchaseInvoiceGroup {
  final String invoiceId;
  final String dealer;
  final DateTime dateTime;
  final PaymentMode paymentMode;
  final List<PurchaseItem> items;

  _PurchaseInvoiceGroup({
    required this.invoiceId,
    required this.dealer,
    required this.dateTime,
    required this.paymentMode,
    required this.items,
  });

  double get total => items.fold(0, (sum, i) => sum + i.total);
}

class _PurchasesPage extends StatefulWidget {
  const _PurchasesPage({
    super.key,
    required this.purchases,
    required this.onAddPurchase,
    required this.onEditPurchaseInvoice,
    required this.onDeletePurchaseInvoice,
  });

  final List<PurchaseItem> purchases;
  final VoidCallback onAddPurchase;
  final void Function(String invoiceId, List<PurchaseItem> items) onEditPurchaseInvoice;
  final void Function(String invoiceId, int itemCount) onDeletePurchaseInvoice;

  @override
  State<_PurchasesPage> createState() => _PurchasesPageState();
}

class _PurchasesPageState extends State<_PurchasesPage> {
  int _filterIndex = 3; // default: All Time
  PaymentMode? _paymentFilter;
  DateTime _selectedDate = DateTime.now();

  List<PurchaseItem> get _filteredPurchases {
    final now = _selectedDate;
    return widget.purchases.where((purchase) {
      if (_paymentFilter != null && purchase.paymentMode != _paymentFilter) {
        return false;
      }

      final date = purchase.dateTime;
      switch (_filterIndex) {
        case 0:
          return date.year == now.year &&
              date.month == now.month &&
              date.day == now.day;
        case 1:
          return date.year == now.year && date.month == now.month;
        case 2:
          return date.year == now.year;
        case 3: // All Time
          return true;
        default:
          return true;
      }
    }).toList()
      ..sort((a, b) => b.dateTime.compareTo(a.dateTime));
  }

  List<_PurchaseInvoiceGroup> get _groupedInvoices {
    final Map<String, List<PurchaseItem>> map = {};
    for (final item in _filteredPurchases) {
      final key =
          item.invoiceId.trim().isNotEmpty ? item.invoiceId.trim() : item.id;
      map.putIfAbsent(key, () => []).add(item);
    }

    final groups = map.entries.map((entry) {
      final first = entry.value.first;
      return _PurchaseInvoiceGroup(
        invoiceId: entry.key,
        dealer: first.dealer,
        dateTime: first.dateTime,
        paymentMode: first.paymentMode,
        items: entry.value,
      );
    }).toList();

    groups.sort((a, b) => b.dateTime.compareTo(a.dateTime));
    return groups;
  }

  double get _filteredTotal =>
      _filteredPurchases.fold(0, (sum, purchase) => sum + purchase.total);

  double get _filteredCashTotal => _filteredPurchases
      .where((purchase) => purchase.paymentMode == PaymentMode.cash)
      .fold(0, (sum, purchase) => sum + purchase.total);

  String get _periodLabel {
    final d = _selectedDate;
    switch (_filterIndex) {
      case 0:
        return '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';
      case 1:
        const months = [
          'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
          'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
        ];
        return '${months[d.month - 1]} ${d.year}';
      case 2:
        return '${d.year}';
      case 3:
        return 'All Time';
      default:
        return '';
    }
  }

  void _goBack() {
    if (_filterIndex == 3) return;
    setState(() {
      switch (_filterIndex) {
        case 0:
          _selectedDate = _selectedDate.subtract(const Duration(days: 1));
          break;
        case 1:
          _selectedDate = DateTime(
            _selectedDate.month == 1
                ? _selectedDate.year - 1
                : _selectedDate.year,
            _selectedDate.month == 1 ? 12 : _selectedDate.month - 1,
          );
          break;
        case 2:
          _selectedDate = DateTime(_selectedDate.year - 1);
          break;
      }
    });
  }

  void _goForward() {
    if (_filterIndex == 3) return;
    final now = DateTime.now();
    setState(() {
      switch (_filterIndex) {
        case 0:
          final next = _selectedDate.add(const Duration(days: 1));
          if (!next.isAfter(now)) _selectedDate = next;
          break;
        case 1:
          final nextMonth = _selectedDate.month == 12
              ? DateTime(_selectedDate.year + 1, 1)
              : DateTime(_selectedDate.year, _selectedDate.month + 1);
          if (!nextMonth.isAfter(now)) _selectedDate = nextMonth;
          break;
        case 2:
          if (_selectedDate.year < now.year) {
            _selectedDate = DateTime(_selectedDate.year + 1);
          }
          break;
      }
    });
  }

  Future<void> _exportPurchasePdf() async {
    final purchases = _filteredPurchases;
    final periodType = switch (_filterIndex) {
      0 => 'Daily',
      1 => 'Monthly',
      2 => 'Yearly',
      _ => 'All Time',
    };
    final bytes = await _buildPurchasePdf(
      purchases: purchases,
      periodLabel: _periodLabel,
      periodType: periodType,
      paymentLabel: _paymentFilter?.label ?? 'All',
      total: _filteredTotal,
    );
    final safePeriod = _periodLabel.replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '_');
    await Printing.sharePdf(
      bytes: bytes,
      filename: 'purchase_${safePeriod.toLowerCase()}.pdf',
    );
  }

  Future<void> _exportPurchaseInvoicePdf(_PurchaseInvoiceGroup group) async {
    final bytes = await _buildPurchaseInvoicePdf(
      invoiceId: group.invoiceId,
      purchases: group.items,
    );
    final fileName =
        '${group.invoiceId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_')}.pdf';
    await Printing.sharePdf(bytes: bytes, filename: fileName);
  }

  Future<Uint8List> _buildPurchaseInvoicePdf({
    required String invoiceId,
    required List<PurchaseItem> purchases,
  }) async {
    final first = purchases.first;
    final total =
        purchases.fold<double>(0, (sum, purchase) => sum + purchase.total);
    final doc = pw.Document();

    doc.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(32),
        build: (context) {
          return pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Text(
                'Purchase Invoice',
                style: pw.TextStyle(
                  fontSize: 24,
                  fontWeight: pw.FontWeight.bold,
                ),
              ),
              pw.SizedBox(height: 14),
              _purchasePdfInfoRow('Invoice No.', invoiceId),
              _purchasePdfInfoRow('Dealer',
                  first.dealer.trim().isEmpty ? '-' : first.dealer.trim()),
              _purchasePdfInfoRow('Date', _purchasePdfDate(first.dateTime)),
              _purchasePdfInfoRow('Payment', first.paymentMode.label),
              pw.SizedBox(height: 18),
              pw.Table(
                border: pw.TableBorder.all(width: 0.4),
                columnWidths: const {
                  0: pw.FlexColumnWidth(),
                  1: pw.FixedColumnWidth(80),
                  2: pw.FixedColumnWidth(55),
                  3: pw.FixedColumnWidth(90),
                },
                children: [
                  _purchasePdfRow(
                    ['Item', 'Price', 'Qty', 'Total'],
                    isHeader: true,
                  ),
                  ...purchases.map(
                    (purchase) => _purchasePdfRow([
                      purchase.itemName,
                      money(purchase.unitPrice),
                      _formatQuantity(purchase.quantity),
                      money(purchase.total),
                    ]),
                  ),
                ],
              ),
              pw.Divider(height: 28),
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text(
                    'Total',
                    style: pw.TextStyle(
                      fontSize: 18,
                      fontWeight: pw.FontWeight.bold,
                    ),
                  ),
                  pw.Text(
                    money(total),
                    style: pw.TextStyle(
                      fontSize: 18,
                      fontWeight: pw.FontWeight.bold,
                    ),
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );

    return doc.save();
  }

  Future<Uint8List> _buildPurchasePdf({
    required List<PurchaseItem> purchases,
    required String periodLabel,
    required String periodType,
    required String paymentLabel,
    required double total,
  }) async {
    final doc = pw.Document();
    doc.addPage(
      pw.MultiPage(
        maxPages: 1000,
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(28),
        build: (context) => [
          pw.Text(
            '$periodType Purchase Report',
            style: pw.TextStyle(
              fontSize: 22,
              fontWeight: pw.FontWeight.bold,
            ),
          ),
          pw.SizedBox(height: 8),
          pw.Text('Period: $periodLabel'),
          pw.Text('Payment: $paymentLabel'),
          pw.SizedBox(height: 14),
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text('Items: ${purchases.length}'),
              pw.Text(
                'Total: ${money(total)}',
                style: pw.TextStyle(fontWeight: pw.FontWeight.bold),
              ),
            ],
          ),
          pw.Divider(height: 24),
          if (purchases.isEmpty)
            pw.Text('No purchases for this period.')
          else
            pw.Table(
              border: pw.TableBorder.all(width: 0.4),
              columnWidths: const {
                0: pw.FixedColumnWidth(54),
                1: pw.FlexColumnWidth(1.2),
                2: pw.FlexColumnWidth(1),
                3: pw.FixedColumnWidth(58),
                4: pw.FixedColumnWidth(42),
                5: pw.FixedColumnWidth(52),
                6: pw.FixedColumnWidth(62),
              },
              children: [
                _purchasePdfRow(
                  ['Date', 'Item', 'Dealer', 'Price', 'Qty', 'Mode', 'Total'],
                  isHeader: true,
                ),
                ...purchases.map(
                  (purchase) => _purchasePdfRow([
                    _purchasePdfDate(purchase.dateTime),
                    purchase.itemName,
                    purchase.dealer.isEmpty ? '-' : purchase.dealer,
                    money(purchase.unitPrice),
                    _formatQuantity(purchase.quantity),
                    purchase.paymentMode.label,
                    money(purchase.total),
                  ]),
                ),
              ],
            ),
        ],
      ),
    );
    return doc.save();
  }

  pw.TableRow _purchasePdfRow(List<String> values, {bool isHeader = false}) {
    return pw.TableRow(
      decoration: isHeader
          ? const pw.BoxDecoration(color: PdfColor.fromInt(0xffeeeeee))
          : null,
      children: values.map((value) {
        return pw.Padding(
          padding: const pw.EdgeInsets.all(5),
          child: pw.Text(
            value,
            style: pw.TextStyle(
              fontSize: 9,
              fontWeight: isHeader ? pw.FontWeight.bold : pw.FontWeight.normal,
            ),
          ),
        );
      }).toList(),
    );
  }

  pw.Widget _purchasePdfInfoRow(String label, String value) {
    return pw.Padding(
      padding: const pw.EdgeInsets.only(bottom: 8),
      child: pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.SizedBox(
            width: 90,
            child: pw.Text(
              label,
              style: pw.TextStyle(fontWeight: pw.FontWeight.bold),
            ),
          ),
          pw.Expanded(child: pw.Text(value)),
        ],
      ),
    );
  }

  String _purchasePdfDate(DateTime date) {
    return '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year}';
  }

  @override
  Widget build(BuildContext context) {
    final sorted = [..._filteredPurchases]
      ..sort((a, b) => b.dateTime.compareTo(a.dateTime));
    final groups = _groupedInvoices;
    final totalSpend = _filteredTotal;
    final cashSpend = _filteredCashTotal;
    final onlineSpend = totalSpend - cashSpend;
    final primary = Theme.of(context).colorScheme.primary;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _Header(
          title: 'Purchases',
          subtitle: 'Track items, dealers, quantity, payment, and timing.',
        ),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: widget.onAddPurchase,
          icon: const Icon(Icons.add_shopping_cart),
          label: const Text('Add Purchase'),
          style: FilledButton.styleFrom(padding: const EdgeInsets.all(16)),
        ),
        const SizedBox(height: 16),
        Container(
          decoration: BoxDecoration(
            color: Colors.grey.shade100,
            borderRadius: BorderRadius.circular(12),
          ),
          padding: const EdgeInsets.all(4),
          child: Row(
            children: ['Daily', 'Monthly', 'Yearly', 'All Time'].asMap().entries.map((e) {
              final selected = _filterIndex == e.key;
              return Expanded(
                child: GestureDetector(
                  onTap: () => setState(() {
                    _filterIndex = e.key;
                    _selectedDate = DateTime.now();
                  }),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    decoration: BoxDecoration(
                      color: selected ? primary : Colors.transparent,
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: Text(
                      e.value,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 11,
                        color:
                            selected ? Colors.white : _mutedTextColor(context),
                      ),
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ),
        const SizedBox(height: 12),
        if (_filterIndex != 3)
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          decoration: BoxDecoration(
            color: _cardColor(context),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: _isDarkMode(context)
                  ? Colors.white.withValues(alpha: 0.08)
                  : Colors.grey.shade200,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              IconButton(
                icon: const Icon(Icons.chevron_left),
                onPressed: _goBack,
                color: primary,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(),
              ),
              Text(
                _periodLabel,
                style:
                    const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
              ),
              IconButton(
                icon: const Icon(Icons.chevron_right),
                onPressed: _goForward,
                color: primary,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        SegmentedButton<PaymentMode?>(
          segments: const [
            ButtonSegment(
              value: null,
              icon: Icon(Icons.receipt_long_outlined),
              label: Text('All'),
            ),
            ButtonSegment(
              value: PaymentMode.cash,
              icon: Icon(Icons.payments_outlined),
              label: Text('Cash'),
            ),
            ButtonSegment(
              value: PaymentMode.online,
              icon: Icon(Icons.account_balance_wallet_outlined),
              label: Text('Online'),
            ),
          ],
          selected: {_paymentFilter},
          onSelectionChanged: (selection) =>
              setState(() => _paymentFilter = selection.first),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: _exportPurchasePdf,
          icon: const Icon(Icons.picture_as_pdf_outlined),
          label: const Text('Export PDF'),
        ),
        const SizedBox(height: 16),
        _MetricGrid(
          metrics: [
            _Metric(
              'Total Purchase',
              money(totalSpend),
              Icons.shopping_bag,
              const Color(0xffbe185d),
            ),
            _Metric(
              'Invoices',
              groups.length.toString(),
              Icons.receipt_long_outlined,
              const Color(0xff2563eb),
            ),
            _Metric(
              'Cash',
              money(cashSpend),
              Icons.payments_outlined,
              const Color(0xff059669),
            ),
            _Metric(
              'Online',
              money(onlineSpend),
              Icons.account_balance_wallet_outlined,
              const Color(0xff7c3aed),
            ),
          ],
        ),
        const SizedBox(height: 24),
        Row(
          children: [
            const _SectionTitle('Purchase History'),
            const Spacer(),
            Text(
              '${groups.length} invoice${groups.length == 1 ? '' : 's'} (${sorted.length} item${sorted.length == 1 ? '' : 's'})',
              style: TextStyle(color: Colors.grey.shade500, fontSize: 13),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (groups.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 32),
            child: Center(
              child: Column(
                children: [
                  Icon(Icons.shopping_bag_outlined,
                      size: 48, color: Colors.grey.shade300),
                  const SizedBox(height: 12),
                  Text(
                    'No purchases added yet.',
                    style: TextStyle(color: Colors.grey.shade500),
                  ),
                ],
              ),
            ),
          )
        else
          ...groups.map(
            (group) => _PurchaseInvoiceTile(
              key: ValueKey(group.invoiceId),
              group: group,
              onEdit: () => widget.onEditPurchaseInvoice(group.invoiceId, group.items),
              onDelete: () => widget.onDeletePurchaseInvoice(group.invoiceId, group.items.length),
              onExportPdf: () => _exportPurchaseInvoicePdf(group),
            ),
          ),
      ],
    );
  }
}

class _PurchaseInvoiceTile extends StatefulWidget {
  const _PurchaseInvoiceTile({
    super.key,
    required this.group,
    required this.onEdit,
    required this.onDelete,
    required this.onExportPdf,
  });

  final _PurchaseInvoiceGroup group;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final VoidCallback onExportPdf;

  @override
  State<_PurchaseInvoiceTile> createState() => _PurchaseInvoiceTileState();
}

class _PurchaseInvoiceTileState extends State<_PurchaseInvoiceTile> {
  bool _isExpanded = false;

  @override
  Widget build(BuildContext context) {
    final group = widget.group;
    final date =
        '${group.dateTime.day.toString().padLeft(2, '0')}/${group.dateTime.month.toString().padLeft(2, '0')}/${group.dateTime.year}';
    final time = TimeOfDay.fromDateTime(group.dateTime).format(context);
    final isDark = _isDarkMode(context);
    const accentPink = Color(0xffbe185d);
    final cardBackground = _cardColor(context);
    final borderColor = isDark
        ? Colors.white.withValues(alpha: 0.08)
        : Colors.grey.shade200;

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        decoration: BoxDecoration(
          color: cardBackground,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: _isExpanded ? accentPink.withOpacity(0.5) : borderColor,
            width: _isExpanded ? 1.5 : 1.0,
          ),
          boxShadow: [
            BoxShadow(
              color: _isExpanded
                  ? accentPink.withOpacity(0.08)
                  : _softShadowColor(context),
              blurRadius: _isExpanded ? 14 : 10,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(18),
            onTap: () => setState(() => _isExpanded = !_isExpanded),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Main Header Row (Always Visible)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      // Invoice Icon Badge
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            colors: [
                              accentPink.withOpacity(0.18),
                              accentPink.withOpacity(0.08),
                            ],
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                          ),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: const Icon(
                          Icons.receipt_long_rounded,
                          color: accentPink,
                          size: 24,
                        ),
                      ),
                      const SizedBox(width: 12),

                      // Middle: Invoice ID, Dealer & Items Count
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              crossAxisAlignment: WrapCrossAlignment.center,
                              spacing: 6,
                              runSpacing: 2,
                              children: [
                                Text(
                                  'Invoice #${group.invoiceId}',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w800,
                                    fontSize: 14.5,
                                    letterSpacing: -0.2,
                                  ),
                                ),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: accentPink.withOpacity(0.12),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    '${group.items.length} ${group.items.length == 1 ? "item" : "items"}',
                                    style: const TextStyle(
                                      color: accentPink,
                                      fontSize: 10,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 3),
                            Text(
                              group.dealer.isEmpty ? 'General Dealer' : group.dealer,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: _mutedTextColor(context),
                                fontSize: 12.5,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '$date \u2022 $time \u2022 ${group.paymentMode.label}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: _mutedTextColor(context).withOpacity(0.8),
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),

                      // Right: Total Amount & Chevron
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            money(group.total),
                            style: const TextStyle(
                              fontWeight: FontWeight.w900,
                              fontSize: 16.5,
                              color: accentPink,
                              letterSpacing: -0.3,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                _isExpanded ? 'Hide' : 'View',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                  color: _isExpanded ? accentPink : _mutedTextColor(context),
                                ),
                              ),
                              Icon(
                                _isExpanded
                                    ? Icons.keyboard_arrow_up_rounded
                                    : Icons.keyboard_arrow_down_rounded,
                                size: 18,
                                color: _isExpanded ? accentPink : _mutedTextColor(context),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ],
                  ),

                  // Expanded Products Breakdown
                  if (_isExpanded) ...[
                    const SizedBox(height: 14),
                    Divider(height: 1, color: borderColor),
                    const SizedBox(height: 10),

                    // Products Table Header
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                      child: Row(
                        children: [
                          Expanded(
                            flex: 5,
                            child: Text(
                              'PRODUCT',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w800,
                                color: _mutedTextColor(context),
                                letterSpacing: 0.5,
                              ),
                            ),
                          ),
                          Expanded(
                            flex: 2,
                            child: Text(
                              'QTY',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w800,
                                color: _mutedTextColor(context),
                                letterSpacing: 0.5,
                              ),
                            ),
                          ),
                          Expanded(
                            flex: 3,
                            child: Text(
                              'RATE',
                              textAlign: TextAlign.right,
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w800,
                                color: _mutedTextColor(context),
                                letterSpacing: 0.5,
                              ),
                            ),
                          ),
                          Expanded(
                            flex: 3,
                            child: Text(
                              'TOTAL',
                              textAlign: TextAlign.right,
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w800,
                                color: _mutedTextColor(context),
                                letterSpacing: 0.5,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 4),

                    // Products List
                    Container(
                      decoration: BoxDecoration(
                        color: isDark
                            ? Colors.black.withOpacity(0.2)
                            : const Color(0xffF8FAFC),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: borderColor),
                      ),
                      child: ListView.separated(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        itemCount: group.items.length,
                        separatorBuilder: (_, __) => Divider(height: 10, color: borderColor),
                        itemBuilder: (context, index) {
                          final item = group.items[index];
                          return Row(
                            children: [
                              Expanded(
                                flex: 5,
                                child: Text(
                                  item.itemName,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 13,
                                  ),
                                ),
                              ),
                              Expanded(
                                flex: 2,
                                child: Text(
                                  _formatQuantity(item.quantity),
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: _mutedTextColor(context),
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              Expanded(
                                flex: 3,
                                child: Text(
                                  money(item.unitPrice),
                                  textAlign: TextAlign.right,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: _mutedTextColor(context),
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              Expanded(
                                flex: 3,
                                child: Text(
                                  money(item.total),
                                  textAlign: TextAlign.right,
                                  style: const TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                            ],
                          );
                        },
                      ),
                    ),

                    const SizedBox(height: 12),

                    // Action Buttons Row (PDF, Edit, Delete)
                    Row(
                      children: [
                        // PDF Button
                        OutlinedButton.icon(
                          onPressed: widget.onExportPdf,
                          icon: const Icon(Icons.picture_as_pdf_outlined, size: 16),
                          label: const Text('PDF'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.red.shade700,
                            side: BorderSide(color: Colors.red.shade200),
                            visualDensity: VisualDensity.compact,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          ),
                        ),
                        const Spacer(),

                        // Edit Button
                        OutlinedButton.icon(
                          onPressed: widget.onEdit,
                          icon: const Icon(Icons.edit_outlined, size: 16),
                          label: const Text('Edit Bill'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: const Color(0xff18181B),
                            side: const BorderSide(color: Color(0xffBAE6FD)),
                            visualDensity: VisualDensity.compact,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          ),
                        ),
                        const SizedBox(width: 8),

                        // Delete Button
                        OutlinedButton.icon(
                          onPressed: widget.onDelete,
                          icon: const Icon(Icons.delete_outline_rounded, size: 16),
                          label: const Text('Delete'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.red.shade700,
                            side: BorderSide(color: Colors.red.shade200),
                            visualDensity: VisualDensity.compact,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

String _formatQuantity(double quantity) {
  return quantity % 1 == 0 ? quantity.toStringAsFixed(0) : quantity.toString();
}

class _InvestmentsPage extends StatefulWidget {
  const _InvestmentsPage({
    required this.investments,
    required this.onAddInvestment,
    required this.onEditInvestment,
    required this.onDeleteInvestment,
  });

  final List<InvestmentTransaction> investments;
  final VoidCallback onAddInvestment;
  final ValueChanged<InvestmentTransaction> onEditInvestment;
  final ValueChanged<InvestmentTransaction> onDeleteInvestment;

  @override
  State<_InvestmentsPage> createState() => _InvestmentsPageState();
}

class _InvestmentsPageState extends State<_InvestmentsPage> {
  int _filterIndex = 3; // 0: Daily, 1: Monthly, 2: Yearly, 3: All Time
  InvestmentType? _typeFilter;
  PaymentMode? _paymentFilter;
  DateTime _selectedDate = DateTime.now();

  List<InvestmentTransaction> get _filteredInvestments {
    final now = _selectedDate;
    return widget.investments.where((item) {
      if (_typeFilter != null && item.type != _typeFilter) {
        return false;
      }
      if (_paymentFilter != null && item.paymentMode != _paymentFilter) {
        return false;
      }

      final date = item.dateTime;
      switch (_filterIndex) {
        case 0:
          return date.year == now.year &&
              date.month == now.month &&
              date.day == now.day;
        case 1:
          return date.year == now.year && date.month == now.month;
        case 2:
          return date.year == now.year;
        case 3:
          return true;
        default:
          return true;
      }
    }).toList()
      ..sort((a, b) => b.dateTime.compareTo(a.dateTime));
  }

  double get _totalCredit => _filteredInvestments
      .where((e) => e.type == InvestmentType.credit)
      .fold(0.0, (sum, e) => sum + e.amount);

  double get _totalDebit => _filteredInvestments
      .where((e) => e.type == InvestmentType.debit)
      .fold(0.0, (sum, e) => sum + e.amount);

  double get _netBalance => _totalCredit - _totalDebit;

  double get _creditCash => _filteredInvestments
      .where((e) =>
          e.type == InvestmentType.credit && e.paymentMode == PaymentMode.cash)
      .fold(0.0, (sum, e) => sum + e.amount);

  double get _creditOnline => _filteredInvestments
      .where((e) =>
          e.type == InvestmentType.credit && e.paymentMode == PaymentMode.online)
      .fold(0.0, (sum, e) => sum + e.amount);

  double get _debitCash => _filteredInvestments
      .where((e) =>
          e.type == InvestmentType.debit && e.paymentMode == PaymentMode.cash)
      .fold(0.0, (sum, e) => sum + e.amount);

  double get _debitOnline => _filteredInvestments
      .where((e) =>
          e.type == InvestmentType.debit && e.paymentMode == PaymentMode.online)
      .fold(0.0, (sum, e) => sum + e.amount);

  String get _periodLabel {
    final d = _selectedDate;
    switch (_filterIndex) {
      case 0:
        return '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';
      case 1:
        const months = [
          'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
          'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
        ];
        return '${months[d.month - 1]} ${d.year}';
      case 2:
        return '${d.year}';
      case 3:
        return 'All Time';
      default:
        return '';
    }
  }

  void _goBack() {
    if (_filterIndex == 3) return;
    setState(() {
      switch (_filterIndex) {
        case 0:
          _selectedDate = _selectedDate.subtract(const Duration(days: 1));
          break;
        case 1:
          _selectedDate = DateTime(
            _selectedDate.month == 1
                ? _selectedDate.year - 1
                : _selectedDate.year,
            _selectedDate.month == 1 ? 12 : _selectedDate.month - 1,
          );
          break;
        case 2:
          _selectedDate = DateTime(_selectedDate.year - 1);
          break;
      }
    });
  }

  void _goForward() {
    if (_filterIndex == 3) return;
    final now = DateTime.now();
    setState(() {
      switch (_filterIndex) {
        case 0:
          final next = _selectedDate.add(const Duration(days: 1));
          if (!next.isAfter(now)) _selectedDate = next;
          break;
        case 1:
          final nextMonth = _selectedDate.month == 12
              ? DateTime(_selectedDate.year + 1, 1)
              : DateTime(_selectedDate.year, _selectedDate.month + 1);
          if (!nextMonth.isAfter(now)) _selectedDate = nextMonth;
          break;
        case 2:
          if (_selectedDate.year < now.year) {
            _selectedDate = DateTime(_selectedDate.year + 1);
          }
          break;
      }
    });
  }

  Future<void> _exportInvestmentPdf() async {
    final list = _filteredInvestments;
    final periodType = switch (_filterIndex) {
      0 => 'Daily',
      1 => 'Monthly',
      2 => 'Yearly',
      _ => 'All Time',
    };
    final typeLabel = switch (_typeFilter) {
      InvestmentType.credit => 'Credit (Invest) Only',
      InvestmentType.debit => 'Debit Only',
      _ => 'All Types',
    };
    final paymentLabel = _paymentFilter?.label ?? 'All';

    final doc = pw.Document();
    doc.addPage(
      pw.MultiPage(
        maxPages: 1000,
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(28),
        build: (context) => [
          pw.Text(
            '$periodType Investment Statement',
            style: pw.TextStyle(
              fontSize: 22,
              fontWeight: pw.FontWeight.bold,
            ),
          ),
          pw.SizedBox(height: 6),
          pw.Text(
              'Period: $_periodLabel | Filter: $typeLabel | Payment: $paymentLabel'),
          pw.SizedBox(height: 14),
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text('Total Credit (Invest): ${money(_totalCredit)}',
                  style: pw.TextStyle(
                      fontWeight: pw.FontWeight.bold,
                      color: const PdfColor.fromInt(0xff059669))),
              pw.Text('Total Debit: ${money(_totalDebit)}',
                  style: pw.TextStyle(
                      fontWeight: pw.FontWeight.bold,
                      color: const PdfColor.fromInt(0xffdc2626))),
              pw.Text('Net Balance: ${money(_netBalance)}',
                  style: pw.TextStyle(
                      fontWeight: pw.FontWeight.bold,
                      color: const PdfColor.fromInt(0xff2563eb))),
            ],
          ),
          pw.Divider(height: 20),
          if (list.isEmpty)
            pw.Text('No investment transactions for this period.')
          else
            pw.Table(
              border: pw.TableBorder.all(width: 0.4),
              columnWidths: const {
                0: pw.FixedColumnWidth(65),
                1: pw.FlexColumnWidth(1.2),
                2: pw.FixedColumnWidth(65),
                3: pw.FixedColumnWidth(55),
                4: pw.FixedColumnWidth(75),
                5: pw.FlexColumnWidth(1),
              },
              children: [
                pw.TableRow(
                  decoration: const pw.BoxDecoration(
                      color: PdfColor.fromInt(0xffeeeeee)),
                  children: [
                    'Date',
                    'Title / Reason',
                    'Type',
                    'Mode',
                    'Amount',
                    'Note'
                  ].map((v) {
                    return pw.Padding(
                      padding: const pw.EdgeInsets.all(5),
                      child: pw.Text(v,
                          style: pw.TextStyle(
                              fontSize: 9, fontWeight: pw.FontWeight.bold)),
                    );
                  }).toList(),
                ),
                ...list.map(
                  (item) => pw.TableRow(
                    children: [
                      '${item.dateTime.day.toString().padLeft(2, '0')}/${item.dateTime.month.toString().padLeft(2, '0')}/${item.dateTime.year}',
                      item.title,
                      item.type.shortLabel,
                      item.paymentMode.label,
                      '${item.type == InvestmentType.credit ? '+' : '-'} ${money(item.amount)}',
                      item.note.isEmpty ? '-' : item.note,
                    ].map((val) {
                      return pw.Padding(
                        padding: const pw.EdgeInsets.all(5),
                        child: pw.Text(val,
                            style: const pw.TextStyle(fontSize: 8.5)),
                      );
                    }).toList(),
                  ),
                ),
              ],
            ),
        ],
      ),
    );

    final bytes = await doc.save();
    final safePeriod = _periodLabel.replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '_');
    await Printing.sharePdf(
      bytes: bytes,
      filename: 'investment_statement_${safePeriod.toLowerCase()}.pdf',
    );
  }

  @override
  Widget build(BuildContext context) {
    final sorted = _filteredInvestments;
    final primary = Theme.of(context).colorScheme.primary;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _Header(
          title: 'Investments',
          subtitle: 'Manage Credit (Invest) & Debit independently.',
        ),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: widget.onAddInvestment,
          icon: const Icon(Icons.add_card_rounded),
          label: const Text('Add Investment / Debit Entry'),
          style: FilledButton.styleFrom(
            padding: const EdgeInsets.all(16),
            backgroundColor: const Color(0xff059669),
          ),
        ),
        const SizedBox(height: 16),
        Container(
          decoration: BoxDecoration(
            color: Colors.grey.shade100,
            borderRadius: BorderRadius.circular(12),
          ),
          padding: const EdgeInsets.all(4),
          child: Row(
            children: ['Daily', 'Monthly', 'Yearly', 'All Time']
                .asMap()
                .entries
                .map((e) {
              final selected = _filterIndex == e.key;
              return Expanded(
                child: GestureDetector(
                  onTap: () => setState(() {
                    _filterIndex = e.key;
                    _selectedDate = DateTime.now();
                  }),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    decoration: BoxDecoration(
                      color: selected ? primary : Colors.transparent,
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: Text(
                      e.value,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 11,
                        color:
                            selected ? Colors.white : _mutedTextColor(context),
                      ),
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ),
        const SizedBox(height: 12),
        if (_filterIndex != 3)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            decoration: BoxDecoration(
              color: _cardColor(context),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: _isDarkMode(context)
                    ? Colors.white.withValues(alpha: 0.08)
                    : Colors.grey.shade200,
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                IconButton(
                  icon: const Icon(Icons.chevron_left),
                  onPressed: _goBack,
                  color: primary,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                ),
                Text(
                  _periodLabel,
                  style: const TextStyle(
                      fontWeight: FontWeight.bold, fontSize: 15),
                ),
                IconButton(
                  icon: const Icon(Icons.chevron_right),
                  onPressed: _goForward,
                  color: primary,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                ),
              ],
            ),
          ),
        const SizedBox(height: 14),
        SegmentedButton<InvestmentType?>(
          segments: const [
            ButtonSegment(
              value: null,
              icon: Icon(Icons.swap_horiz_rounded),
              label: Text('All'),
            ),
            ButtonSegment(
              value: InvestmentType.credit,
              icon: Icon(Icons.south_west_rounded, color: Color(0xff059669)),
              label: Text('Credit (Invest)'),
            ),
            ButtonSegment(
              value: InvestmentType.debit,
              icon: Icon(Icons.north_east_rounded, color: Color(0xffdc2626)),
              label: Text('Debit'),
            ),
          ],
          selected: {_typeFilter},
          onSelectionChanged: (selection) =>
              setState(() => _typeFilter = selection.first),
        ),
        const SizedBox(height: 10),
        SegmentedButton<PaymentMode?>(
          segments: const [
            ButtonSegment(
              value: null,
              icon: Icon(Icons.receipt_long_outlined),
              label: Text('All Modes'),
            ),
            ButtonSegment(
              value: PaymentMode.cash,
              icon: Icon(Icons.payments_outlined),
              label: Text('Cash'),
            ),
            ButtonSegment(
              value: PaymentMode.online,
              icon: Icon(Icons.account_balance_wallet_outlined),
              label: Text('Online'),
            ),
          ],
          selected: {_paymentFilter},
          onSelectionChanged: (selection) =>
              setState(() => _paymentFilter = selection.first),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: _exportInvestmentPdf,
          icon: const Icon(Icons.picture_as_pdf_outlined),
          label: const Text('Export Statement PDF'),
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xff6366f1),
          ),
        ),
        const SizedBox(height: 16),
        _MetricGrid(
          metrics: [
            _Metric(
              'Total Invested',
              money(_totalCredit),
              Icons.trending_up_rounded,
              const Color(0xff059669),
            ),
            _Metric(
              'Total Debited',
              money(_totalDebit),
              Icons.trending_down_rounded,
              const Color(0xffdc2626),
            ),
            _Metric(
              'Net Balance',
              money(_netBalance),
              Icons.account_balance_wallet_rounded,
              _netBalance >= 0
                  ? const Color(0xff2563eb)
                  : const Color(0xffdc2626),
            ),
            _Metric(
              'Entries',
              sorted.length.toString(),
              Icons.receipt_long_outlined,
              const Color(0xff7c3aed),
            ),
          ],
        ),
        const SizedBox(height: 24),
        Row(
          children: [
            const _SectionTitle('Investment History'),
            const Spacer(),
            Text(
              '${sorted.length} transaction${sorted.length == 1 ? '' : 's'}',
              style: TextStyle(color: Colors.grey.shade500, fontSize: 13),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (sorted.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 32),
            child: Center(
              child: Column(
                children: [
                  Icon(Icons.account_balance_wallet_outlined,
                      size: 48, color: Colors.grey.shade300),
                  const SizedBox(height: 12),
                  Text(
                    'No investment or debit transactions found.',
                    style: TextStyle(color: Colors.grey.shade500),
                  ),
                ],
              ),
            ),
          )
        else
          ...sorted.map(
            (item) => _InvestmentTile(
              transaction: item,
              onEdit: () => widget.onEditInvestment(item),
              onDelete: () => widget.onDeleteInvestment(item),
            ),
          ),
      ],
    );
  }
}

class _InvestmentTile extends StatelessWidget {
  const _InvestmentTile({
    required this.transaction,
    required this.onEdit,
    required this.onDelete,
  });

  final InvestmentTransaction transaction;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final isCredit = transaction.type == InvestmentType.credit;
    final badgeColor =
        isCredit ? const Color(0xff059669) : const Color(0xffdc2626);
    final date =
        '${transaction.dateTime.day.toString().padLeft(2, '0')}/${transaction.dateTime.month.toString().padLeft(2, '0')}/${transaction.dateTime.year}';
    final time = TimeOfDay.fromDateTime(transaction.dateTime).format(context);

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Container(
        decoration: BoxDecoration(
          color: _cardColor(context),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: _isDarkMode(context)
                ? Colors.white.withValues(alpha: 0.08)
                : Colors.grey.shade200,
          ),
          boxShadow: [
            BoxShadow(
              color: _softShadowColor(context),
              blurRadius: 10,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: badgeColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  isCredit
                      ? Icons.south_west_rounded
                      : Icons.north_east_rounded,
                  color: badgeColor,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(
                            transaction.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 16,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '${isCredit ? '+' : '-'} ${money(transaction.amount)}',
                          style: TextStyle(
                            fontWeight: FontWeight.w900,
                            fontSize: 16,
                            color: badgeColor,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                            color: badgeColor.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            transaction.type.label,
                            style: TextStyle(
                              color: badgeColor,
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        Text(
                          '$date $time \u2022 ${transaction.paymentMode.label}',
                          style: TextStyle(
                            color: _mutedTextColor(context),
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                    if (transaction.note.trim().isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        'Note: ${transaction.note.trim()}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: _mutedTextColor(context),
                          fontSize: 12,
                          fontStyle: FontStyle.italic,
                        ),
                      ),
                    ],
                    const SizedBox(height: 6),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        IconButton(
                          tooltip: 'Edit transaction',
                          icon: const Icon(Icons.edit_outlined),
                          onPressed: onEdit,
                          visualDensity: VisualDensity.compact,
                        ),
                        IconButton(
                          tooltip: 'Delete transaction',
                          icon: const Icon(Icons.delete_outline),
                          color: Colors.red,
                          onPressed: onDelete,
                          visualDensity: VisualDensity.compact,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ReportsPage extends StatefulWidget {
  const _ReportsPage({
    required this.customers,
    required this.bills,
    required this.onShareBill,
    required this.onExportBill,
  });

  final List<Customer> customers;
  final List<Bill> bills;
  final ValueChanged<Bill> onShareBill;
  final ValueChanged<Bill> onExportBill;

  @override
  State<_ReportsPage> createState() => _ReportsPageState();
}

class _ReportsPageState extends State<_ReportsPage> {
  // 0 = Daily, 1 = Monthly, 2 = Yearly
  int _filterIndex = 3; // default: All Time
  PaymentMode? _paymentFilter;

  // For daily: selected date; for monthly: selected month+year; for yearly: selected year
  DateTime _selectedDate = DateTime.now();

  List<Bill> get _filteredBills {
    final now = _selectedDate;
    return widget.bills.where((bill) {
      if (bill.isCancelled) return false;
      if (_paymentFilter != null && bill.paymentMode != _paymentFilter) {
        return false;
      }

      switch (_filterIndex) {
        case 0: // Daily
          return bill.date.year == now.year &&
              bill.date.month == now.month &&
              bill.date.day == now.day;
        case 1: // Monthly
          return bill.date.year == now.year && bill.date.month == now.month;
        case 2: // Yearly
          return bill.date.year == now.year;
        case 3: // All Time
          return true;
        default:
          return true;
      }
    }).toList()
      ..sort((a, b) => b.date.compareTo(a.date));
  }

  double get _filteredSales =>
      _filteredBills.fold(0.0, (sum, b) => sum + b.total);

  int get _filteredBillCount => _filteredBills.length;

  /// Returns customers sorted by total spend in the current period, highest first.
  List<MapEntry<String, double>> get _topCustomers {
    final totals = <String, double>{};
    for (final bill in _filteredBills) {
      totals[bill.customerName] = (totals[bill.customerName] ?? 0) + bill.total;
    }
    final sorted = totals.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return sorted;
  }

  Map<String, double> get _serviceTotals {
    final totals = <String, double>{};
    for (final bill in _filteredBills) {
      if (bill.services.isEmpty) continue;
      final fallbackPrice = bill.total / bill.services.length;
      for (final service in bill.services) {
        final price = bill.servicePrices[service] ?? fallbackPrice;
        totals[service] = (totals[service] ?? 0) + price;
      }
    }
    return totals;
  }

  String get _periodLabel {
    final d = _selectedDate;
    switch (_filterIndex) {
      case 0:
        return '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';
      case 1:
        const months = [
          'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
          'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
        ];
        return '${months[d.month - 1]} ${d.year}';
      case 2:
        return '${d.year}';
      case 3:
        return 'All Time';
      default:
        return '';
    }
  }

  void _goBack() {
    if (_filterIndex == 3) return;
    setState(() {
      switch (_filterIndex) {
        case 0:
          _selectedDate = _selectedDate.subtract(const Duration(days: 1));
          break;
        case 1:
          _selectedDate = DateTime(
              _selectedDate.month == 1
                  ? _selectedDate.year - 1
                  : _selectedDate.year,
              _selectedDate.month == 1 ? 12 : _selectedDate.month - 1);
          break;
        case 2:
          _selectedDate = DateTime(_selectedDate.year - 1);
          break;
      }
    });
  }

  void _goForward() {
    if (_filterIndex == 3) return;
    final now = DateTime.now();
    setState(() {
      switch (_filterIndex) {
        case 0:
          final next = _selectedDate.add(const Duration(days: 1));
          if (!next.isAfter(now)) _selectedDate = next;
          break;
        case 1:
          final nextMonth = _selectedDate.month == 12
              ? DateTime(_selectedDate.year + 1, 1)
              : DateTime(_selectedDate.year, _selectedDate.month + 1);
          if (!nextMonth.isAfter(now)) _selectedDate = nextMonth;
          break;
        case 2:
          if (_selectedDate.year < now.year) {
            _selectedDate = DateTime(_selectedDate.year + 1);
          }
          break;
      }
    });
  }

  bool _isExporting = false;

  String _safePdfText(String? input) {
    if (input == null || input.isEmpty) return '-';
    final sb = StringBuffer();
    for (final rune in input.runes) {
      if (rune == 0x20B9) {
        sb.write('Rs. ');
      } else if (rune == 0x2018 || rune == 0x2019) {
        sb.write("'");
      } else if (rune == 0x201C || rune == 0x201D) {
        sb.write('"');
      } else if (rune == 0x2013 || rune == 0x2014) {
        sb.write('-');
      } else if (rune == 0x2022) {
        sb.write('*');
      } else if (rune <= 255) {
        sb.writeCharCode(rune);
      } else {
        sb.write(' ');
      }
    }
    final res = sb.toString().trim();
    return res.isEmpty ? '-' : res;
  }

  String _safePdfCustomer(String? name, String billId) {
    final safe = _safePdfText(name);
    if (safe == '-' || safe.trim().isEmpty) {
      return 'Client #$billId';
    }
    return safe;
  }

  Future<void> _exportStatementPdf() async {
    if (_isExporting) return;
    setState(() => _isExporting = true);

    try {
      final bytes = await _buildStatementPdf(
        bills: _filteredBills,
        serviceTotals: _serviceTotals,
        periodLabel: _periodLabel,
        totalSales: _filteredSales,
        periodType: switch (_filterIndex) {
          0 => 'Daily',
          1 => 'Monthly',
          2 => 'Yearly',
          _ => 'All Time',
        },
        paymentLabel: _paymentFilter?.label ?? 'All',
      );
      final safePeriod = _periodLabel.replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '_');
      final fileName = 'statement_${safePeriod.toLowerCase()}.pdf';

      await Printing.sharePdf(bytes: bytes, filename: fileName);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to export PDF: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isExporting = false);
      }
    }
  }

  Future<Uint8List> _buildStatementPdf({
    required List<Bill> bills,
    required Map<String, double> serviceTotals,
    required String periodLabel,
    required double totalSales,
    required String periodType,
    required String paymentLabel,
  }) async {
    final doc = pw.Document();
    final sortedServiceTotals = serviceTotals.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    const billsPerPageFirst = 20;
    const billsPerPageSubsequent = 25;

    // Split bills into manageable pages so that large reports (500+ bills)
    // compile instantly without freezing the app or exceeding page layout limits.
    final billPages = <List<Bill>>[];
    if (bills.isEmpty) {
      billPages.add(<Bill>[]);
    } else {
      var start = 0;
      var isFirst = true;
      while (start < bills.length) {
        final pageSize = isFirst ? billsPerPageFirst : billsPerPageSubsequent;
        final end = (start + pageSize < bills.length) ? start + pageSize : bills.length;
        billPages.add(bills.sublist(start, end));
        start = end;
        isFirst = false;
      }
    }

    final totalPages = billPages.length + (sortedServiceTotals.isNotEmpty ? 1 : 0);

    for (var pageIdx = 0; pageIdx < billPages.length; pageIdx++) {
      final currentBills = billPages[pageIdx];
      final isFirstPage = pageIdx == 0;

      doc.addPage(
        pw.Page(
          pageFormat: PdfPageFormat.a4,
          margin: const pw.EdgeInsets.all(28),
          build: (context) {
            return pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                if (isFirstPage) ...[
                  pw.Text(
                    '$periodType Statement',
                    style: pw.TextStyle(
                      fontSize: 22,
                      fontWeight: pw.FontWeight.bold,
                    ),
                  ),
                  pw.SizedBox(height: 6),
                  pw.Text(
                    'Period: $periodLabel | Payment: $paymentLabel',
                    style: const pw.TextStyle(fontSize: 10),
                  ),
                  pw.SizedBox(height: 10),
                  pw.Row(
                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                    children: [
                      pw.Text(
                        'Total Bills: ${bills.length}',
                        style: pw.TextStyle(fontWeight: pw.FontWeight.bold),
                      ),
                      pw.Text(
                        'Total Sales: ${money(totalSales)}',
                        style: pw.TextStyle(
                          fontWeight: pw.FontWeight.bold,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                  pw.Divider(height: 16),
                  pw.Text(
                    'Transactions',
                    style: pw.TextStyle(
                      fontWeight: pw.FontWeight.bold,
                      fontSize: 13,
                    ),
                  ),
                  pw.SizedBox(height: 6),
                ] else ...[
                  pw.Row(
                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                    children: [
                      pw.Text(
                        '$periodType Statement (Continued)',
                        style: pw.TextStyle(
                          fontSize: 13,
                          fontWeight: pw.FontWeight.bold,
                        ),
                      ),
                      pw.Text(
                        'Period: $periodLabel',
                        style: const pw.TextStyle(fontSize: 10),
                      ),
                    ],
                  ),
                  pw.Divider(height: 12),
                ],

                if (currentBills.isEmpty)
                  pw.Expanded(
                    child: pw.Center(
                      child: pw.Text('No statement entries for this period.'),
                    ),
                  )
                else
                  pw.Expanded(
                    child: pw.TableHelper.fromTextArray(
                      border: pw.TableBorder.all(width: 0.4),
                      columnWidths: const {
                        0: pw.FixedColumnWidth(50),
                        1: pw.FixedColumnWidth(48),
                        2: pw.FlexColumnWidth(1.2),
                        3: pw.FlexColumnWidth(1.5),
                        4: pw.FixedColumnWidth(50),
                        5: pw.FixedColumnWidth(60),
                      },
                      headerDecoration: const pw.BoxDecoration(
                        color: PdfColor.fromInt(0xffeeeeee),
                      ),
                      headerStyle: pw.TextStyle(
                        fontSize: 9,
                        fontWeight: pw.FontWeight.bold,
                      ),
                      cellStyle: const pw.TextStyle(fontSize: 8.5),
                      cellPadding: const pw.EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 3.5,
                      ),
                      cellAlignments: const {
                        0: pw.Alignment.centerLeft,
                        1: pw.Alignment.centerLeft,
                        2: pw.Alignment.centerLeft,
                        3: pw.Alignment.centerLeft,
                        4: pw.Alignment.centerLeft,
                        5: pw.Alignment.centerRight,
                      },
                      headers: [
                        'Date',
                        'Bill',
                        'Customer',
                        'Services',
                        'Mode',
                        'Amount'
                      ],
                      data: currentBills.map((bill) => [
                        _pdfShortDate(bill.date),
                        bill.id,
                        _safePdfCustomer(bill.customerName, bill.id),
                        _safePdfText(bill.services.isEmpty ? '-' : bill.services.join(', ')),
                        bill.paymentMode.label,
                        money(bill.total),
                      ]).toList(),
                    ),
                  ),

                pw.SizedBox(height: 6),
                pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  children: [
                    pw.Text(
                      'Generated: ${_pdfShortDate(DateTime.now())}',
                      style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700),
                    ),
                    pw.Text(
                      'Page ${pageIdx + 1} of $totalPages',
                      style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700),
                    ),
                  ],
                ),
              ],
            );
          },
        ),
      );
    }

    if (sortedServiceTotals.isNotEmpty) {
      doc.addPage(
        pw.Page(
          pageFormat: PdfPageFormat.a4,
          margin: const pw.EdgeInsets.all(28),
          build: (context) {
            return pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text(
                  '$periodType Statement - Service-wise Summary',
                  style: pw.TextStyle(
                    fontSize: 18,
                    fontWeight: pw.FontWeight.bold,
                  ),
                ),
                pw.SizedBox(height: 4),
                pw.Text(
                  'Period: $periodLabel | Total Sales: ${money(totalSales)}',
                  style: const pw.TextStyle(fontSize: 10),
                ),
                pw.Divider(height: 16),
                pw.Expanded(
                  child: pw.TableHelper.fromTextArray(
                    border: pw.TableBorder.all(width: 0.4),
                    columnWidths: const {
                      0: pw.FlexColumnWidth(),
                      1: pw.FixedColumnWidth(100),
                    },
                    headerDecoration: const pw.BoxDecoration(
                      color: PdfColor.fromInt(0xffeeeeee),
                    ),
                    headerStyle: pw.TextStyle(
                      fontSize: 9.5,
                      fontWeight: pw.FontWeight.bold,
                    ),
                    cellStyle: const pw.TextStyle(fontSize: 9),
                    cellPadding: const pw.EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 4,
                    ),
                    cellAlignments: const {
                      0: pw.Alignment.centerLeft,
                      1: pw.Alignment.centerRight,
                    },
                    headers: ['Service Name', 'Total Revenue'],
                    data: sortedServiceTotals.map(
                      (entry) => [_safePdfText(entry.key), money(entry.value)],
                    ).toList(),
                  ),
                ),
                pw.SizedBox(height: 6),
                pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  children: [
                    pw.Text(
                      'Generated: ${_pdfShortDate(DateTime.now())}',
                      style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700),
                    ),
                    pw.Text(
                      'Page $totalPages of $totalPages',
                      style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700),
                    ),
                  ],
                ),
              ],
            );
          },
        ),
      );
    }

    return doc.save();
  }

  String _pdfShortDate(DateTime date) {
    return '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year}';
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _filteredBills;
    final primary = Theme.of(context).colorScheme.primary;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _Header(
            title: 'Reports', subtitle: 'Filter sales by day, month, or year.'),
        const SizedBox(height: 16),

        // â”€â”€ Filter tabs â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
        Container(
          decoration: BoxDecoration(
            color: Colors.grey.shade100,
            borderRadius: BorderRadius.circular(12),
          ),
          padding: const EdgeInsets.all(4),
          child: Row(
            children: ['Daily', 'Monthly', 'Yearly', 'All Time'].asMap().entries.map((e) {
              final selected = _filterIndex == e.key;
              return Expanded(
                child: GestureDetector(
                  onTap: () => setState(() {
                    _filterIndex = e.key;
                    _selectedDate = DateTime.now();
                  }),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    decoration: BoxDecoration(
                      color: selected ? primary : Colors.transparent,
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: Text(
                      e.value,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 11,
                        color:
                            selected ? Colors.white : _mutedTextColor(context),
                      ),
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ),
        const SizedBox(height: 12),

        // â”€â”€ Period navigator â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
        if (_filterIndex != 3)
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          decoration: BoxDecoration(
            color: _cardColor(context),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: _isDarkMode(context)
                  ? Colors.white.withOpacity(0.08)
                  : Colors.grey.shade200,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              IconButton(
                icon: const Icon(Icons.chevron_left),
                onPressed: _goBack,
                color: primary,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(),
              ),
              Text(
                _periodLabel,
                style:
                    const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
              ),
              IconButton(
                icon: const Icon(Icons.chevron_right),
                onPressed: _goForward,
                color: primary,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        // â”€â”€ Summary cards â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
        SegmentedButton<PaymentMode?>(
          segments: const [
            ButtonSegment(
              value: null,
              icon: Icon(Icons.receipt_long_outlined),
              label: Text('All'),
            ),
            ButtonSegment(
              value: PaymentMode.cash,
              icon: Icon(Icons.payments_outlined),
              label: Text('Cash'),
            ),
            ButtonSegment(
              value: PaymentMode.online,
              icon: Icon(Icons.account_balance_wallet_outlined),
              label: Text('Online'),
            ),
          ],
          selected: {_paymentFilter},
          onSelectionChanged: (selection) =>
              setState(() => _paymentFilter = selection.first),
        ),
        const SizedBox(height: 16),

        _MetricGrid(
          metrics: [
            _Metric(
              'Total Sales',
              money(_filteredSales),
              Icons.trending_up,
              const Color(0xff0f766e),
            ),
            _Metric(
              'Total Bills',
              _filteredBillCount.toString(),
              Icons.receipt_long_outlined,
              const Color(0xff7c3aed),
            ),
          ],
        ),
        const SizedBox(height: 24),

        _StatementSection(
          bills: filtered,
          serviceTotals: _serviceTotals,
          periodLabel: _periodLabel,
          totalSales: _filteredSales,
          onExportPdf: _exportStatementPdf,
          isExporting: _isExporting,
        ),
        const SizedBox(height: 24),

        // â”€â”€ Top customers (Monthly / Yearly only) â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
        if (_filterIndex != 0 && _topCustomers.isNotEmpty) ...[
          _TopCustomersSection(
            topCustomers: _topCustomers,
            periodLabel: _periodLabel,
          ),
          const SizedBox(height: 24),
        ],

        // â”€â”€ Bills list â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
        Row(
          children: [
            const _SectionTitle('Bills'),
            const Spacer(),
            Text(
              '${filtered.length} bill${filtered.length == 1 ? '' : 's'}',
              style: TextStyle(color: Colors.grey.shade500, fontSize: 13),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (filtered.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 32),
            child: Center(
              child: Column(
                children: [
                  Icon(Icons.receipt_long_outlined,
                      size: 48, color: Colors.grey.shade300),
                  const SizedBox(height: 12),
                  Text(
                    'No bills for $_periodLabel',
                    style: TextStyle(color: Colors.grey.shade500),
                  ),
                ],
              ),
            ),
          )
        else
          ...filtered.map(
            (bill) => _BillTileV2(
              bill: bill,
              onShare: () => widget.onShareBill(bill),
              onExportPdf: () => widget.onExportBill(bill),
            ),
          ),
      ],
    );
  }
}

class _StatementSection extends StatefulWidget {
  const _StatementSection({
    required this.bills,
    required this.serviceTotals,
    required this.periodLabel,
    required this.totalSales,
    required this.onExportPdf,
    this.isExporting = false,
  });

  final List<Bill> bills;
  final Map<String, double> serviceTotals;
  final String periodLabel;
  final double totalSales;
  final VoidCallback onExportPdf;
  final bool isExporting;

  @override
  State<_StatementSection> createState() => _StatementSectionState();
}

class _StatementSectionState extends State<_StatementSection> {
  bool _showAll = false;

  @override
  Widget build(BuildContext context) {
    final sortedServiceTotals = widget.serviceTotals.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    final displayBills = (_showAll || widget.bills.length <= 25)
        ? widget.bills
        : widget.bills.take(25).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const _SectionTitle('Statement'),
            const Spacer(),
            Text(
              widget.periodLabel,
              style: TextStyle(color: Colors.grey.shade500, fontSize: 13),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: _cardColor(context),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: _isDarkMode(context)
                  ? Colors.white.withValues(alpha: 0.08)
                  : Colors.grey.shade200,
            ),
          ),
          child: Column(
            children: [
              Row(
                children: [
                  const Icon(Icons.summarize_outlined, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      '${widget.bills.length} transaction${widget.bills.length == 1 ? '' : 's'}',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                  Text(
                    money(widget.totalSales),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.primary,
                      fontWeight: FontWeight.w900,
                      fontSize: 18,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: widget.isExporting ? null : widget.onExportPdf,
                  icon: widget.isExporting
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.picture_as_pdf_outlined),
                  label: Text(widget.isExporting ? 'Generating PDF...' : 'Export PDF'),
                ),
              ),
              const SizedBox(height: 12),
              if (widget.bills.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: Text(
                    'No statement entries for this period.',
                    style: TextStyle(color: _mutedTextColor(context)),
                  ),
                )
              else ...[
                ...displayBills.map((bill) => _StatementBillRow(bill: bill)),
                if (widget.bills.length > 25) ...[
                  const SizedBox(height: 6),
                  Center(
                    child: TextButton.icon(
                      onPressed: () => setState(() => _showAll = !_showAll),
                      icon: Icon(
                        _showAll ? Icons.expand_less : Icons.expand_more,
                        size: 18,
                      ),
                      label: Text(
                        _showAll
                            ? 'Show less'
                            : 'Show all ${widget.bills.length} transactions',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                ],
                if (sortedServiceTotals.isNotEmpty) ...[
                  const Divider(height: 24),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      'Service-wise total',
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  ...sortedServiceTotals.map(
                    (entry) => Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              entry.key,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          Text(
                            money(entry.value),
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _StatementBillRow extends StatelessWidget {
  const _StatementBillRow({required this.bill});

  final Bill bill;

  @override
  Widget build(BuildContext context) {
    final services =
        bill.services.isEmpty ? 'No services' : bill.services.join(', ');

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 58,
            child: Text(
              _shortDate(bill.date),
              style: TextStyle(
                color: _mutedTextColor(context),
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  bill.customerName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 2),
                Text(
                  services,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: _mutedTextColor(context),
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${bill.id} \u2022 ${bill.paymentMode.label}',
                  style: TextStyle(
                    color: _mutedTextColor(context),
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            money(bill.total),
            style: const TextStyle(fontWeight: FontWeight.w800),
          ),
        ],
      ),
    );
  }

  String _shortDate(DateTime date) {
    return '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}';
  }
}

// â”€â”€ Top Customers Section â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

class _TopCustomersSection extends StatelessWidget {
  final List<MapEntry<String, double>> topCustomers;
  final String periodLabel;

  const _TopCustomersSection({
    required this.topCustomers,
    required this.periodLabel,
  });

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    final top = topCustomers.first;
    final showFull = topCustomers.length > 1;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const _SectionTitle('Top Customers'),
            const Spacer(),
            Text(
              periodLabel,
              style: TextStyle(color: Colors.grey.shade500, fontSize: 13),
            ),
          ],
        ),
        const SizedBox(height: 8),

        // â”€â”€ #1 Highlighted card â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [
                primary.withValues(alpha: 0.15),
                primary.withValues(alpha: 0.05),
              ],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: primary.withValues(alpha: 0.3)),
          ),
          child: Row(
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: primary,
                  shape: BoxShape.circle,
                ),
                child: Center(
                  child: Text(
                    top.key.isNotEmpty ? top.key[0].toUpperCase() : '?',
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                      fontSize: 20,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.emoji_events,
                            color: Color(0xfff59e0b), size: 16),
                        const SizedBox(width: 4),
                        const Text(
                          'Highest Spender',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: Color(0xfff59e0b),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      top.key,
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 16,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              Text(
                money(top.value),
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 18,
                  color: primary,
                ),
              ),
            ],
          ),
        ),

        // â”€â”€ Remaining top customers (up to rank 5) â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
        if (showFull) ...[
          const SizedBox(height: 8),
          ...topCustomers.skip(1).take(4).toList().asMap().entries.map((e) {
            final rank = e.key + 2; // starts at 2
            final name = e.value.key;
            final total = e.value.value;
            return Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: _cardColor(context),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: _isDarkMode(context)
                      ? Colors.white.withValues(alpha: 0.08)
                      : Colors.grey.shade200,
                ),
              ),
              child: Row(
                children: [
                  SizedBox(
                    width: 28,
                    child: Text(
                      '#$rank',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: Colors.grey.shade500,
                        fontSize: 13,
                      ),
                    ),
                  ),
                  CircleAvatar(
                    radius: 14,
                    backgroundColor: primary.withValues(alpha: 0.12),
                    child: Text(
                      name.isNotEmpty ? name[0].toUpperCase() : '?',
                      style: TextStyle(
                          fontSize: 12,
                          color: primary,
                          fontWeight: FontWeight.bold),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      name,
                      style: const TextStyle(fontWeight: FontWeight.w500),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Text(
                    money(total),
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: Colors.grey.shade700,
                    ),
                  ),
                ],
              ),
            );
          }),
        ],
      ],
    );
  }
}

class _SettingsPage extends StatefulWidget {
  const _SettingsPage({
    required this.settings,
    required this.onSave,
    required this.onConnectGoogle,
    required this.onBackup,
    required this.onRestore,
    required this.onShareLocalBackup,
    required this.onImportLocalBackup,
    required this.onCloudBackup,
    required this.onCloudRestore,
    required this.onCleanPhoneFromNotes,
    this.onDownloadApp,
    this.onLogout,
  });

  final _ShopSettings settings;
  final Future<void> Function(_ShopSettings settings) onSave;
  final Future<String> Function() onConnectGoogle;
  final Future<String> Function() onBackup;
  final Future<String> Function() onRestore;
  final Future<String> Function() onShareLocalBackup;
  final Future<String> Function() onImportLocalBackup;
  final Future<String> Function() onCloudBackup;
  final Future<String> Function() onCloudRestore;
  final Future<int> Function() onCleanPhoneFromNotes;
  final VoidCallback? onDownloadApp;
  final VoidCallback? onLogout;

  @override
  State<_SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<_SettingsPage> {
  late final TextEditingController _parlourController;
  late final TextEditingController _taglineController;
  late final TextEditingController _ownerController;
  late final TextEditingController _phoneController;
  late final TextEditingController _addressController;
  late final TextEditingController _openingController;
  late final TextEditingController _closingController;
  late final TextEditingController _backupEmailController;
  late final TextEditingController _footerController;
  late final TextEditingController _billPrefixController;
  late final TextEditingController _billStartController;
  late final TextEditingController _bankNameController;
  late final TextEditingController _bankHolderController;
  late final TextEditingController _bankAcctController;
  late final TextEditingController _bankIfscController;
  late final TextEditingController _upiIdController;
  late final TextEditingController _greenApiUrlController;
  late final TextEditingController _greenApiInstanceController;
  late final TextEditingController _greenApiTokenController;
  late final TextEditingController _ownerPinController;
  late final TextEditingController _staffPinController;
  late String _logoPath;
  late String _billFormatStyle;
  late bool _showShopPhoneOnBill;
  late bool _showShopAddressOnBill;
  late bool _showPaymentModeOnBill;
  late bool _showBankDetailsOnBill;
  late bool _showQrOnBill;
  late bool _staffLoginEnabled;
  late bool _bookingReminderEnabled;
  late int _reminderMinutes;
  late bool _autoBackupEnabled;
  late bool _darkModeEnabled;
  bool _syncing = false;

  @override
  void initState() {
    super.initState();
    _parlourController =
        TextEditingController(text: widget.settings.parlourName);
    _taglineController =
        TextEditingController(text: widget.settings.shopTagline);
    _ownerController = TextEditingController(text: widget.settings.ownerName);
    _phoneController = TextEditingController(text: widget.settings.shopPhone);
    _addressController =
        TextEditingController(text: widget.settings.shopAddress);
    _openingController =
        TextEditingController(text: widget.settings.openingTime);
    _closingController =
        TextEditingController(text: widget.settings.closingTime);
    _backupEmailController =
        TextEditingController(text: widget.settings.backupEmail);
    _footerController =
        TextEditingController(text: widget.settings.invoiceFooter);
    _billPrefixController =
        TextEditingController(text: widget.settings.billPrefix);
    _billStartController = TextEditingController(
        text: widget.settings.billStartNumber.toString());
    _bankNameController =
        TextEditingController(text: widget.settings.bankName);
    _bankHolderController =
        TextEditingController(text: widget.settings.bankAccountHolder);
    _bankAcctController =
        TextEditingController(text: widget.settings.bankAccountNumber);
    _bankIfscController =
        TextEditingController(text: widget.settings.bankIfsc);
    _upiIdController = TextEditingController(text: widget.settings.upiId);
    _greenApiUrlController =
        TextEditingController(text: widget.settings.greenApiUrl);
    _greenApiInstanceController =
        TextEditingController(text: widget.settings.greenApiInstanceId);
    _greenApiTokenController =
        TextEditingController(text: widget.settings.greenApiToken);
    _ownerPinController =
        TextEditingController(text: widget.settings.ownerPin);
    _staffPinController =
        TextEditingController(text: widget.settings.staffPin);
    _logoPath = widget.settings.logoPath;
    _billFormatStyle = widget.settings.billFormatStyle;
    _showShopPhoneOnBill = widget.settings.showShopPhoneOnBill;
    _showShopAddressOnBill = widget.settings.showShopAddressOnBill;
    _showPaymentModeOnBill = widget.settings.showPaymentModeOnBill;
    _showBankDetailsOnBill = widget.settings.showBankDetailsOnBill;
    _showQrOnBill = widget.settings.showQrOnBill;
    _staffLoginEnabled = widget.settings.staffLoginEnabled;
    _bookingReminderEnabled = widget.settings.bookingReminderEnabled;
    _reminderMinutes = widget.settings.reminderMinutes;
    _autoBackupEnabled = widget.settings.autoBackupEnabled;
    _darkModeEnabled = widget.settings.darkModeEnabled;
  }

  @override
  void dispose() {
    _parlourController.dispose();
    _taglineController.dispose();
    _ownerController.dispose();
    _phoneController.dispose();
    _addressController.dispose();
    _openingController.dispose();
    _closingController.dispose();
    _backupEmailController.dispose();
    _footerController.dispose();
    _billPrefixController.dispose();
    _billStartController.dispose();
    _bankNameController.dispose();
    _bankHolderController.dispose();
    _bankAcctController.dispose();
    _bankIfscController.dispose();
    _upiIdController.dispose();
    _greenApiUrlController.dispose();
    _greenApiInstanceController.dispose();
    _greenApiTokenController.dispose();
    _ownerPinController.dispose();
    _staffPinController.dispose();
    super.dispose();
  }

  Future<void> _pickLogoImage() async {
    final picker = ImagePicker();
    final picked = await picker.pickImage(source: ImageSource.gallery);
    if (picked == null || !mounted) return;
    setState(() => _logoPath = picked.path);
  }

  void _applyScannedQrValue(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return;

    String extractedUpi = '';
    String extractedName = '';

    if (trimmed.toLowerCase().startsWith('upi://')) {
      final uri = Uri.tryParse(trimmed);
      if (uri != null) {
        extractedUpi = uri.queryParameters['pa']?.trim() ?? '';
        extractedName = uri.queryParameters['pn']?.trim() ?? '';
      }
    } else if (trimmed.contains('@')) {
      extractedUpi = trimmed;
    }

    if (extractedUpi.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Scanned QR: $trimmed (No UPI ID found)'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    setState(() {
      _upiIdController.text = extractedUpi;
      if (extractedName.isNotEmpty && _bankHolderController.text.trim().isEmpty) {
        _bankHolderController.text = extractedName;
      }
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('UPI ID updated: $extractedUpi'),
        backgroundColor: Colors.green,
      ),
    );
  }

  Future<void> _scanQrWithCamera() async {
    final result = await Navigator.push<String>(
      context,
      MaterialPageRoute(builder: (_) => const UpiQrScannerPage()),
    );
    if (result != null && mounted) {
      _applyScannedQrValue(result);
    }
  }

  Future<void> _scanQrFromGallery() async {
    final picker = ImagePicker();
    final picked = await picker.pickImage(source: ImageSource.gallery);
    if (picked == null || !mounted) return;

    final controller = MobileScannerController();
    try {
      final capture = await controller.analyzeImage(picked.path);
      final rawValue = capture?.barcodes.firstOrNull?.rawValue;
      if (!mounted) return;
      if (rawValue == null || rawValue.trim().isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not detect a QR code in that image.'),
            backgroundColor: Colors.red,
          ),
        );
        return;
      }
      _applyScannedQrValue(rawValue);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('QR scan failed: $e'),
          backgroundColor: Colors.red,
        ),
      );
    } finally {
      await controller.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final googleDriveConfigured = _googleSignInServerClientId.isNotEmpty;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            const Expanded(
              child: _Header(
                title: 'Settings',
                subtitle: 'Manage shop preferences.',
              ),
            ),
            if (widget.onDownloadApp != null) ...[
              OutlinedButton.icon(
                onPressed: widget.onDownloadApp,
                icon: const Icon(Icons.download_for_offline_outlined, size: 18),
                label: const Text('Download App'),
              ),
              const SizedBox(width: 8),
            ],
            if (widget.onLogout != null)
              OutlinedButton.icon(
                onPressed: widget.onLogout,
                icon: const Icon(Icons.logout_rounded, size: 18),
                label: const Text('Logout'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.red.shade700,
                  side: BorderSide(color: Colors.red.shade300),
                ),
              ),
          ],
        ),
        const SizedBox(height: 16),
        _SettingsSection(
          title: 'Shop Details & Branding',
          icon: Icons.storefront_outlined,
          children: [
            Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(28),
                  child: _logoPath.trim().isNotEmpty && !kIsWeb
                      ? Image.file(
                          File(_logoPath.trim()),
                          width: 56,
                          height: 56,
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => CircleAvatar(
                            radius: 28,
                            child: const Icon(Icons.spa_rounded),
                          ),
                        )
                      : const CircleAvatar(
                          radius: 28,
                          child: Icon(Icons.spa_rounded),
                        ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      OutlinedButton.icon(
                        onPressed: _pickLogoImage,
                        icon: const Icon(Icons.image_outlined, size: 18),
                        label: Text(
                            _logoPath.isEmpty ? 'Choose Logo' : 'Change Logo'),
                      ),
                      if (_logoPath.isNotEmpty)
                        TextButton(
                          onPressed: () => setState(() => _logoPath = ''),
                          child: const Text('Remove'),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _parlourController,
              decoration: const InputDecoration(labelText: 'Parlour name'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _taglineController,
              decoration:
                  const InputDecoration(labelText: 'Tagline / Subtitle'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _ownerController,
              decoration: const InputDecoration(labelText: 'Owner name'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _phoneController,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(labelText: 'Shop phone'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _addressController,
              maxLines: 2,
              decoration: const InputDecoration(labelText: 'Shop address'),
            ),
          ],
        ),
        const SizedBox(height: 16),
        _SettingsSection(
          title: 'Display',
          icon: Icons.dark_mode_outlined,
          children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Dark mode'),
              subtitle: const Text('Use dark colors throughout the app'),
              value: _darkModeEnabled,
              onChanged: (value) {
                setState(() => _darkModeEnabled = value);
                appThemeMode.value = value ? ThemeMode.dark : ThemeMode.light;
                unawaited(_saveSettings(showMessage: false));
              },
            ),
          ],
        ),
        const SizedBox(height: 16),
        _SettingsSection(
          title: 'Business Hours',
          icon: Icons.schedule_outlined,
          children: [
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _openingController,
                    decoration: const InputDecoration(labelText: 'Open time'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _closingController,
                    decoration: const InputDecoration(labelText: 'Close time'),
                  ),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 16),
        _SettingsSection(
          title: 'WhatsApp Poll',
          icon: Icons.poll_outlined,
          children: [
            Text(
              'Add Green API details to send native WhatsApp confirmation polls.',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: _mutedTextColor(context),
                  ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _greenApiUrlController,
              decoration: const InputDecoration(
                labelText: 'Green API URL',
                hintText: 'https://api.green-api.com',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _greenApiInstanceController,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'idInstance'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _greenApiTokenController,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'apiTokenInstance'),
            ),
          ],
        ),
        const SizedBox(height: 16),
        _SettingsSection(
          title: 'Bill Format & Numbering (4x5 Receipt)',
          icon: Icons.receipt_long_outlined,
          children: [
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _billPrefixController,
                    decoration: const InputDecoration(
                      labelText: 'Bill Prefix',
                      hintText: 'e.g. BILL-, INV-',
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _billStartController,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Start Number',
                      hintText: '1',
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              value: _billFormatStyle,
              decoration:
                  const InputDecoration(labelText: 'Receipt Format Style'),
              items: const [
                DropdownMenuItem(value: 'classic', child: Text('Classic (Centered)')),
                DropdownMenuItem(value: 'modern', child: Text('Modern (Banner Header)')),
                DropdownMenuItem(value: 'compact', child: Text('Compact (Minimal)')),
              ],
              onChanged: (val) {
                if (val != null) setState(() => _billFormatStyle = val);
              },
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Show Shop Phone on Bill'),
              value: _showShopPhoneOnBill,
              onChanged: (v) => setState(() => _showShopPhoneOnBill = v),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Show Shop Address on Bill'),
              value: _showShopAddressOnBill,
              onChanged: (v) => setState(() => _showShopAddressOnBill = v),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Show Payment Mode on Bill'),
              value: _showPaymentModeOnBill,
              onChanged: (v) => setState(() => _showPaymentModeOnBill = v),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Show Bank Details on Bill'),
              value: _showBankDetailsOnBill,
              onChanged: (v) => setState(() => _showBankDetailsOnBill = v),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Show Dynamic UPI QR Code on Bill'),
              value: _showQrOnBill,
              onChanged: (v) => setState(() => _showQrOnBill = v),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _footerController,
              maxLines: 2,
              decoration: const InputDecoration(labelText: 'Receipt Footer Note'),
            ),
          ],
        ),
        const SizedBox(height: 16),
        _SettingsSection(
          title: 'Bank Details & UPI QR Scanner',
          icon: Icons.qr_code_scanner_rounded,
          children: [
            Text(
              'Scan your UPI QR code or enter Bank/UPI details. The QR code will auto-fill the bill amount on every 4x5 receipt.',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: _mutedTextColor(context),
                  ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: FilledButton.tonalIcon(
                    onPressed: _scanQrWithCamera,
                    icon: const Icon(Icons.qr_code_scanner_rounded, size: 18),
                    label: const Text('Scan QR (Camera)'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _scanQrFromGallery,
                    icon: const Icon(Icons.photo_library_outlined, size: 18),
                    label: const Text('From Gallery'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _upiIdController,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                labelText: 'UPI ID (for Dynamic Bill QR)',
                hintText: 'e.g. parlourname@okicici',
                prefixIcon: Icon(Icons.alternate_email_rounded),
              ),
            ),
            if (_upiIdController.text.trim().isNotEmpty) ...[
              const SizedBox(height: 12),
              Center(
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.grey.shade300),
                  ),
                  child: Column(
                    children: [
                      QrImageView(
                        data:
                            'upi://pay?pa=${Uri.encodeComponent(_upiIdController.text.trim())}&pn=${Uri.encodeComponent(_parlourController.text.trim())}&cu=INR',
                        size: 110,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _upiIdController.text.trim(),
                        style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                            color: Colors.black87),
                      ),
                    ],
                  ),
                ),
              ),
            ],
            const SizedBox(height: 12),
            TextField(
              controller: _bankNameController,
              decoration: const InputDecoration(labelText: 'Bank Name'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _bankHolderController,
              decoration:
                  const InputDecoration(labelText: 'Account Holder Name'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _bankAcctController,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Account Number'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _bankIfscController,
              textCapitalization: TextCapitalization.characters,
              decoration: const InputDecoration(labelText: 'IFSC Code'),
            ),
          ],
        ),
        const SizedBox(height: 16),
        _SettingsSection(
          title: 'Staff Access & Login System',
          icon: Icons.lock_person_outlined,
          children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Enable Login System'),
              subtitle: const Text(
                'Require Owner or Staff PIN when opening the app',
              ),
              value: _staffLoginEnabled,
              onChanged: (value) => setState(() => _staffLoginEnabled = value),
            ),
            const SizedBox(height: 8),
            Text(
              'Staff can ONLY create/delete bills, print/share receipts, and add new clients. They cannot edit bills, edit/delete clients, or view income, reports, purchases, bank balance, or settings.',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: _mutedTextColor(context),
                  ),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: () {
                showDialog<void>(
                  context: context,
                  builder: (_) => AdminAccountManagementDialog(
                    parlourName: _parlourController.text.trim().isNotEmpty
                        ? _parlourController.text.trim()
                        : 'Parlour Pro',
                  ),
                );
              },
              icon: const Icon(Icons.manage_accounts_outlined, size: 18),
              label: const Text('Admin & User Management'),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _ownerPinController,
                    keyboardType: TextInputType.number,
                    obscureText: true,
                    maxLength: 10,
                    decoration: const InputDecoration(
                      labelText: 'Owner PIN (min 4 digits)',
                      prefixIcon: Icon(Icons.admin_panel_settings_outlined),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _staffPinController,
                    keyboardType: TextInputType.number,
                    obscureText: true,
                    maxLength: 10,
                    decoration: const InputDecoration(
                      labelText: 'Staff PIN (optional)',
                      prefixIcon: Icon(Icons.badge_outlined),
                    ),
                  ),
                ),
              ],
            ),
            if (widget.onDownloadApp != null) ...[
              OutlinedButton.icon(
                onPressed: widget.onDownloadApp,
                icon: const Icon(Icons.download_for_offline_outlined, size: 18),
                label: const Text('Download App'),
              ),
              const SizedBox(width: 8),
            ],
            if (widget.onLogout != null) ...[
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: widget.onLogout,
                icon: const Icon(Icons.logout_rounded),
                label: const Text('Lock App / Switch Account'),
              ),
            ],
          ],
        ),
        const SizedBox(height: 16),
        _SettingsSection(
          title: 'Backup',
          icon: Icons.cloud_done_outlined,
          children: [
            if (!kIsWeb) ...[
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Auto Google backup'),
                subtitle: Text(
                  googleDriveConfigured
                      ? 'Backup changes automatically when possible'
                      : 'Google setup is required before backup can run',
                ),
                value: _autoBackupEnabled,
                onChanged: googleDriveConfigured
                    ? (value) => setState(() => _autoBackupEnabled = value)
                    : null,
              ),
              TextField(
                controller: _backupEmailController,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(labelText: 'Backup Gmail'),
              ),
              const SizedBox(height: 12),
              Text(
                googleDriveConfigured
                    ? 'Google backup stores data privately in the selected Gmail Drive app data.'
                    : 'Add a Google Web client ID, then rebuild the APK. Local phone data still saves on this device.',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: _mutedTextColor(context),
                    ),
              ),
              const SizedBox(height: 12),
            ] else ...[
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xff18181B).withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: const Color(0xff18181B).withValues(alpha: 0.25),
                  ),
                ),
                child: const Text(
                  'On Web, your data saves automatically in this browser. Use Share / Download Data Backup and Import Data Backup below to move your data between devices. (Google Drive cloud login is available in the Android app.)',
                  style: TextStyle(fontSize: 12.5),
                ),
              ),
              const SizedBox(height: 12),
            ],
            FilledButton.tonalIcon(
              onPressed: _syncing ? null : () => _runSync(widget.onCloudBackup),
              icon: const Icon(Icons.cloud_upload_outlined),
              label: Text(_syncing ? 'Please wait...' : 'Save Backup to Cloud'),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _syncing ? null : () => _runSync(widget.onCloudRestore),
              icon: const Icon(Icons.cloud_download_outlined),
              label: const Text('Restore Backup from Cloud'),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed:
                  _syncing ? null : () => _runSync(widget.onShareLocalBackup),
              icon: const Icon(Icons.ios_share_outlined),
              label: Text(_syncing
                  ? 'Please wait...'
                  : (kIsWeb ? 'Download Data Backup (.json)' : 'Share Data Backup')),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed:
                  _syncing ? null : () => _runSync(widget.onImportLocalBackup),
              icon: const Icon(Icons.upload_file_outlined),
              label: const Text('Import Data Backup'),
            ),
            if (!kIsWeb) ...[
              const SizedBox(height: 12),
              Text(
                'Use the same backup Gmail on every phone to move your app data.',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: _mutedTextColor(context),
                    ),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed:
                    _syncing ? null : () => _runSync(widget.onConnectGoogle),
                icon: const Icon(Icons.account_circle_outlined),
                label: Text(_syncing ? 'Please wait...' : 'Login with Gmail'),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _syncing ? null : () => _runSync(widget.onBackup),
                icon: const Icon(Icons.cloud_upload_outlined),
                label: Text(
                    _syncing ? 'Please wait...' : 'Backup to Google Drive'),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _syncing ? null : () => _runSync(widget.onRestore),
                icon: const Icon(Icons.login_outlined),
                label: const Text('Login with Google & Restore Data'),
              ),
            ],
          ],
        ),
        const SizedBox(height: 16),
        // â”€â”€ Data cleanup â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
        OutlinedButton.icon(
          onPressed: _syncing ? null : _runCleanPhoneFromNotes,
          icon: const Icon(Icons.cleaning_services_outlined),
          label: const Text('Fix Notes: Remove Phone Numbers'),
          style: OutlinedButton.styleFrom(
            foregroundColor: Colors.orange.shade700,
            side: BorderSide(color: Colors.orange.shade300),
          ),
        ),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: _saveSettings,
          icon: const Icon(Icons.save_outlined),
          label: const Text('Save Settings'),
        ),
        if (widget.onLogout != null) ...[
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: widget.onLogout,
            icon: const Icon(Icons.logout_rounded),
            label: const Text('Logout / Lock App'),
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.red.shade700,
              side: BorderSide(color: Colors.red.shade300),
              padding: const EdgeInsets.symmetric(vertical: 14),
            ),
          ),
        ],
        const SizedBox(height: 32),
      ],
    );
  }

  _ShopSettings _currentSettings() {
    return _ShopSettings(
      parlourName: _parlourController.text.trim().isEmpty
          ? 'My Beauty Parlour'
          : _parlourController.text.trim(),
      shopTagline: _taglineController.text.trim(),
      logoPath: _logoPath,
      ownerName: _ownerController.text.trim(),
      shopPhone: _phoneController.text.trim(),
      shopAddress: _addressController.text.trim(),
      openingTime: _openingController.text.trim(),
      closingTime: _closingController.text.trim(),
      bookingReminderEnabled: _bookingReminderEnabled,
      reminderMinutes: _reminderMinutes,
      autoBackupEnabled: _autoBackupEnabled,
      backupEmail: _backupEmailController.text.trim().isEmpty
          ? _ParlourHomeState._defaultBackupEmail
          : _backupEmailController.text.trim(),
      invoiceFooter: _footerController.text.trim(),
      darkModeEnabled: _darkModeEnabled,
      greenApiUrl: _greenApiUrlController.text.trim().isEmpty
          ? 'https://api.green-api.com'
          : _greenApiUrlController.text.trim(),
      greenApiInstanceId: _greenApiInstanceController.text.trim(),
      greenApiToken: _greenApiTokenController.text.trim(),
      billPrefix: _billPrefixController.text.trim(),
      billStartNumber:
          int.tryParse(_billStartController.text.trim())?.clamp(1, 999999) ?? 1,
      billFormatStyle: _billFormatStyle,
      showShopPhoneOnBill: _showShopPhoneOnBill,
      showShopAddressOnBill: _showShopAddressOnBill,
      showPaymentModeOnBill: _showPaymentModeOnBill,
      showBankDetailsOnBill: _showBankDetailsOnBill,
      showQrOnBill: _showQrOnBill,
      bankName: _bankNameController.text.trim(),
      bankAccountHolder: _bankHolderController.text.trim(),
      bankAccountNumber: _bankAcctController.text.trim(),
      bankIfsc: _bankIfscController.text.trim().toUpperCase(),
      upiId: _upiIdController.text.trim(),
      setupCompleted: true,
      staffLoginEnabled: _staffLoginEnabled,
      ownerPin: _ownerPinController.text.trim(),
      staffPin: _staffPinController.text.trim(),
    );
  }

  Future<void> _saveSettings({bool showMessage = true}) async {
    final ownerPin = _ownerPinController.text.trim();
    final staffPin = _staffPinController.text.trim();
    if (_staffLoginEnabled) {
      if (ownerPin.length < 4) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Owner PIN must be at least 4 digits.'),
            backgroundColor: Colors.red,
          ),
        );
        return;
      }
      if (staffPin.isNotEmpty && staffPin.length < 4) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Staff PIN must be at least 4 digits (or leave empty to disable Staff login).'),
            backgroundColor: Colors.red,
          ),
        );
        return;
      }
      if (staffPin.isNotEmpty && staffPin == ownerPin) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Staff PIN must be different from Owner PIN.'),
            backgroundColor: Colors.red,
          ),
        );
        return;
      }
    }
    await widget.onSave(_currentSettings());
    if (!mounted) return;
    if (showMessage) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Settings saved')));
    }
  }

  Future<void> _runCleanPhoneFromNotes() async {
    setState(() => _syncing = true);
    try {
      final count = await widget.onCleanPhoneFromNotes();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(count == 0
              ? 'No phone numbers found in notes'
              : 'Cleaned $count client note${count == 1 ? '' : 's'}'),
          backgroundColor: count == 0 ? null : Colors.green,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Error: $e'), backgroundColor: Colors.red),
      );
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<void> _runSync(Future<String> Function() action) async {
    setState(() => _syncing = true);
    try {
      await _saveSettings(showMessage: false);
      final message = await action();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message)),
      );
    } catch (e) {
      if (!mounted) return;
      final message = e.toString().replaceFirst('Bad state: ', '');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message), backgroundColor: Colors.red),
      );
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  String _friendlyBackupError(Object error) {
    final message = error.toString().replaceFirst('Bad state: ', '');
    if (message.contains('GoogleSignInExceptionCode.canceled') ||
        message.contains('Account reauth failed')) {
      return 'Google login was cancelled or expired. Tap Backup to Google Drive again, choose the backup Gmail, and allow Drive permission.';
    }
    if (message.contains('clientConfigurationError') ||
        message.contains('providerConfigurationError') ||
        message.contains('ApiException: 10')) {
      return 'Google backup is not configured correctly. Rebuild the APK with the correct Google Web Client ID and Android SHA-1 setup.';
    }
    return message;
  }
}

class _SettingsSection extends StatelessWidget {
  const _SettingsSection({
    required this.title,
    required this.icon,
    required this.children,
  });

  final String title;
  final IconData icon;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colorScheme.surface,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: Theme.of(context).brightness == Brightness.dark
                ? Colors.black.withOpacity(0.25)
                : Colors.black.withOpacity(0.03),
            blurRadius: 14,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: Theme.of(context).colorScheme.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          ...children,
        ],
      ),
    );
  }
}

class _DriveSession {
  const _DriveSession({
    required this.email,
    required this.driveApi,
  });

  final String email;
  final drive.DriveApi driveApi;
}

class _GoogleAuthClient extends http.BaseClient {
  _GoogleAuthClient(this._headers);

  final Map<String, String> _headers;
  final http.Client _inner = http.Client();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    request.headers.addAll(_headers);
    return _inner.send(request);
  }

  @override
  void close() {
    _inner.close();
    super.close();
  }
}

bool _isDarkMode(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark;

Color _cardColor(BuildContext context) => Theme.of(context).colorScheme.surface;

Color _mutedTextColor(BuildContext context) =>
    _isDarkMode(context) ? Colors.grey.shade400 : Colors.grey.shade600;

Color _softShadowColor(BuildContext context, [Color? tint]) =>
    _isDarkMode(context)
        ? Colors.black.withOpacity(0.28)
        : (tint ?? Colors.black).withOpacity(0.04);

class _Header extends StatelessWidget {
  const _Header({required this.title, required this.subtitle});

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title,
            style: textTheme.headlineMedium?.copyWith(
                fontSize: 28,
                fontWeight: FontWeight.w900,
                color: Theme.of(context).colorScheme.onSurface)),
        const SizedBox(height: 6),
        Text(subtitle,
            style: textTheme.bodyMedium?.copyWith(
                fontSize: 15,
                color: _mutedTextColor(context),
                fontWeight: FontWeight.w500)),
      ],
    );
  }
}

class _DashboardDateRangeFilter extends StatelessWidget {
  const _DashboardDateRangeFilter({
    required this.start,
    required this.end,
    required this.onTap,
  });

  final DateTime start;
  final DateTime end;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Date Range:',
              style: TextStyle(
                color: _mutedTextColor(context),
                fontWeight: FontWeight.w800,
                fontSize: 13,
              ),
            ),
            const SizedBox(height: 6),
            Container(
              constraints: const BoxConstraints(minWidth: 220),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: _isDarkMode(context)
                    ? Colors.white.withOpacity(0.06)
                    : const Color(0xffF3F4F6),
                border: Border.all(
                  color: _isDarkMode(context)
                      ? Colors.white.withOpacity(0.14)
                      : const Color(0xffD1D5DB),
                ),
                borderRadius: BorderRadius.circular(2),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      '${_shortDate(start)} ~ ${_shortDate(end)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onSurface,
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Icon(
                    Icons.arrow_drop_down,
                    size: 18,
                    color: _mutedTextColor(context),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MetricGrid extends StatelessWidget {
  const _MetricGrid({required this.metrics});

  final List<_Metric> metrics;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 700;
        return GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: metrics.length,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: wide ? 4 : 2,
            crossAxisSpacing: 16,
            mainAxisSpacing: 16,
            childAspectRatio: wide ? 1.45 : 1.3,
          ),
          itemBuilder: (context, index) {
        final metric = metrics[index];
        return Material(
          color: _cardColor(context),
          borderRadius: BorderRadius.circular(24),
          child: InkWell(
            borderRadius: BorderRadius.circular(24),
            onTap: metric.onTap,
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(24),
                boxShadow: [
                  BoxShadow(
                      color: _isDarkMode(context)
                          ? Colors.black.withOpacity(0.25)
                          : metric.color.withOpacity(0.12),
                      blurRadius: 20,
                      offset: const Offset(0, 8)),
                ],
              ),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Text(
                            metric.label,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: _mutedTextColor(context),
                              fontWeight: FontWeight.w600,
                              fontSize: 13,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                              color: metric.color.withOpacity(0.1),
                              shape: BoxShape.circle),
                          child:
                              Icon(metric.icon, color: metric.color, size: 20),
                        ),
                      ],
                    ),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        metric.value,
                        maxLines: 1,
                        softWrap: false,
                        style: TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 24,
                            color: Theme.of(context).colorScheme.onSurface),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
          },
        );
      },
    );
  }
}

class _ActionButton extends StatelessWidget {
  const _ActionButton(
      {required this.icon,
      required this.label,
      required this.color,
      required this.onTap});

  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 16),
        decoration: BoxDecoration(
          color: color.withOpacity(0.12),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: color.withOpacity(0.3), width: 1.2),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: color, size: 32),
            const SizedBox(height: 8),
            Text(label,
                style: TextStyle(
                    color: color, fontWeight: FontWeight.w800, fontSize: 13.5)),
          ],
        ),
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    return Text(title,
        style: Theme.of(context)
            .textTheme
            .titleMedium
            ?.copyWith(fontWeight: FontWeight.w800));
  }
}

class _CustomerTile extends StatelessWidget {
  const _CustomerTile({
    required this.customer,
    required this.bills,
    required this.onEdit,
    required this.onDelete,
    required this.onUpdated,
    this.onAddBill,
  });

  final Customer customer;
  final List<Bill> bills;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final Future<void> Function(Customer customer) onUpdated;
  final void Function(Customer customer)? onAddBill;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Container(
        decoration: BoxDecoration(
          color: _cardColor(context),
          borderRadius: BorderRadius.circular(20),
          boxShadow: [
            BoxShadow(
                color: _softShadowColor(context),
                blurRadius: 10,
                offset: const Offset(0, 4))
          ],
        ),
        child: ListTile(
          onTap: () => Navigator.push(
              context,
              MaterialPageRoute(
                  builder: (_) => _CustomerDetailsPage(
                      customer: customer,
                      bills: bills,
                      onUpdated: onUpdated,
                      onAddBill: onAddBill != null
                          ? () => onAddBill!(customer)
                          : null))),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
          leading: CircleAvatar(
            radius: 24,
            backgroundColor:
                Theme.of(context).colorScheme.primary.withOpacity(0.1),
            child: Text(
                customer.name.isEmpty ? '?' : customer.name[0].toUpperCase(),
                style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: Theme.of(context).colorScheme.primary)),
          ),
          title: Text(customer.name,
              style:
                  const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          subtitle: Text(
              '${[customer.phone, customer.note].where((s) => s.trim().isNotEmpty).join(' \u2022 ')}${customer.referredBy.isNotEmpty ? '\nReferred by: ${customer.referredBy}' : ''}',
              style: TextStyle(height: 1.4, color: _mutedTextColor(context))),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                tooltip: 'Edit client',
                icon: const Icon(Icons.edit_outlined),
                onPressed: onEdit,
              ),
              IconButton(
                tooltip: 'Delete client',
                icon: const Icon(Icons.delete_outline),
                color: Colors.red,
                onPressed: onDelete,
              ),
              IconButton(
                icon: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                      color: Colors.green.shade50, shape: BoxShape.circle),
                  child:
                      Icon(Icons.call, color: Colors.green.shade700, size: 20),
                ),
                onPressed: () async {
                  final url = Uri.parse('tel:${customer.phone}');
                  if (await canLaunchUrl(url)) {
                    await launchUrl(url);
                  }
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AppointmentTile extends StatelessWidget {
  const _AppointmentTile({
    required this.appointment,
    this.onEdit,
    this.onConfirm,
    this.onArrived,
    this.onDelete,
    this.onWhatsApp,
  });

  final Appointment appointment;
  final VoidCallback? onEdit;
  final VoidCallback? onConfirm;
  final VoidCallback? onArrived;
  final VoidCallback? onDelete;
  final VoidCallback? onWhatsApp;

  @override
  Widget build(BuildContext context) {
    final isArrived = appointment.status == 'Arrived';
    final isConfirmed = appointment.status == 'Confirmed';
    final isPending = appointment.status == 'Pending';

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Container(
        decoration: BoxDecoration(
          color: _cardColor(context),
          borderRadius: BorderRadius.circular(20),
          boxShadow: [
            BoxShadow(
                color: _softShadowColor(context),
                blurRadius: 10,
                offset: const Offset(0, 4))
          ],
        ),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                    color: const Color(0xff3B82F6).withOpacity(0.14),
                    borderRadius: BorderRadius.circular(16)),
                child: const Icon(Icons.event_available_rounded,
                    color: Color(0xff3B82F6)),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      appointment.customerName,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontWeight: FontWeight.bold, fontSize: 16),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      appointment.serviceName,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          height: 1.35, color: _mutedTextColor(context)),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${appointment.date.day.toString().padLeft(2, '0')}/${appointment.date.month.toString().padLeft(2, '0')}/${appointment.date.year} * ${appointment.time.format(context)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          height: 1.35, color: _mutedTextColor(context)),
                    ),
                    const SizedBox(height: 10),
                    Chip(
                      label: Text(appointment.status,
                          style: const TextStyle(
                              fontWeight: FontWeight.w700, fontSize: 12)),
                      backgroundColor: isArrived
                          ? const Color(0xffDBEAFE)
                          : isConfirmed
                              ? const Color(0xffD1FAE5)
                              : const Color(0xffFEF3C7),
                      labelStyle: TextStyle(
                          color: isArrived
                              ? const Color(0xff2563EB)
                              : isConfirmed
                                  ? const Color(0xff059669)
                                  : const Color(0xffD97706)),
                      side: BorderSide.none,
                      visualDensity: VisualDensity.compact,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(30)),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        if (onArrived != null && !isArrived)
                          OutlinedButton.icon(
                            onPressed: onArrived,
                            icon: const Icon(Icons.person_pin_circle_outlined,
                                size: 18),
                            label: const Text('Arrived'),
                          ),
                        if (onConfirm != null && isPending)
                          OutlinedButton.icon(
                            onPressed: onConfirm,
                            icon: const Icon(Icons.check_circle_outline,
                                size: 18),
                            label: const Text('Confirm'),
                          ),
                        if (onEdit != null)
                          OutlinedButton.icon(
                            onPressed: onEdit,
                            icon: const Icon(Icons.event_repeat, size: 18),
                            label: const Text('Reschedule'),
                          ),
                        if (onWhatsApp != null)
                          OutlinedButton.icon(
                            onPressed: onWhatsApp,
                            icon: const Icon(Icons.chat_outlined, size: 18),
                            label: const Text('WhatsApp'),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.green.shade700,
                            ),
                          ),
                        if (onDelete != null)
                          OutlinedButton.icon(
                            onPressed: onDelete,
                            icon: const Icon(Icons.delete_outline, size: 18),
                            label: const Text('Delete'),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.red,
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ServiceTile extends StatelessWidget {
  const _ServiceTile({
    required this.service,
    required this.onEdit,
    required this.onDelete,
  });

  final ParlourService service;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Card(
        child: ListTile(
          leading: const Icon(Icons.spa_outlined),
          title: Text(service.name),
          subtitle: Text('${service.durationMinutes} min'),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(money(service.price),
                  style: const TextStyle(fontWeight: FontWeight.w800)),
              const SizedBox(width: 8),
              IconButton(
                tooltip: 'Edit service',
                icon: const Icon(Icons.edit_outlined),
                onPressed: onEdit,
              ),
              IconButton(
                tooltip: 'Delete service',
                icon: const Icon(Icons.delete_outline),
                color: Colors.red,
                onPressed: onDelete,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BillTileV2 extends StatefulWidget {
  const _BillTileV2({
    super.key,
    required this.bill,
    this.onEdit,
    this.onDelete,
    this.onShare,
    this.onExportPdf,
    this.onPrint,
  });

  final Bill bill;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;
  final VoidCallback? onShare;
  final VoidCallback? onExportPdf;
  final VoidCallback? onPrint;

  @override
  State<_BillTileV2> createState() => _BillTileV2State();
}

class _BillTileV2State extends State<_BillTileV2> {
  bool _isExpanded = false;

  @override
  Widget build(BuildContext context) {
    final bill = widget.bill;
    final date =
        '${bill.date.day.toString().padLeft(2, '0')}/${bill.date.month.toString().padLeft(2, '0')}/${bill.date.year}';
    final time = TimeOfDay.fromDateTime(bill.date).format(context);
    final isDark = _isDarkMode(context);
    const accentBlue = Color(0xff18181B);
    final cardBackground = _cardColor(context);
    final borderColor = isDark
        ? Colors.white.withValues(alpha: 0.08)
        : Colors.grey.shade200;
    final hasActions = widget.onExportPdf != null ||
        widget.onShare != null ||
        widget.onEdit != null ||
        widget.onDelete != null;

    final customerDisplay = bill.customerName.trim().isEmpty
        ? 'Walk-in'
        : bill.customerName.trim();

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        decoration: BoxDecoration(
          color: cardBackground,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: _isExpanded ? accentBlue.withOpacity(0.5) : borderColor,
            width: _isExpanded ? 1.5 : 1.0,
          ),
          boxShadow: [
            BoxShadow(
              color: _isExpanded
                  ? accentBlue.withOpacity(0.08)
                  : _softShadowColor(context),
              blurRadius: _isExpanded ? 14 : 10,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(18),
            onTap: () => setState(() => _isExpanded = !_isExpanded),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Main Header Row (Always Visible)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      // Bill Icon Badge
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            colors: [
                              accentBlue.withOpacity(0.18),
                              accentBlue.withOpacity(0.08),
                            ],
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                          ),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: const Icon(
                          Icons.receipt_long_rounded,
                          color: accentBlue,
                          size: 24,
                        ),
                      ),
                      const SizedBox(width: 12),

                      // Middle: Invoice/Bill ID, Customer & Services Count
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              crossAxisAlignment: WrapCrossAlignment.center,
                              spacing: 6,
                              runSpacing: 2,
                              children: [
                                Text(
                                  'Bill #${bill.id}',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w800,
                                    fontSize: 14.5,
                                    letterSpacing: -0.2,
                                  ),
                                ),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: accentBlue.withOpacity(0.12),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    '${bill.services.length} ${bill.services.length == 1 ? "service" : "services"}',
                                    style: const TextStyle(
                                      color: accentBlue,
                                      fontSize: 10,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 3),
                            Text(
                              customerDisplay,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: _mutedTextColor(context),
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '$date \u2022 $time \u2022 ${bill.paymentMode.label}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: _mutedTextColor(context).withOpacity(0.8),
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),

                      // Right: Total Amount & View/Hide Toggle
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            money(bill.total),
                            style: const TextStyle(
                              fontWeight: FontWeight.w900,
                              fontSize: 15.5,
                              color: accentBlue,
                              letterSpacing: -0.3,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                _isExpanded ? 'Hide' : 'View',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                  color: _isExpanded ? accentBlue : _mutedTextColor(context),
                                ),
                              ),
                              Icon(
                                _isExpanded
                                    ? Icons.keyboard_arrow_up_rounded
                                    : Icons.keyboard_arrow_down_rounded,
                                size: 18,
                                color: _isExpanded ? accentBlue : _mutedTextColor(context),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ],
                  ),

                  // Expanded Services Breakdown
                  if (_isExpanded) ...[
                    const SizedBox(height: 14),
                    Divider(height: 1, color: borderColor),
                    const SizedBox(height: 10),

                    // Services Table Header
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                      child: Row(
                        children: [
                          Expanded(
                            flex: 7,
                            child: Text(
                              'SERVICE',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w800,
                                color: _mutedTextColor(context),
                                letterSpacing: 0.5,
                              ),
                            ),
                          ),
                          Expanded(
                            flex: 3,
                            child: Text(
                              'PRICE',
                              textAlign: TextAlign.right,
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w800,
                                color: _mutedTextColor(context),
                                letterSpacing: 0.5,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 4),

                    // Services List
                    Container(
                      decoration: BoxDecoration(
                        color: isDark
                            ? Colors.black.withOpacity(0.2)
                            : const Color(0xffF8FAFC),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: borderColor),
                      ),
                      child: ListView.separated(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        itemCount: bill.services.length,
                        separatorBuilder: (_, __) => Divider(height: 10, color: borderColor),
                        itemBuilder: (context, index) {
                          final serviceName = bill.services[index];
                          final price = bill.servicePrices[serviceName] ??
                              (bill.services.isNotEmpty ? bill.total / bill.services.length : 0.0);
                          return Row(
                            children: [
                              Expanded(
                                flex: 7,
                                child: Text(
                                  serviceName,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 13,
                                  ),
                                ),
                              ),
                              Expanded(
                                flex: 3,
                                child: Text(
                                  money(price),
                                  textAlign: TextAlign.right,
                                  style: const TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w800,
                                    color: accentBlue,
                                  ),
                                ),
                              ),
                            ],
                          );
                        },
                      ),
                    ),

                    if (hasActions) ...[
                      const SizedBox(height: 12),
                      // Action Buttons (PDF, Share, Edit, Delete)
                      LayoutBuilder(
                        builder: (context, constraints) {
                          final pdfBtn = widget.onExportPdf == null
                              ? null
                              : OutlinedButton.icon(
                                  onPressed: widget.onExportPdf,
                                  icon: const Icon(Icons.picture_as_pdf_outlined, size: 15),
                                  label: const Text('PDF'),
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: Colors.red.shade700,
                                    side: BorderSide(color: Colors.red.shade200),
                                    visualDensity: VisualDensity.compact,
                                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                  ),
                                );

                          final shareBtn = widget.onShare == null
                              ? null
                              : OutlinedButton.icon(
                                  onPressed: widget.onShare,
                                  icon: const Icon(Icons.share_outlined, size: 15),
                                  label: const Text('Share'),
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: const Color(0xff059669),
                                    side: const BorderSide(color: Color(0xffA7F3D0)),
                                    visualDensity: VisualDensity.compact,
                                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                  ),
                                );

                          final editBtn = widget.onEdit == null
                              ? null
                              : OutlinedButton.icon(
                                  onPressed: widget.onEdit,
                                  icon: const Icon(Icons.edit_outlined, size: 15),
                                  label: const Text('Edit Bill'),
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: accentBlue,
                                    side: const BorderSide(color: Color(0xffBAE6FD)),
                                    visualDensity: VisualDensity.compact,
                                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                  ),
                                );

                          final printBtn = widget.onPrint == null
                              ? null
                              : OutlinedButton.icon(
                                  onPressed: widget.onPrint,
                                  icon: const Icon(Icons.print_outlined, size: 15),
                                  label: const Text('Print 4x5'),
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: accentBlue,
                                    side: const BorderSide(color: Color(0xffBAE6FD)),
                                    visualDensity: VisualDensity.compact,
                                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                  ),
                                );

                          final deleteBtn = widget.onDelete == null
                              ? null
                              : OutlinedButton.icon(
                                  onPressed: widget.onDelete,
                                  icon: const Icon(Icons.delete_outline_rounded, size: 15),
                                  label: const Text('Delete'),
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: Colors.red.shade700,
                                    side: BorderSide(color: Colors.red.shade200),
                                    visualDensity: VisualDensity.compact,
                                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                  ),
                                );

                          final hasLeftActions = pdfBtn != null || shareBtn != null || printBtn != null;
                          final hasRightActions = editBtn != null || deleteBtn != null;

                          // If wide enough (e.g. tablet / landscape), keep single row with Spacer
                          if (constraints.maxWidth >= 380) {
                            return Row(
                              children: [
                                if (pdfBtn != null) ...[pdfBtn, const SizedBox(width: 8)],
                                if (printBtn != null) ...[printBtn, const SizedBox(width: 8)],
                                if (shareBtn != null) shareBtn,
                                const Spacer(),
                                if (editBtn != null) ...[editBtn, const SizedBox(width: 8)],
                                if (deleteBtn != null) deleteBtn,
                              ],
                            );
                          }

                          // On mobile screen widths, layout with 2 responsive rows so it never overflows
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (hasLeftActions)
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 6,
                                  children: [
                                    if (pdfBtn != null) pdfBtn,
                                    if (printBtn != null) printBtn,
                                    if (shareBtn != null) shareBtn,
                                  ],
                                ),
                              if (hasLeftActions && hasRightActions)
                                const SizedBox(height: 8),
                              if (hasRightActions)
                                Align(
                                  alignment: Alignment.centerRight,
                                  child: Wrap(
                                    spacing: 8,
                                    runSpacing: 6,
                                    alignment: WrapAlignment.end,
                                    children: [
                                      if (editBtn != null) editBtn,
                                      if (deleteBtn != null) deleteBtn,
                                    ],
                                  ),
                                ),
                            ],
                          );
                        },
                      ),
                    ],
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _BillTile extends StatelessWidget {
  const _BillTile({
    required this.bill,
    this.onEdit,
    this.onDelete,
    this.onShare,
    this.onExportPdf,
  });

  final Bill bill;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;
  final VoidCallback? onShare;
  final VoidCallback? onExportPdf;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Card(
        child: ListTile(
          leading: const Icon(Icons.receipt_long_outlined),
          title: Text(
              '${bill.id} - ${bill.customerName} (${bill.paymentMode.label})'),
          subtitle: Text(
              '${bill.date.day.toString().padLeft(2, '0')}/${bill.date.month.toString().padLeft(2, '0')}/${bill.date.year} \u2022 ${bill.services.join(', ')}'),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(money(bill.total),
                  style: const TextStyle(
                      fontWeight: FontWeight.w800, fontSize: 16)),
              if (onExportPdf != null) ...[
                const SizedBox(width: 4),
                IconButton(
                  tooltip: 'Export bill PDF',
                  icon: const Icon(Icons.picture_as_pdf_outlined),
                  color: Colors.red,
                  onPressed: onExportPdf,
                ),
              ],
              if (onShare != null) ...[
                const SizedBox(width: 4),
                IconButton(
                  tooltip: 'Send bill PDF',
                  icon: const Icon(Icons.share_outlined),
                  color: Colors.red,
                  onPressed: onShare,
                ),
              ],
              if (onEdit != null) ...[
                const SizedBox(width: 8),
                IconButton(
                  tooltip: 'Edit bill',
                  icon: const Icon(Icons.edit_outlined),
                  onPressed: onEdit,
                ),
              ],
              if (onDelete != null) ...[
                const SizedBox(width: 4),
                IconButton(
                  tooltip: 'Delete bill',
                  icon: const Icon(Icons.delete_outline),
                  color: Colors.red,
                  onPressed: onDelete,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _CustomerDialog extends StatefulWidget {
  const _CustomerDialog({this.customer});

  final Customer? customer;

  @override
  State<_CustomerDialog> createState() => _CustomerDialogState();
}

class _CustomerDialogState extends State<_CustomerDialog> {
  late final TextEditingController _name;
  late final TextEditingController _phone;
  late final TextEditingController _note;
  late final TextEditingController _referredBy;

  @override
  void initState() {
    super.initState();
    final customer = widget.customer;
    _name = TextEditingController(text: customer?.name ?? '');
    _phone = TextEditingController(text: customer?.phone ?? '');
    _note = TextEditingController(text: customer?.note ?? '');
    _referredBy = TextEditingController(text: customer?.referredBy ?? '');
  }

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    _note.dispose();
    _referredBy.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final viewInsets = MediaQuery.of(context).viewInsets;
    final screenHeight = MediaQuery.of(context).size.height;

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: screenHeight - viewInsets.bottom - 48,
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 24, 24, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.customer == null ? 'Add Customer' : 'Edit Customer',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 16),
              TextField(
                  controller: _name,
                  decoration: const InputDecoration(labelText: 'Name'),
                  textCapitalization: TextCapitalization.words),
              const SizedBox(height: 8),
              TextField(
                  controller: _phone,
                  decoration: const InputDecoration(labelText: 'Phone'),
                  keyboardType: TextInputType.phone),
              const SizedBox(height: 8),
              TextField(
                  controller: _referredBy,
                  decoration: const InputDecoration(
                      labelText: 'Referred By (Optional)')),
              const SizedBox(height: 8),
              TextField(
                  controller: _note,
                  decoration: const InputDecoration(labelText: 'Notes'),
                  minLines: 1,
                  maxLines: 3),
              const SizedBox(height: 20),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('Cancel')),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () {
                      if (_name.text.trim().isEmpty) return;
                      Navigator.pop(
                        context,
                        Customer(
                            widget.customer?.id ??
                                DateTime.now()
                                    .millisecondsSinceEpoch
                                    .toString(),
                            _name.text.trim(),
                            _phone.text.trim(),
                            _note.text.trim(),
                            referredBy: _referredBy.text.trim()),
                      );
                    },
                    child: const Text('Save'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ServiceDialog extends StatefulWidget {
  const _ServiceDialog({this.service});

  final ParlourService? service;

  @override
  State<_ServiceDialog> createState() => _ServiceDialogState();
}

class _ServiceDialogState extends State<_ServiceDialog> {
  late final TextEditingController _name;
  late final TextEditingController _category;
  late final TextEditingController _price;
  late final TextEditingController _duration;

  @override
  void initState() {
    super.initState();
    final service = widget.service;
    _name = TextEditingController(text: service?.name ?? '');
    _category = TextEditingController(text: service?.category ?? 'Beauty');
    _price = TextEditingController(
        text: service == null ? '' : service.price.toStringAsFixed(0));
    _duration =
        TextEditingController(text: '${service?.durationMinutes ?? 30}');
  }

  @override
  void dispose() {
    _name.dispose();
    _category.dispose();
    _price.dispose();
    _duration.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.service == null ? 'Add Service' : 'Edit Service'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
              controller: _name,
              decoration: const InputDecoration(labelText: 'Service name')),
          const SizedBox(height: 8),
          TextField(
              controller: _category,
              decoration: const InputDecoration(labelText: 'Category')),
          const SizedBox(height: 8),
          TextField(
              controller: _price,
              decoration: const InputDecoration(labelText: 'Price'),
              keyboardType: TextInputType.number),
          const SizedBox(height: 8),
          TextField(
              controller: _duration,
              decoration: const InputDecoration(labelText: 'Minutes'),
              keyboardType: TextInputType.number),
        ],
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel')),
        FilledButton(
          onPressed: () {
            if (_name.text.trim().isEmpty) return;
            Navigator.pop(
              context,
              ParlourService(
                _name.text.trim(),
                _category.text.trim().isEmpty
                    ? 'Beauty'
                    : _category.text.trim(),
                double.tryParse(_price.text) ?? 0,
                int.tryParse(_duration.text) ?? 30,
              ),
            );
          },
          child: const Text('Save'),
        ),
      ],
    );
  }
}

class _AppointmentDialog extends StatefulWidget {
  const _AppointmentDialog({
    required this.customers,
    required this.services,
    this.appointment,
    this.initialDate,
  });

  final List<Customer> customers;
  final List<ParlourService> services;
  final Appointment? appointment;
  final DateTime? initialDate;

  @override
  State<_AppointmentDialog> createState() => _AppointmentDialogState();
}

class _AppointmentDialogState extends State<_AppointmentDialog> {
  Customer? _customer;
  late TextEditingController _customerController;
  final List<ParlourService> _selectedServices = [];
  DateTime _date = DateTime.now();
  TimeOfDay? _time;
  List<Customer> _filteredCustomers = [];
  bool _showSuggestions = false;

  @override
  void initState() {
    super.initState();
    final appointment = widget.appointment;
    String initialName = '';
    if (appointment != null && widget.customers.isNotEmpty) {
      _customer = widget.customers.firstWhere(
        (customer) => customer.name == appointment.customerName,
        orElse: () => widget.customers.first,
      );
      initialName = _customer?.name ?? appointment.customerName;
      final selectedNames = appointment.serviceName
          .split(',')
          .map((name) => name.trim().toLowerCase())
          .where((name) => name.isNotEmpty)
          .toSet();
      _selectedServices.addAll(
        widget.services.where(
          (service) => selectedNames.contains(service.name.toLowerCase()),
        ),
      );
    }
    _customerController = TextEditingController(text: initialName);
    _date = appointment?.date ?? widget.initialDate ?? DateTime.now();
    _time = appointment?.time;
  }

  @override
  void dispose() {
    _customerController.dispose();
    super.dispose();
  }

  void _onCustomerTextChanged(String value) {
    final query = value.trim().toLowerCase();
    setState(() {
      _customer = null;
      if (query.isEmpty) {
        _filteredCustomers = [];
        _showSuggestions = false;
      } else {
        _filteredCustomers = widget.customers
            .where((c) =>
                c.name.toLowerCase().contains(query) ||
                c.phone.replaceAll(RegExp(r'\D'), '').contains(query))
            .take(6)
            .toList();
        _showSuggestions = _filteredCustomers.isNotEmpty;
      }
    });
  }

  String get _customerName => _customerController.text.trim();

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      scrollable: true,
      title: Text(
          widget.appointment == null ? 'New Appointment' : 'Edit Appointment'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // â”€â”€ Customer field: type or select â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: _customerController,
                decoration: const InputDecoration(
                  labelText: 'Customer',
                  hintText: 'Type or select customer',
                  suffixIcon: Icon(Icons.person_search_outlined),
                ),
                onChanged: _onCustomerTextChanged,
                onTap: () {
                  if (_customerController.text.trim().isNotEmpty) {
                    _onCustomerTextChanged(_customerController.text);
                  }
                },
              ),
              if (_showSuggestions && _filteredCustomers.isNotEmpty)
                Container(
                  margin: const EdgeInsets.only(top: 4),
                  decoration: BoxDecoration(
                    color: Theme.of(context).cardColor,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: Theme.of(context).colorScheme.primary.withOpacity(0.2),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withOpacity(0.08),
                        blurRadius: 8,
                        offset: const Offset(0, 3),
                      ),
                    ],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final c in _filteredCustomers)
                        ListTile(
                          dense: true,
                          leading: CircleAvatar(
                            radius: 14,
                            backgroundColor: Theme.of(context).colorScheme.primary.withOpacity(0.12),
                            child: Text(
                              c.name.isNotEmpty ? c.name[0].toUpperCase() : '?',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                                color: Theme.of(context).colorScheme.primary,
                              ),
                            ),
                          ),
                          title: Text(c.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                          subtitle: c.phone.isNotEmpty
                              ? Text(c.phone, style: const TextStyle(fontSize: 11))
                              : null,
                          onTap: () {
                            setState(() {
                              _customer = c;
                              _customerController.text = c.name;
                              _showSuggestions = false;
                              _filteredCustomers = [];
                            });
                          },
                        ),
                    ],
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: _pickServices,
            child: InputDecorator(
              decoration: const InputDecoration(
                labelText: 'Services',
                suffixIcon: Icon(Icons.arrow_drop_down),
              ),
              child: Text(
                _selectedServices.isEmpty
                    ? 'Select services'
                    : _selectedServices
                        .map((service) => service.name)
                        .join(', '),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: _selectedServices.isEmpty
                      ? _mutedTextColor(context)
                      : Theme.of(context).colorScheme.onSurface,
                  fontWeight: FontWeight.w700,
                ),
                softWrap: false,
              ),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 48),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                  onPressed: () async {
                    final picked = await showDatePicker(
                        context: context,
                        initialDate: _date,
                        firstDate:
                            DateTime.now().subtract(const Duration(days: 365)),
                        lastDate:
                            DateTime.now().add(const Duration(days: 365)));
                    if (picked != null) setState(() => _date = picked);
                  },
                  icon: const Icon(Icons.calendar_today, size: 18),
                  label: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text('${_date.day}/${_date.month}/${_date.year}'),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 48),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                  onPressed: () async {
                    final picked = await showTimePicker(
                        context: context,
                        initialTime: _time ?? TimeOfDay.now());
                    if (picked != null) setState(() => _time = picked);
                  },
                  icon: const Icon(Icons.schedule, size: 18),
                  label: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(_time?.format(context) ?? 'Select time'),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel')),
        FilledButton(
          onPressed: _customerName.isEmpty ||
                  _selectedServices.isEmpty ||
                  _time == null
              ? null
              : () => Navigator.pop(
                  context,
                  Appointment(
                      _customerName,
                      _selectedServices
                          .map((service) => service.name)
                          .join(', '),
                      _date,
                      _time!,
                      widget.appointment?.status ?? 'Pending')),
          child: const Text('Save'),
        ),
      ],
    );
  }

  Future<void> _pickServices() async {
    final selected = await showDialog<List<ParlourService>>(
      context: context,
      builder: (context) => _ServiceMultiSelectDialog(
        services: widget.services,
        selectedServices: _selectedServices,
      ),
    );
    if (selected == null) return;
    setState(() {
      _selectedServices
        ..clear()
        ..addAll(selected);
    });
  }
}

class _ServiceMultiSelectDialog extends StatefulWidget {
  const _ServiceMultiSelectDialog({
    required this.services,
    required this.selectedServices,
  });

  final List<ParlourService> services;
  final List<ParlourService> selectedServices;

  @override
  State<_ServiceMultiSelectDialog> createState() =>
      _ServiceMultiSelectDialogState();
}

class _ServiceMultiSelectDialogState extends State<_ServiceMultiSelectDialog> {
  late final Set<String> _selectedNames;

  @override
  void initState() {
    super.initState();
    _selectedNames =
        widget.selectedServices.map((service) => service.name).toSet();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Select Services'),
      content: SizedBox(
        width: double.maxFinite,
        height: 380,
        child: widget.services.isEmpty
            ? const Center(child: Text('No services available'))
            : ListView.builder(
                itemCount: widget.services.length,
                itemBuilder: (context, index) {
                  final service = widget.services[index];
                  final selected = _selectedNames.contains(service.name);
                  return CheckboxListTile(
                    value: selected,
                    title: Text(
                      service.name,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    subtitle: Text('${service.durationMinutes} min'),
                    controlAffinity: ListTileControlAffinity.leading,
                    onChanged: (value) {
                      setState(() {
                        if (value == true) {
                          _selectedNames.add(service.name);
                        } else {
                          _selectedNames.remove(service.name);
                        }
                      });
                    },
                  );
                },
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () {
            final selected = widget.services
                .where((service) => _selectedNames.contains(service.name))
                .toList();
            Navigator.pop(context, selected);
          },
          child: Text('Apply (${_selectedNames.length})'),
        ),
      ],
    );
  }
}

class _PurchaseDialog extends StatefulWidget {
  const _PurchaseDialog({
    super.key,
    this.purchase,
    this.invoiceId,
    this.existingItems,
  });

  final PurchaseItem? purchase;
  final String? invoiceId;
  final List<PurchaseItem>? existingItems;

  @override
  State<_PurchaseDialog> createState() => _PurchaseDialogState();
}

class _PurchaseDialogState extends State<_PurchaseDialog> {
  late final TextEditingController _dealerController;
  final List<_PurchaseLineControllers> _items = [];
  late DateTime _dateTime;
  late PaymentMode _paymentMode;

  bool get _isEditing => widget.existingItems != null || widget.purchase != null;

  @override
  void initState() {
    super.initState();
    final itemsList = widget.existingItems ??
        (widget.purchase != null ? [widget.purchase!] : null);

    if (itemsList != null && itemsList.isNotEmpty) {
      final first = itemsList.first;
      _dealerController = TextEditingController(text: first.dealer);
      _dateTime = first.dateTime;
      _paymentMode = first.paymentMode;
      for (final it in itemsList) {
        _items.add(_PurchaseLineControllers(
          itemName: it.itemName,
          unitPrice: it.unitPrice.toStringAsFixed(0),
          quantity: _formatQuantity(it.quantity),
        ));
      }
    } else {
      _dealerController = TextEditingController();
      _items.add(_PurchaseLineControllers(quantity: '1'));
      _dateTime = DateTime.now();
      _paymentMode = PaymentMode.cash;
    }
  }

  @override
  void dispose() {
    _dealerController.dispose();
    for (final item in _items) {
      item.dispose();
    }
    super.dispose();
  }

  void _addItemRow() {
    setState(() => _items.add(_PurchaseLineControllers(quantity: '1')));
  }

  void _removeItemRow(int index) {
    if (_items.length == 1) return;
    final removed = _items.removeAt(index);
    removed.dispose();
    setState(() {});
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _dateTime,
      firstDate: DateTime(2020),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );
    if (picked == null) return;
    setState(() {
      _dateTime = DateTime(
        picked.year,
        picked.month,
        picked.day,
        _dateTime.hour,
        _dateTime.minute,
      );
    });
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(_dateTime),
    );
    if (picked == null) return;
    setState(() {
      _dateTime = DateTime(
        _dateTime.year,
        _dateTime.month,
        _dateTime.day,
        picked.hour,
        picked.minute,
      );
    });
  }

  void _save() {
    final purchases = <PurchaseItem>[];
    final dealer = _dealerController.text.trim();
    final nowId = DateTime.now().microsecondsSinceEpoch;
    final invoiceId = widget.invoiceId ??
        widget.existingItems?.firstOrNull?.invoiceId ??
        widget.purchase?.invoiceId ??
        'PI-001';

    for (var i = 0; i < _items.length; i++) {
      final line = _items[i];
      final itemName = line.item.text.trim();
      final unitPrice = double.tryParse(line.price.text.trim()) ?? 0;
      final quantity = double.tryParse(line.quantity.text.trim()) ?? 0;
      if (itemName.isEmpty || unitPrice < 0 || quantity <= 0) continue;

      purchases.add(
        PurchaseItem(
          id: i < (widget.existingItems?.length ?? 0)
              ? widget.existingItems![i].id
              : (widget.purchase?.id ?? 'P-${nowId + i}'),
          invoiceId: invoiceId,
          itemName: itemName,
          dealer: dealer,
          unitPrice: unitPrice,
          quantity: quantity,
          dateTime: _dateTime,
          paymentMode: _paymentMode,
        ),
      );
    }

    if (purchases.isEmpty) return;

    Navigator.pop(
      context,
      purchases,
    );
  }

  @override
  Widget build(BuildContext context) {
    final date =
        '${_dateTime.day.toString().padLeft(2, '0')}/${_dateTime.month.toString().padLeft(2, '0')}/${_dateTime.year}';
    final time = TimeOfDay.fromDateTime(_dateTime).format(context);

    final displayInvoiceId = widget.invoiceId ??
        widget.existingItems?.firstOrNull?.invoiceId ??
        widget.purchase?.invoiceId ??
        'PI-001';

    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
      title: Row(
        children: [
          Expanded(
            child: Text(
              _isEditing ? 'Edit Purchase Bill' : 'New Purchase Bill',
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: const Color(0xffbe185d).withOpacity(0.12),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              '#$displayInvoiceId',
              style: const TextStyle(
                color: Color(0xffbe185d),
                fontSize: 12,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _dealerController,
              decoration: const InputDecoration(
                labelText: 'Dealer',
                prefixIcon: Icon(Icons.storefront_outlined),
              ),
              textInputAction: TextInputAction.next,
            ),
            const SizedBox(height: 10),
            const Align(alignment: Alignment.centerLeft, child: Text('Items', style: TextStyle(fontWeight: FontWeight.w800))),
            const SizedBox(height: 8),
            ..._items.asMap().entries.map((entry) {
              final index = entry.key;
              final line = entry.value;
              return Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Theme.of(context)
                        .colorScheme
                        .surfaceContainerHighest
                        .withValues(alpha: 0.35),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.grey.shade300),
                  ),
                  child: Column(
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: line.item,
                              decoration: InputDecoration(
                                labelText: 'Item ${index + 1}',
                                prefixIcon:
                                    const Icon(Icons.inventory_2_outlined),
                              ),
                              textInputAction: TextInputAction.next,
                            ),
                          ),
                          if (_items.length > 1) ...[
                            const SizedBox(width: 6),
                            IconButton(
                              tooltip: 'Remove item',
                              onPressed: () => _removeItemRow(index),
                              icon: const Icon(Icons.close),
                              color: Colors.red,
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: line.price,
                              decoration: const InputDecoration(
                                labelText: 'Price',
                                prefixText: 'Rs. ',
                              ),
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                decimal: true,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: TextField(
                              controller: line.quantity,
                              decoration:
                                  const InputDecoration(labelText: 'Quantity'),
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                decimal: true,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              );
            }),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _addItemRow,
                icon: const Icon(Icons.add),
                label: const Text('Add Item'),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _pickDate,
                    icon: const Icon(Icons.calendar_today, size: 18),
                    label: FittedBox(child: Text(date)),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _pickTime,
                    icon: const Icon(Icons.schedule, size: 18),
                    label: FittedBox(child: Text(time)),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<PaymentMode>(
              value: _paymentMode,
              decoration: const InputDecoration(
                labelText: 'Payment Mode',
                prefixIcon: Icon(Icons.payments_outlined),
              ),
              items: const [
                DropdownMenuItem(
                  value: PaymentMode.cash,
                  child: Text('Cash'),
                ),
                DropdownMenuItem(
                  value: PaymentMode.online,
                  child: Text('Online'),
                ),
              ],
              onChanged: (value) {
                if (value != null) setState(() => _paymentMode = value);
              },
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _save,
          child: const Text('Save'),
        ),
      ],
    );
  }
}

class _PurchaseLineControllers {
  _PurchaseLineControllers({
    String itemName = '',
    String unitPrice = '',
    String quantity = '1',
  })  : item = TextEditingController(text: itemName),
        price = TextEditingController(text: unitPrice),
        quantity = TextEditingController(text: quantity);

  final TextEditingController item;
  final TextEditingController price;
  final TextEditingController quantity;

  void dispose() {
    item.dispose();
    price.dispose();
    quantity.dispose();
  }
}

class _InvestmentDialog extends StatefulWidget {
  const _InvestmentDialog({this.transaction});

  final InvestmentTransaction? transaction;

  @override
  State<_InvestmentDialog> createState() => _InvestmentDialogState();
}

class _InvestmentDialogState extends State<_InvestmentDialog> {
  late final TextEditingController _titleController;
  late final TextEditingController _amountController;
  late final TextEditingController _noteController;
  late InvestmentType _type;
  late PaymentMode _paymentMode;
  late DateTime _dateTime;

  bool get _isEditing => widget.transaction != null;

  @override
  void initState() {
    super.initState();
    final t = widget.transaction;
    _titleController = TextEditingController(text: t?.title ?? '');
    _amountController = TextEditingController(
      text: t != null ? t.amount.toStringAsFixed(0) : '',
    );
    _noteController = TextEditingController(text: t?.note ?? '');
    _type = t?.type ?? InvestmentType.credit;
    _paymentMode = t?.paymentMode ?? PaymentMode.cash;
    _dateTime = t?.dateTime ?? DateTime.now();
  }

  @override
  void dispose() {
    _titleController.dispose();
    _amountController.dispose();
    _noteController.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _dateTime,
      firstDate: DateTime(2020),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );
    if (picked == null) return;
    setState(() {
      _dateTime = DateTime(
        picked.year,
        picked.month,
        picked.day,
        _dateTime.hour,
        _dateTime.minute,
      );
    });
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(_dateTime),
    );
    if (picked == null) return;
    setState(() {
      _dateTime = DateTime(
        _dateTime.year,
        _dateTime.month,
        _dateTime.day,
        picked.hour,
        picked.minute,
      );
    });
  }

  void _save() {
    final amount = double.tryParse(_amountController.text.trim());
    if (amount == null || amount <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text('Please enter a valid amount greater than 0.')),
      );
      return;
    }

    var title = _titleController.text.trim();
    if (title.isEmpty) {
      title = _type == InvestmentType.credit ? 'Investment' : 'Debit Expense';
    }

    final nowId = DateTime.now().microsecondsSinceEpoch;
    final item = InvestmentTransaction(
      id: widget.transaction?.id ?? 'INV-$nowId',
      title: title,
      amount: amount,
      type: _type,
      paymentMode: _paymentMode,
      dateTime: _dateTime,
      note: _noteController.text.trim(),
    );

    Navigator.pop(context, item);
  }

  @override
  Widget build(BuildContext context) {
    final date =
        '${_dateTime.day.toString().padLeft(2, '0')}/${_dateTime.month.toString().padLeft(2, '0')}/${_dateTime.year}';
    final time = TimeOfDay.fromDateTime(_dateTime).format(context);

    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
      title: Text(_isEditing ? 'Edit Transaction' : 'New Investment Entry'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SegmentedButton<InvestmentType>(
              segments: const [
                ButtonSegment(
                  value: InvestmentType.credit,
                  icon:
                      Icon(Icons.south_west_rounded, color: Color(0xff059669)),
                  label: Text('Invest (Credit)'),
                ),
                ButtonSegment(
                  value: InvestmentType.debit,
                  icon:
                      Icon(Icons.north_east_rounded, color: Color(0xffdc2626)),
                  label: Text('Debit'),
                ),
              ],
              selected: {_type},
              onSelectionChanged: (selection) =>
                  setState(() => _type = selection.first),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _amountController,
              decoration: const InputDecoration(
                labelText: 'Amount',
                prefixText: 'Rs. ',
                prefixIcon: Icon(Icons.currency_rupee_rounded),
              ),
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              autofocus: !_isEditing,
              textInputAction: TextInputAction.next,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _titleController,
              decoration: InputDecoration(
                labelText: _type == InvestmentType.credit
                    ? 'Title / Source (e.g. Self Invest, Capital)'
                    : 'Title / Purpose (e.g. Equipment, Personal Draw)',
                prefixIcon: const Icon(Icons.edit_note_rounded),
              ),
              textInputAction: TextInputAction.next,
            ),
            const SizedBox(height: 8),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: (_type == InvestmentType.credit
                        ? [
                            'Self Invest',
                            'Parlour Capital',
                            'Partner Fund',
                            'Deposit'
                          ]
                        : [
                            'Equipment',
                            'Renovation',
                            'Personal Draw',
                            'Withdrawal'
                          ])
                    .map((suggestion) {
                  return Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ActionChip(
                      label: Text(suggestion,
                          style: const TextStyle(fontSize: 11)),
                      padding: EdgeInsets.zero,
                      onPressed: () => _titleController.text = suggestion,
                    ),
                  );
                }).toList(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _noteController,
              decoration: const InputDecoration(
                labelText: 'Note / Remarks (Optional)',
                prefixIcon: Icon(Icons.notes_rounded),
              ),
              maxLines: 2,
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _pickDate,
                    icon: const Icon(Icons.calendar_today, size: 16),
                    label: Text(date, style: const TextStyle(fontSize: 12)),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _pickTime,
                    icon: const Icon(Icons.access_time, size: 16),
                    label: Text(time, style: const TextStyle(fontSize: 12)),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            SegmentedButton<PaymentMode>(
              segments: const [
                ButtonSegment(
                  value: PaymentMode.cash,
                  icon: Icon(Icons.payments_outlined),
                  label: Text('Cash'),
                ),
                ButtonSegment(
                  value: PaymentMode.online,
                  icon: Icon(Icons.account_balance_wallet_outlined),
                  label: Text('Online'),
                ),
              ],
              selected: {_paymentMode},
              onSelectionChanged: (selection) =>
                  setState(() => _paymentMode = selection.first),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _save,
          child: Text(_isEditing ? 'Update' : 'Save'),
        ),
      ],
    );
  }
}

class _BillDialog extends StatefulWidget {
  const _BillDialog({
    required this.customers,
    required this.services,
    this.bill,
    this.initialCustomer,
    this.invoiceId,
  });

  final List<Customer> customers;
  final List<ParlourService> services;
  final Bill? bill;
  final Customer? initialCustomer;
  final String? invoiceId;

  @override
  State<_BillDialog> createState() => _BillDialogState();
}

class _BillDialogState extends State<_BillDialog> {
  Customer? _customer;
  late final TextEditingController _customerController;
  final List<ParlourService> _selectedServices = [];
  // Custom prices: service name -> overridden price (defaults to service.price)
  final Map<String, double> _customPrices = {};
  final Map<String, TextEditingController> _priceControllers = {};
  final Map<String, FocusNode> _priceFocusNodes = {};
  List<Customer> _filteredCustomers = [];
  bool _showCustomerSuggestions = false;
  PaymentMode? _paymentMode;
  DateTime _dateTime = DateTime.now();
  String _serviceSearch = '';

  @override
  void initState() {
    super.initState();
    final bill = widget.bill;
    // When editing an existing bill, pre-select its customer.
    // When creating a new bill, use initialCustomer if provided, else empty.
    _customer = bill == null
        ? widget.initialCustomer
        : widget.customers
            .where((c) => c.name == bill.customerName)
            .firstOrNull;
    _customerController = TextEditingController(text: _customer?.name ?? '');
    _dateTime = bill?.date ?? DateTime.now();
    // Default payment mode to Cash for quick 1-tap checkout; user can switch anytime
    _paymentMode = (bill != null) ? bill.paymentMode : PaymentMode.cash;
    if (bill != null) {
      _selectedServices.addAll(
        widget.services
            .where((service) => bill.services.contains(service.name)),
      );
      // Restore custom prices from saved bill servicePrices,
      // fall back to even distribution of total if not stored yet
      for (final service in _selectedServices) {
        final savedPrice = bill.servicePrices[service.name];
        if (savedPrice != null) {
          _customPrices[service.name] = savedPrice;
        } else if (_selectedServices.isNotEmpty) {
          // Old bill: distribute total evenly across services
          _customPrices[service.name] = bill.total / _selectedServices.length;
        }
      }
    }
  }

  @override
  void dispose() {
    _customerController.dispose();
    for (final controller in _priceControllers.values) {
      controller.dispose();
    }
    for (final fn in _priceFocusNodes.values) {
      fn.dispose();
    }
    super.dispose();
  }

  void _onCustomerSearchChanged(String value) {
    final query = value.trim().toLowerCase();
    final phoneQuery = query.replaceAll(RegExp(r'\D'), '');
    setState(() {
      _customer = null;
      if (query.isEmpty) {
        _filteredCustomers = [];
        _showCustomerSuggestions = false;
        return;
      }

      _filteredCustomers = widget.customers
          .where((customer) {
            final phone = customer.phone.replaceAll(RegExp(r'\D'), '');
            return customer.name.toLowerCase().contains(query) ||
                (phoneQuery.isNotEmpty && phone.contains(phoneQuery));
          })
          .take(6)
          .toList();
      _showCustomerSuggestions = _filteredCustomers.isNotEmpty;
    });
  }

  void _selectCustomer(Customer customer) {
    setState(() {
      _customer = customer;
      _customerController.text = customer.name;
      _filteredCustomers = [];
      _showCustomerSuggestions = false;
    });
  }

  FocusNode _priceFocusNodeFor(ParlourService service) {
    return _priceFocusNodes.putIfAbsent(service.name, () {
      final fn = FocusNode();
      fn.addListener(() {
        if (mounted) setState(() {});
      });
      return fn;
    });
  }

  TextEditingController _priceControllerFor(ParlourService service) {
    return _priceControllers.putIfAbsent(service.name, () {
      final price = _customPrices[service.name] ?? service.price;
      final initialText = (price > 0 || (widget.bill != null && _customPrices.containsKey(service.name)))
          ? price.toStringAsFixed(0)
          : (service.price > 0 ? service.price.toStringAsFixed(0) : '');
      final controller = TextEditingController(text: initialText);
      controller.addListener(() {
        final livePrice = double.tryParse(controller.text) ?? 0;
        _customPrices[service.name] = livePrice;
        if (mounted) setState(() {});
      });
      return controller;
    });
  }

  void _onServiceCardTapped(ParlourService service) {
    final wasSelected = _selectedServices.contains(service);
    if (!wasSelected) {
      setState(() {
        _selectedServices.add(service);
        final controller = _priceControllerFor(service);
        if (controller.text.isEmpty || controller.text == '0') {
          controller.text =
              service.price > 0 ? service.price.toStringAsFixed(0) : '';
        }
        _customPrices[service.name] =
            double.tryParse(controller.text) ?? service.price;
      });
    }

    // Auto-focus the last-selected service's price text box and select all text
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final focusNode = _priceFocusNodeFor(service);
      focusNode.requestFocus();
      final controller = _priceControllerFor(service);
      controller.selection = TextSelection(
        baseOffset: 0,
        extentOffset: controller.text.length,
      );
    });
  }

  void _onServiceToggleBadge(ParlourService service) {
    if (_selectedServices.contains(service)) {
      setState(() {
        _selectedServices.remove(service);
      });
      _priceFocusNodeFor(service).unfocus();
    } else {
      _onServiceCardTapped(service);
    }
  }

  double _priceFor(ParlourService service) {
    final controller = _priceControllers[service.name];
    if (controller != null) {
      return double.tryParse(controller.text.trim()) ?? 0;
    }
    return _customPrices[service.name] ?? service.price;
  }

  Future<void> _pickBillDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _dateTime,
      firstDate: DateTime(2020),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );
    if (picked == null) return;
    setState(() {
      _dateTime = DateTime(
        picked.year,
        picked.month,
        picked.day,
        _dateTime.hour,
        _dateTime.minute,
      );
    });
  }

  Future<void> _pickBillTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(_dateTime),
    );
    if (picked == null) return;
    setState(() {
      _dateTime = DateTime(
        _dateTime.year,
        _dateTime.month,
        _dateTime.day,
        picked.hour,
        picked.minute,
      );
    });
  }

  Future<void> _addCustomerFromBill() async {
    final result = await showDialog<Customer>(
      context: context,
      builder: (_) => const _CustomerDialog(),
    );
    if (result == null) return;

    setState(() {
      widget.customers.add(result);
      _customer = result;
      _customerController.text = result.name;
      _filteredCustomers = [];
      _showCustomerSuggestions = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final total =
        _selectedServices.fold<double>(0, (sum, s) => sum + _priceFor(s));
    final billDate =
        '${_dateTime.day.toString().padLeft(2, '0')}/${_dateTime.month.toString().padLeft(2, '0')}/${_dateTime.year}';
    final billTime = TimeOfDay.fromDateTime(_dateTime).format(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final sheetBg = isDark ? const Color(0xff0F172A) : const Color(0xffF8FAFC);
    final cardBg = isDark ? const Color(0xff1E293B) : Colors.white;
    final textDark = isDark ? Colors.white : const Color(0xff0F172A);
    final textMuted = isDark ? const Color(0xff94A3B8) : const Color(0xff64748B);
    final borderColor = isDark ? const Color(0xff334155) : const Color(0xffE2E8F0);
    const brandBlue = Color(0xff18181B);
    final mediaQuery = MediaQuery.of(context);
    final viewInsets = mediaQuery.viewInsets;

    final displayedServices = _serviceSearch.trim().isEmpty
        ? widget.services
        : widget.services
            .where((s) => s.name.toLowerCase().contains(_serviceSearch.trim().toLowerCase()))
            .toList();

    return Container(
      constraints: BoxConstraints(
        maxHeight: mediaQuery.size.height * 0.92,
      ),
      decoration: BoxDecoration(
        color: sheetBg,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.2),
            blurRadius: 24,
            offset: const Offset(0, -6),
          ),
        ],
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.only(bottom: viewInsets.bottom),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // 1. Drag Handle
              Center(
                child: Container(
                  width: 44,
                  height: 4.5,
                  margin: const EdgeInsets.only(top: 10, bottom: 8),
                  decoration: BoxDecoration(
                    color: isDark ? const Color(0xff475569) : const Color(0xffCBD5E1),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ),

              // 2. Modern Header
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 16, 12),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          colors: [Color(0xff0A3663), Color(0xff18181B)],
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                        ),
                        borderRadius: BorderRadius.circular(14),
                        boxShadow: [
                          BoxShadow(
                            color: brandBlue.withOpacity(0.3),
                            blurRadius: 8,
                            offset: const Offset(0, 3),
                          ),
                        ],
                      ),
                      child: const Icon(
                        Icons.receipt_long_rounded,
                        color: Colors.white,
                        size: 22,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Text(
                                widget.bill == null ? 'Create Bill' : 'Edit Bill',
                                style: TextStyle(
                                  fontSize: 19,
                                  fontWeight: FontWeight.w800,
                                  color: textDark,
                                  letterSpacing: -0.3,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                decoration: BoxDecoration(
                                  color: brandBlue.withOpacity(0.12),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  '#${widget.bill?.id ?? widget.invoiceId ?? "001"}',
                                  style: const TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w800,
                                    color: brandBlue,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Quick salon invoice & checkout',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                              color: textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      style: IconButton.styleFrom(
                        backgroundColor: isDark ? const Color(0xff1E293B) : const Color(0xffE2E8F0),
                        shape: const CircleBorder(),
                        padding: const EdgeInsets.all(8),
                      ),
                      icon: Icon(Icons.close_rounded, size: 20, color: textMuted),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ],
                ),
              ),

              Divider(height: 1, thickness: 1, color: borderColor),

              // 3. Scrollable Content
              Flexible(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
                  children: [
                    // â”€â”€ Client Section â”€â”€
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'CLIENT (OPTIONAL)',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.8,
                            color: textMuted,
                          ),
                        ),
                        if (_customer != null)
                          GestureDetector(
                            onTap: () {
                              setState(() {
                                _customer = null;
                                _customerController.clear();
                              });
                            },
                            child: const Text(
                              'Change',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                                color: brandBlue,
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    if (_customer != null)
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: cardBg,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: brandBlue.withOpacity(0.4), width: 1.5),
                          boxShadow: [
                            BoxShadow(
                              color: brandBlue.withOpacity(0.06),
                              blurRadius: 8,
                              offset: const Offset(0, 2),
                            ),
                          ],
                        ),
                        child: Row(
                          children: [
                            CircleAvatar(
                              radius: 20,
                              backgroundColor: brandBlue,
                              child: Text(
                                _customer!.name.isEmpty ? '?' : _customer!.name[0].toUpperCase(),
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 15,
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Text(
                                        _customer!.name,
                                        style: TextStyle(
                                          fontSize: 15,
                                          fontWeight: FontWeight.bold,
                                          color: textDark,
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      const Icon(Icons.check_circle_rounded, color: Colors.green, size: 16),
                                    ],
                                  ),
                                  if (_customer!.phone.isNotEmpty)
                                    Text(
                                      _customer!.phone,
                                      style: TextStyle(fontSize: 12, color: textMuted),
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      )
                    else
                      Container(
                        decoration: BoxDecoration(
                          color: cardBg,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: borderColor, width: 1.2),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withOpacity(0.02),
                              blurRadius: 6,
                              offset: const Offset(0, 2),
                            ),
                          ],
                        ),
                        child: Column(
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: TextField(
                                    controller: _customerController,
                                    style: TextStyle(color: textDark, fontWeight: FontWeight.w600, fontSize: 14),
                                    decoration: InputDecoration(
                                      hintText: 'Customer name or phone (optional)...',
                                      hintStyle: TextStyle(color: textMuted, fontSize: 14, fontWeight: FontWeight.normal),
                                      prefixIcon: const Icon(Icons.person_search_rounded, color: brandBlue, size: 22),
                                      border: InputBorder.none,
                                      enabledBorder: InputBorder.none,
                                      focusedBorder: InputBorder.none,
                                      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                                    ),
                                    onChanged: _onCustomerSearchChanged,
                                    onTap: () {
                                      final text = _customerController.text;
                                      if (text.trim().isNotEmpty) {
                                        _onCustomerSearchChanged(text);
                                      }
                                    },
                                  ),
                                ),
                                IconButton.filledTonal(
                                  tooltip: 'Add new client',
                                  style: IconButton.styleFrom(
                                    backgroundColor: brandBlue.withOpacity(0.12),
                                    foregroundColor: brandBlue,
                                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                                    padding: const EdgeInsets.all(10),
                                  ),
                                  onPressed: _addCustomerFromBill,
                                  icon: const Icon(Icons.person_add_rounded, size: 20),
                                ),
                                const SizedBox(width: 8),
                              ],
                            ),
                            if (_showCustomerSuggestions && _filteredCustomers.isNotEmpty)
                              Container(
                                constraints: const BoxConstraints(maxHeight: 200),
                                decoration: BoxDecoration(
                                  border: Border(top: BorderSide(color: borderColor)),
                                ),
                                child: ListView.separated(
                                  shrinkWrap: true,
                                  padding: const EdgeInsets.symmetric(vertical: 4),
                                  itemCount: _filteredCustomers.length,
                                  separatorBuilder: (_, __) => Divider(height: 1, color: borderColor.withOpacity(0.5)),
                                  itemBuilder: (context, index) {
                                    final customer = _filteredCustomers[index];
                                    return ListTile(
                                      dense: true,
                                      leading: CircleAvatar(
                                        radius: 14,
                                        backgroundColor: brandBlue.withOpacity(0.15),
                                        child: Text(
                                          customer.name.isEmpty ? '?' : customer.name[0].toUpperCase(),
                                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: brandBlue),
                                        ),
                                      ),
                                      title: Text(customer.name, style: TextStyle(fontWeight: FontWeight.w600, color: textDark)),
                                      subtitle: Text(customer.phone, style: TextStyle(fontSize: 11, color: textMuted)),
                                      trailing: const Icon(Icons.arrow_forward_ios_rounded, size: 12, color: Colors.grey),
                                      onTap: () => _selectCustomer(customer),
                                    );
                                  },
                                ),
                              ),
                          ],
                        ),
                      ),

                    const SizedBox(height: 14),

                    // â”€â”€ Date & Time Row â”€â”€
                    Row(
                      children: [
                        Expanded(
                          child: InkWell(
                            onTap: _pickBillDate,
                            borderRadius: BorderRadius.circular(14),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                              decoration: BoxDecoration(
                                color: cardBg,
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(color: borderColor, width: 1.2),
                              ),
                              child: Row(
                                children: [
                                  Container(
                                    padding: const EdgeInsets.all(6),
                                    decoration: BoxDecoration(
                                      color: brandBlue.withOpacity(0.1),
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: const Icon(Icons.calendar_today_rounded, size: 16, color: brandBlue),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text('DATE', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: textMuted, letterSpacing: 0.5)),
                                        Text(billDate, style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: textDark)),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: InkWell(
                            onTap: _pickBillTime,
                            borderRadius: BorderRadius.circular(14),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                              decoration: BoxDecoration(
                                color: cardBg,
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(color: borderColor, width: 1.2),
                              ),
                              child: Row(
                                children: [
                                  Container(
                                    padding: const EdgeInsets.all(6),
                                    decoration: BoxDecoration(
                                      color: brandBlue.withOpacity(0.1),
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: const Icon(Icons.access_time_rounded, size: 16, color: brandBlue),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text('TIME', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: textMuted, letterSpacing: 0.5)),
                                        Text(billTime, style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: textDark)),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),

                    const SizedBox(height: 18),

                    // â”€â”€ Services Header & Search â”€â”€
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Row(
                          children: [
                            Text(
                              'Select Services',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                                color: textDark,
                                letterSpacing: -0.2,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                              decoration: BoxDecoration(
                                color: brandBlue.withOpacity(0.12),
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Text(
                                '${_selectedServices.length}',
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w800,
                                  color: brandBlue,
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (widget.services.length > 5)
                          Text(
                            '${displayedServices.length} items',
                            style: TextStyle(fontSize: 12, color: textMuted),
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),

                    if (widget.services.length > 4)
                      Container(
                        margin: const EdgeInsets.only(bottom: 12),
                        height: 42,
                        decoration: BoxDecoration(
                          color: cardBg,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: borderColor, width: 1.2),
                        ),
                        child: TextField(
                          onChanged: (val) => setState(() => _serviceSearch = val),
                          style: TextStyle(fontSize: 13, color: textDark, fontWeight: FontWeight.w500),
                          decoration: InputDecoration(
                            hintText: 'Search service name (e.g. Eyebrow, Facial)...',
                            hintStyle: TextStyle(fontSize: 13, color: textMuted),
                            prefixIcon: Icon(Icons.search_rounded, size: 18, color: textMuted),
                            border: InputBorder.none,
                            contentPadding: const EdgeInsets.symmetric(vertical: 10),
                          ),
                        ),
                      ),

                    // â”€â”€ Services Square Grid â”€â”€
                    GridView.builder(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      itemCount: displayedServices.length,
                      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: 2,
                        crossAxisSpacing: 10,
                        mainAxisSpacing: 10,
                        childAspectRatio: 1.45,
                      ),
                      itemBuilder: (context, index) {
                        final service = displayedServices[index];
                        final isSelected = _selectedServices.contains(service);
                        return _ServiceSquareCard(
                          key: ValueKey(service.name),
                          service: service,
                          isSelected: isSelected,
                          priceController: _priceControllerFor(service),
                          focusNode: _priceFocusNodeFor(service),
                          onTapCard: () => _onServiceCardTapped(service),
                          onToggleBadge: () => _onServiceToggleBadge(service),
                        );
                      },
                    ),

                    const SizedBox(height: 12),
                  ],
                ),
              ),

              // 4. Sticky Bottom Action Bar with Payment Mode between Total and Create Button
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                decoration: BoxDecoration(
                  color: cardBg,
                  border: Border(top: BorderSide(color: borderColor, width: 1)),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withOpacity(0.06),
                      blurRadius: 10,
                      offset: const Offset(0, -3),
                    ),
                  ],
                ),
                child: Row(
                  children: [
                    // 1. Total Amount (Left)
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'TOTAL',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w800,
                            color: textMuted,
                            letterSpacing: 0.5,
                          ),
                        ),
                        const SizedBox(height: 1),
                        Text(
                          money(total),
                          style: const TextStyle(
                            fontSize: 19,
                            fontWeight: FontWeight.w900,
                            color: brandBlue,
                            letterSpacing: -0.5,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(width: 8),

                    // 2. Cash & Online Options (Between Total Amount & Create Bill Button!)
                    Expanded(
                      child: Container(
                        padding: const EdgeInsets.all(3),
                        decoration: BoxDecoration(
                          color: isDark ? const Color(0xff334155) : const Color(0xffE2E8F0),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: InkWell(
                                onTap: () => setState(() => _paymentMode = PaymentMode.cash),
                                borderRadius: BorderRadius.circular(11),
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 160),
                                  padding: const EdgeInsets.symmetric(vertical: 8),
                                  decoration: BoxDecoration(
                                    color: _paymentMode == PaymentMode.cash ? brandBlue : Colors.transparent,
                                    borderRadius: BorderRadius.circular(11),
                                    boxShadow: _paymentMode == PaymentMode.cash
                                        ? [
                                            BoxShadow(
                                              color: brandBlue.withOpacity(0.3),
                                              blurRadius: 4,
                                              offset: const Offset(0, 1.5),
                                            ),
                                          ]
                                        : null,
                                  ),
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Icon(
                                        Icons.payments_rounded,
                                        size: 15,
                                        color: _paymentMode == PaymentMode.cash ? Colors.white : textDark,
                                      ),
                                      const SizedBox(width: 4),
                                      FittedBox(
                                        child: Text(
                                          'Cash',
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w800,
                                            color: _paymentMode == PaymentMode.cash ? Colors.white : textDark,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 3),
                            Expanded(
                              child: InkWell(
                                onTap: () => setState(() => _paymentMode = PaymentMode.online),
                                borderRadius: BorderRadius.circular(11),
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 160),
                                  padding: const EdgeInsets.symmetric(vertical: 8),
                                  decoration: BoxDecoration(
                                    color: _paymentMode == PaymentMode.online ? brandBlue : Colors.transparent,
                                    borderRadius: BorderRadius.circular(11),
                                    boxShadow: _paymentMode == PaymentMode.online
                                        ? [
                                            BoxShadow(
                                              color: brandBlue.withOpacity(0.3),
                                              blurRadius: 4,
                                              offset: const Offset(0, 1.5),
                                            ),
                                          ]
                                        : null,
                                  ),
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Icon(
                                        Icons.qr_code_scanner_rounded,
                                        size: 15,
                                        color: _paymentMode == PaymentMode.online ? Colors.white : textDark,
                                      ),
                                      const SizedBox(width: 4),
                                      FittedBox(
                                        child: Text(
                                          'Online',
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w800,
                                            color: _paymentMode == PaymentMode.online ? Colors.white : textDark,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),

                    // 3. Create Bill Button (Right)
                    FilledButton(
                      onPressed: _selectedServices.isEmpty || _paymentMode == null
                          ? null
                          : () {
                              final customTotal = _selectedServices.fold<double>(
                                  0, (sum, s) => sum + _priceFor(s));
                              final prices = {
                                for (final s in _selectedServices)
                                  s.name: _priceFor(s)
                              };
                              final clientName = _customer?.name.trim().isNotEmpty == true
                                  ? _customer!.name.trim()
                                  : (_customerController.text.trim().isNotEmpty
                                      ? _customerController.text.trim()
                                      : 'Walk-in');
                              Navigator.pop(
                                context,
                                Bill(
                                  widget.bill?.id ?? widget.invoiceId ?? '001',
                                  clientName,
                                  _selectedServices.map((s) => s.name).toList(),
                                  customTotal,
                                  _dateTime,
                                  _paymentMode!,
                                  prices,
                                ),
                              );
                            },
                      style: FilledButton.styleFrom(
                        backgroundColor: brandBlue,
                        foregroundColor: Colors.white,
                        disabledBackgroundColor: isDark ? const Color(0xff334155) : const Color(0xffCBD5E1),
                        disabledForegroundColor: isDark ? const Color(0xff64748B) : const Color(0xff94A3B8),
                        elevation: 3,
                        shadowColor: brandBlue.withOpacity(0.35),
                        minimumSize: const Size(96, 48),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            widget.bill == null ? 'Create' : 'Update',
                            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                          ),
                          const SizedBox(width: 4),
                          const Icon(Icons.arrow_forward_rounded, size: 16),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

IconData _getServiceIcon(String name) {
  final lower = name.toLowerCase();
  if (lower.contains('hair') || lower.contains('cut') || lower.contains('shave')) {
    return Icons.content_cut_rounded;
  } else if (lower.contains('face') || lower.contains('facial') || lower.contains('cleanup') || lower.contains('eyebrow') || lower.contains('lip')) {
    return Icons.face_retouching_natural_rounded;
  } else if (lower.contains('wax') || lower.contains('spa') || lower.contains('massage') || lower.contains('bleach')) {
    return Icons.spa_rounded;
  } else if (lower.contains('nail') || lower.contains('mehndi') || lower.contains('makeup')) {
    return Icons.brush_rounded;
  }
  return Icons.auto_awesome_rounded;
}

/// One modern square card for a service in grid
class _ServiceSquareCard extends StatefulWidget {
  final ParlourService service;
  final bool isSelected;
  final TextEditingController priceController;
  final FocusNode focusNode;
  final VoidCallback onTapCard;
  final VoidCallback onToggleBadge;

  const _ServiceSquareCard({
    super.key,
    required this.service,
    required this.isSelected,
    required this.priceController,
    required this.focusNode,
    required this.onTapCard,
    required this.onToggleBadge,
  });

  @override
  State<_ServiceSquareCard> createState() => _ServiceSquareCardState();
}

class _ServiceSquareCardState extends State<_ServiceSquareCard> {
  @override
  void initState() {
    super.initState();
    widget.focusNode.addListener(_onFocusChange);
  }

  @override
  void didUpdateWidget(covariant _ServiceSquareCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      oldWidget.focusNode.removeListener(_onFocusChange);
      widget.focusNode.addListener(_onFocusChange);
    }
  }

  @override
  void dispose() {
    widget.focusNode.removeListener(_onFocusChange);
    super.dispose();
  }

  void _onFocusChange() {
    if (mounted) setState(() {});
  }

  void _commit() {
    final text = widget.priceController.text.trim();
    if (text.isEmpty) {
      widget.priceController.text = widget.service.price > 0
          ? widget.service.price.toStringAsFixed(0)
          : '0';
    }
  }

  @override
  Widget build(BuildContext context) {
    const brandBlue = Color(0xff18181B);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final livePrice =
        double.tryParse(widget.priceController.text) ?? widget.service.price;
    final isCustom = widget.isSelected && livePrice != widget.service.price;
    final cardBg = isDark ? const Color(0xff1E293B) : Colors.white;
    final textDark = isDark ? Colors.white : const Color(0xff0F172A);
    final textMuted = isDark ? const Color(0xff94A3B8) : const Color(0xff64748B);
    final borderColor = isDark ? const Color(0xff334155) : const Color(0xffE2E8F0);
    final iconData = _getServiceIcon(widget.service.name);
    final isFocused = widget.focusNode.hasFocus;

    return AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      decoration: BoxDecoration(
        color: widget.isSelected
            ? (isDark ? const Color(0xff0C2A4A) : const Color(0xffF6F7FB))
            : cardBg,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isFocused
              ? brandBlue
              : (widget.isSelected ? brandBlue.withOpacity(0.8) : borderColor),
          width: isFocused ? 2.2 : (widget.isSelected ? 1.8 : 1.2),
        ),
        boxShadow: [
          BoxShadow(
            color: isFocused
                ? brandBlue.withOpacity(0.25)
                : (widget.isSelected
                    ? brandBlue.withOpacity(0.12)
                    : Colors.black.withOpacity(0.03)),
            blurRadius: isFocused ? 10 : (widget.isSelected ? 8 : 4),
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: widget.onTapCard,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                // Top Row: Icon + Check badge
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: widget.isSelected
                            ? brandBlue.withOpacity(0.15)
                            : (isDark ? const Color(0xff334155) : const Color(0xffF1F5F9)),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(
                        iconData,
                        size: 20,
                        color: widget.isSelected ? brandBlue : textMuted,
                      ),
                    ),
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: widget.onToggleBadge,
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(
                          color: widget.isSelected ? brandBlue : Colors.transparent,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: widget.isSelected
                                ? brandBlue
                                : (isDark ? const Color(0xff64748B) : const Color(0xff94A3B8)),
                            width: 1.8,
                          ),
                        ),
                        child: widget.isSelected
                            ? const Icon(Icons.check_rounded, color: Colors.white, size: 18)
                            : null,
                      ),
                    ),
                  ],
                ),

                const Spacer(),

                // Middle: Service Name
                Text(
                  widget.service.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: widget.isSelected ? FontWeight.w800 : FontWeight.w600,
                    color: textDark,
                    height: 1.2,
                  ),
                ),

                const SizedBox(height: 6),

                // Bottom: Price or Custom Price Editor
                if (!widget.isSelected)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: isDark ? const Color(0xff334155) : const Color(0xffF1F5F9),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      'Rs. ${widget.service.price.toStringAsFixed(0)}',
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                        color: brandBlue,
                      ),
                    ),
                  )
                else
                  Container(
                    height: 34,
                    decoration: BoxDecoration(
                      color: isDark ? const Color(0xff0F172A) : Colors.white,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: isFocused
                            ? brandBlue
                            : (isCustom ? Colors.amber.shade700 : brandBlue.withOpacity(0.5)),
                        width: isFocused ? 2.0 : 1.4,
                      ),
                      boxShadow: isFocused
                          ? [
                              BoxShadow(
                                color: brandBlue.withOpacity(0.25),
                                blurRadius: 6,
                                offset: const Offset(0, 1),
                              ),
                            ]
                          : null,
                    ),
                    child: Row(
                      children: [
                        const Padding(
                          padding: EdgeInsets.only(left: 6),
                          child: Text(
                            'Rs.',
                            style: TextStyle(
                              color: brandBlue,
                              fontWeight: FontWeight.w900,
                              fontSize: 12,
                            ),
                          ),
                        ),
                        Expanded(
                          child: TextField(
                            focusNode: widget.focusNode,
                            controller: widget.priceController,
                            keyboardType: const TextInputType.numberWithOptions(decimal: true),
                            inputFormatters: [
                              FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d{0,2}')),
                            ],
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 13.5,
                              color: isCustom
                                  ? Colors.amber.shade900
                                  : (isDark ? Colors.white : brandBlue),
                            ),
                            decoration: const InputDecoration(
                              isDense: true,
                              hintText: '0',
                              contentPadding: EdgeInsets.symmetric(vertical: 6, horizontal: 2),
                              border: InputBorder.none,
                            ),
                            onTap: () {
                              widget.priceController.selection = TextSelection(
                                baseOffset: 0,
                                extentOffset: widget.priceController.text.length,
                              );
                            },
                            onSubmitted: (_) => _commit(),
                            onEditingComplete: _commit,
                            onTapOutside: (_) => _commit(),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: Icon(
                            Icons.edit_rounded,
                            size: 12,
                            color: isFocused
                                ? brandBlue
                                : (isCustom ? Colors.amber.shade700 : brandBlue.withOpacity(0.5)),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}


class _Metric {
  const _Metric(
    this.label,
    this.value,
    this.icon,
    this.color, {
    this.onTap,
  });

  final String label;
  final String value;
  final IconData icon;
  final Color color;
  final VoidCallback? onTap;
}

String money(double amount) => 'Rs. ${amount.toStringAsFixed(0)}';

bool _isDateInRange(DateTime date, DateTime start, DateTime end) {
  final normalizedDate = DateTime(date.year, date.month, date.day);
  final normalizedStart = DateTime(start.year, start.month, start.day);
  final normalizedEnd = DateTime(end.year, end.month, end.day);
  return !normalizedDate.isBefore(normalizedStart) &&
      !normalizedDate.isAfter(normalizedEnd);
}

String _shortDate(DateTime date) {
  final day = date.day.toString().padLeft(2, '0');
  final month = date.month.toString().padLeft(2, '0');
  return '$day/$month/${date.year}';
}

class _CustomerDetailsPage extends StatefulWidget {
  const _CustomerDetailsPage({
    required this.customer,
    required this.bills,
    required this.onUpdated,
    this.onAddBill,
    this.isStaffMode = false,
  });

  final Customer customer;
  final List<Bill> bills;
  final Future<void> Function(Customer customer) onUpdated;
  final VoidCallback? onAddBill;
  final bool isStaffMode;

  @override
  State<_CustomerDetailsPage> createState() => _CustomerDetailsPageState();
}

class _CustomerDetailsPageState extends State<_CustomerDetailsPage> {
  late Customer _customer;

  @override
  void initState() {
    super.initState();
    _customer = widget.customer;
  }

  Future<void> _editCustomer() async {
    final result = await showDialog<Customer>(
      context: context,
      builder: (context) => _CustomerDialog(customer: _customer),
    );
    if (result == null) return;

    await widget.onUpdated(result);
    setState(() => _customer = result);
  }

  @override
  Widget build(BuildContext context) {
    final customer = _customer;
    final primary = Theme.of(context).colorScheme.primary;

    // Bills for this customer
    final customerBills = widget.bills
        .where((b) => b.customerName == customer.name)
        .toList()
      ..sort((a, b) => b.date.compareTo(a.date));

    final totalSpent = customerBills
        .where((b) => !b.isCancelled)
        .fold<double>(0, (sum, b) => sum + b.total);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Client Details'),
        actions: [
          if (!widget.isStaffMode)
            IconButton(
              tooltip: 'Edit client',
              icon: const Icon(Icons.edit_outlined),
              onPressed: _editCustomer,
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          // â”€â”€ Avatar + name â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
          Center(
            child: CircleAvatar(
              radius: 50,
              backgroundColor: primary.withOpacity(0.1),
              child: Text(
                  customer.name.isEmpty ? '?' : customer.name[0].toUpperCase(),
                  style: TextStyle(
                      fontSize: 40,
                      fontWeight: FontWeight.bold,
                      color: primary)),
            ),
          ),
          const SizedBox(height: 16),
          Center(
              child: Text(customer.name,
                  style: const TextStyle(
                      fontSize: 24, fontWeight: FontWeight.bold))),
          const SizedBox(height: 24),

          // â”€â”€ Stats row: orders + total spent â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
          Row(
            children: [
              Expanded(
                child: _StatCard(
                  icon: Icons.receipt_long_outlined,
                  label: 'Total Orders',
                  value: customerBills.length.toString(),
                  color: const Color(0xff7c3aed),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _StatCard(
                  icon: Icons.currency_rupee,
                  label: 'Total Spent',
                  value: 'Rs. ${totalSpent.toStringAsFixed(0)}',
                  color: const Color(0xff0f766e),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),

          // â”€â”€ Contact info â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
          _DetailRow(
              icon: Icons.phone, label: 'Phone Number', value: customer.phone),
          const SizedBox(height: 12),
          _DetailRow(
              icon: Icons.note,
              label: 'Notes',
              value:
                  customer.note.isEmpty ? 'No notes provided' : customer.note),
          if (customer.referredBy.isNotEmpty) ...[
            const SizedBox(height: 12),
            _DetailRow(
                icon: Icons.handshake,
                label: 'Referred By',
                value: customer.referredBy),
          ],

          // â”€â”€ Bills history â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
          const SizedBox(height: 20),
          Row(
            children: [
              Text('Bills History',
                  style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                      color: Theme.of(context).colorScheme.onSurface)),
              const Spacer(),
              Text(
                  '${customerBills.length} bill${customerBills.length == 1 ? '' : 's'}',
                  style: TextStyle(color: Colors.grey.shade500, fontSize: 13)),
            ],
          ),
          const SizedBox(height: 8),
          if (customerBills.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 20),
              child: Center(
                child: Text('No bills yet',
                    style: TextStyle(color: Colors.grey.shade400)),
              ),
            )
          else
            ...customerBills.map((bill) => _BillTileV2(bill: bill)),

          const SizedBox(height: 24),

          // â”€â”€ Action buttons â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
          Row(
            children: [
              if (widget.onAddBill != null) ...[
                Expanded(
                  child: FilledButton.icon(
                    onPressed: () => widget.onAddBill?.call(),
                    icon: const Icon(Icons.receipt_long_outlined),
                    label: const Text('Create Bill'),
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                    ),
                  ),
                ),
                if (customer.phone.isNotEmpty) const SizedBox(width: 12),
              ],
              if (customer.phone.isNotEmpty)
                Expanded(
                  child: FilledButton.icon(
                    onPressed: () async {
                      final url = Uri.parse('tel:${customer.phone}');
                      if (await canLaunchUrl(url)) await launchUrl(url);
                    },
                    icon: const Icon(Icons.call),
                    label: const Text('Call Customer'),
                    style: FilledButton.styleFrom(
                        backgroundColor: Colors.green.shade600,
                        padding: const EdgeInsets.symmetric(vertical: 16)),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Color _apptStatusColor(String status) {
    switch (status.toLowerCase()) {
      case 'confirmed':
        return Colors.green;
      case 'pending':
        return Colors.orange;
      case 'cancelled':
        return Colors.red;
      default:
        return Colors.blue;
    }
  }
}

class _StatCard extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final Color color;

  const _StatCard({
    required this.icon,
    required this.label,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _cardColor(context),
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
              color: _isDarkMode(context)
                  ? Colors.black.withOpacity(0.25)
                  : color.withOpacity(0.1),
              blurRadius: 12,
              offset: const Offset(0, 4))
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
                color: color.withOpacity(0.1), shape: BoxShape.circle),
            child: Icon(icon, color: color, size: 20),
          ),
          const SizedBox(height: 10),
          Text(value,
              style: TextStyle(
                  fontWeight: FontWeight.bold, fontSize: 18, color: color)),
          const SizedBox(height: 2),
          Text(label,
              style: TextStyle(color: _mutedTextColor(context), fontSize: 12)),
        ],
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  const _DetailRow(
      {required this.icon,
      required this.label,
      required this.value,
      this.valueColor});
  final IconData icon;
  final String label;
  final String value;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
          color: _cardColor(context),
          borderRadius: BorderRadius.circular(20),
          boxShadow: [
            BoxShadow(
                color: _softShadowColor(context),
                blurRadius: 10,
                offset: const Offset(0, 4))
          ]),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.primary.withOpacity(0.08),
                shape: BoxShape.circle),
            child: Icon(icon,
                color: Theme.of(context).colorScheme.primary, size: 20),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label,
                    style: TextStyle(
                        color: _mutedTextColor(context),
                        fontSize: 13,
                        fontWeight: FontWeight.w600)),
                const SizedBox(height: 4),
                Text(value,
                    style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: valueColor ??
                            Theme.of(context).colorScheme.onSurface)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
