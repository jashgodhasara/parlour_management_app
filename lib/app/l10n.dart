import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum AppLanguage { en, gu, hi }

/// Global language notifier for English / Gujarati / Hindi UI switching.
final ValueNotifier<AppLanguage> appLanguage = ValueNotifier(AppLanguage.en);

const _langPrefsKey = 'parlour_pro_language';

Future<void> loadSavedLanguage() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_langPrefsKey);
    appLanguage.value = switch (saved) {
      'gu' => AppLanguage.gu,
      'hi' => AppLanguage.hi,
      _ => AppLanguage.en,
    };
  } catch (_) {}
}

Future<void> setAppLanguage(AppLanguage lang) async {
  appLanguage.value = lang;
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_langPrefsKey, lang.name);
  } catch (_) {}
}

AppLanguage nextAppLanguage(AppLanguage current) => switch (current) {
      AppLanguage.en => AppLanguage.gu,
      AppLanguage.gu => AppLanguage.hi,
      AppLanguage.hi => AppLanguage.en,
    };

String appLanguageShortLabel(AppLanguage lang) => switch (lang) {
      AppLanguage.en => 'EN',
      AppLanguage.gu => 'ગુજ',
      AppLanguage.hi => 'हिं',
    };

/// Centralized EN + Gujarati + Hindi string dictionary for Parlour Pro.
class AppStrings {
  AppStrings(this.lang);

  final AppLanguage lang;

  bool get isGu => lang == AppLanguage.gu;
  bool get isHi => lang == AppLanguage.hi;

  /// Backwards-compatible 2-language helper (EN/GU).
  String tr(String en, String gu) => isGu ? gu : en;

  /// 3-language helper (EN/GU/HI).
  String tr3(String en, String gu, String hi) => switch (lang) {
        AppLanguage.en => en,
        AppLanguage.gu => gu,
        AppLanguage.hi => hi,
      };

  // Navigation
  String get navHome => tr3('Home', 'હોમ', 'होम');
  String get navCustomers => tr3('Customers', 'ગ્રાહકો', 'ग्राहक');
  String get navBilling => tr3('Billing', 'બિલિંગ', 'बिलिंग');
  String get navAppointments => tr3('Appointments', 'એપોઇન્ટમેન્ટ', 'अपॉइंटमेंट');
  String get navPurchases => tr3('Purchases', 'ખરીદી', 'खरीद');
  String get navReports => tr3('Reports', 'રિપોર્ટ્સ', 'रिपोर्ट्स');
  String get navSettings => tr3('Settings', 'સેટિંગ્સ', 'सेटिंग्स');

  // Auth
  String get signIn => tr3('Sign In', 'સાઇન ઇન', 'साइन इन');
  String get signOut => tr3('Sign Out', 'લોગઆઉટ', 'लॉगआउट');
  String get emailLabel => tr3('Email Address', 'ઇમેઇલ એડ્રેસ', 'ईमेल पता');
  String get passwordLabel => tr3('Password', 'પાસવર્ડ', 'पासवर्ड');
  String get forgotPassword =>
      tr3('Forgot password?', 'પાસવર્ડ ભૂલી ગયા?', 'पासवर्ड भूल गए?');
  String get changePasswordTitle =>
      tr3('Set Your New Password', 'તમારો નવો પાસવર્ડ સેટ કરો', 'अपना नया पासवर्ड सेट करें');
  String get changePasswordSubtitle => tr3(
        'For your security, please replace your temporary password before continuing.',
        'તમારી સુરક્ષા માટે, આગળ વધતા પહેલાં તમારો અસ્થાયી પાસવર્ડ બદલો.',
        'आपकी सुरक्षा के लिए, आगे बढ़ने से पहले अपना अस्थायी पासवर्ड बदलें।',
      );

  // License states
  String get licenseExpiredTitle =>
      tr3('License Expired', 'લાઇસન્સ સમાપ્ત થયું', 'लाइसेंस समाप्त');
  String get licenseBlockedTitle =>
      tr3('Account Blocked', 'એકાઉન્ટ બ્લોક થયું', 'खाता ब्लॉक');
  String get exportDataAction => tr3(
        'Export My Data (JSON)',
        'મારો ડેટા એક્સપોર્ટ કરો (JSON)',
        'मेरा डेटा एक्सपोर्ट करें (JSON)',
      );
  String get newPurchaseBill =>
      tr3('New Purchase Bill', 'નવું ખરીદી બિલ', 'नया खरीद बिल');
  String get cancelBill => tr3('Cancel Bill', 'બિલ રદ કરો', 'बिल रद्द करें');

  // Dashboard
  String get todayRevenue => tr3("Today's Revenue", 'આજની આવક', 'आज की आय');
  String get todayBills => tr3("Today's Bills", 'આજના બિલ', 'आज के बिल');
  String get newCustomers => tr3('New Customers', 'નવા ગ્રાહકો', 'नए ग्राहक');
  String get quickActions => tr3('Quick Actions', 'ઝડપી કામગીરી', 'त्वरित कार्य');
  String get topServices => tr3('Top Services', 'ટોચની સેવાઓ', 'शीर्ष सेवाएं');
  String get staffPerformance =>
      tr3('Staff Performance', 'સ્ટાફ કામગીરી', 'स्टाफ प्रदर्शन');
  String get revenueTrend => tr3('Revenue Trend', 'આવક ગ્રાફ', 'आय ग्राफ');
}
