import 'package:flutter/material.dart';

class Customer {
  const Customer(this.id, this.name, this.phone, this.note,
      {this.referredBy = ''});

  final String id;
  final String name;
  final String phone;
  final String note;
  final String referredBy;

  Customer copyWith({String? referredBy}) {
    return Customer(id, name, phone, note,
        referredBy: referredBy ?? this.referredBy);
  }

  factory Customer.fromJson(Map<String, dynamic> json) {
    return Customer(
      json['id'] as String? ?? '',
      json['name'] as String? ?? '',
      json['phone'] as String? ?? '',
      json['note'] as String? ?? '',
      referredBy: json['referredBy'] as String? ?? '',
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'phone': phone,
      'note': note,
      'referredBy': referredBy,
    };
  }
}

class CustomerImportColumns {
  const CustomerImportColumns({
    required this.name,
    required this.phone,
    required this.note,
    required this.referredBy,
  });

  final int name;
  final int phone;
  final int note;
  final int referredBy;

  CustomerImportColumns copyWith({
    int? name,
    int? phone,
    int? note,
    int? referredBy,
  }) {
    return CustomerImportColumns(
      name: name ?? this.name,
      phone: phone ?? this.phone,
      note: note ?? this.note,
      referredBy: referredBy ?? this.referredBy,
    );
  }
}

class ParlourService {
  const ParlourService(
      this.name, this.category, this.price, this.durationMinutes);

  final String name;
  final String category;
  final double price;
  final int durationMinutes;

  factory ParlourService.fromJson(Map<String, dynamic> json) {
    return ParlourService(
      json['name'] as String? ?? '',
      json['category'] as String? ?? '',
      (json['price'] as num?)?.toDouble() ?? 0,
      (json['durationMinutes'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'name': name,
      'category': category,
      'price': price,
      'durationMinutes': durationMinutes,
    };
  }
}

class Appointment {
  const Appointment(
    this.customerName,
    this.serviceName,
    this.date,
    this.time,
    this.status, [
    this.confirmationPollId,
  ]);

  final String customerName;
  final String serviceName;
  final DateTime date;
  final TimeOfDay time;
  final String status;
  final String? confirmationPollId;

  factory Appointment.fromJson(Map<String, dynamic> json) {
    return Appointment(
      json['customerName'] as String? ?? '',
      json['serviceName'] as String? ?? '',
      DateTime.tryParse(json['date'] as String? ?? '') ?? DateTime.now(),
      TimeOfDay(
        hour: (json['hour'] as num?)?.toInt() ?? 0,
        minute: (json['minute'] as num?)?.toInt() ?? 0,
      ),
      json['status'] as String? ?? 'Pending',
      json['confirmationPollId'] as String?,
    );
  }

  Appointment copyWith({
    String? customerName,
    String? serviceName,
    DateTime? date,
    TimeOfDay? time,
    String? status,
    String? confirmationPollId,
  }) {
    return Appointment(
      customerName ?? this.customerName,
      serviceName ?? this.serviceName,
      date ?? this.date,
      time ?? this.time,
      status ?? this.status,
      confirmationPollId ?? this.confirmationPollId,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'customerName': customerName,
      'serviceName': serviceName,
      'date': date.toIso8601String(),
      'hour': time.hour,
      'minute': time.minute,
      'status': status,
      'confirmationPollId': confirmationPollId,
    };
  }
}

class PurchaseItem {
  const PurchaseItem({
    required this.id,
    required this.invoiceId,
    required this.itemName,
    required this.dealer,
    required this.unitPrice,
    required this.quantity,
    required this.dateTime,
    required this.paymentMode,
  });

  final String id;
  final String invoiceId;
  final String itemName;
  final String dealer;
  final double unitPrice;
  final double quantity;
  final DateTime dateTime;
  final PaymentMode paymentMode;

  double get total => unitPrice * quantity;

  factory PurchaseItem.fromJson(Map<String, dynamic> json) {
    return PurchaseItem(
      id: json['id'] as String? ?? '',
      invoiceId:
          json['invoiceId'] as String? ?? (json['id'] as String? ?? 'PI-001'),
      itemName: json['itemName'] as String? ?? '',
      dealer: json['dealer'] as String? ?? '',
      unitPrice: (json['unitPrice'] as num?)?.toDouble() ?? 0,
      quantity: (json['quantity'] as num?)?.toDouble() ?? 0,
      dateTime: DateTime.tryParse(json['dateTime'] as String? ?? '') ??
          DateTime.now(),
      paymentMode: PaymentMode.values.firstWhere(
        (mode) => mode.name == json['paymentMode'],
        orElse: () => PaymentMode.cash,
      ),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'invoiceId': invoiceId,
      'itemName': itemName,
      'dealer': dealer,
      'unitPrice': unitPrice,
      'quantity': quantity,
      'dateTime': dateTime.toIso8601String(),
      'paymentMode': paymentMode.name,
    };
  }
}

enum PaymentMode { cash, online }

extension PaymentModeLabel on PaymentMode {
  String get label {
    switch (this) {
      case PaymentMode.cash:
        return 'Cash';
      case PaymentMode.online:
        return 'Online';
    }
  }
}

enum InvestmentType { credit, debit }

extension InvestmentTypeLabel on InvestmentType {
  String get label {
    switch (this) {
      case InvestmentType.credit:
        return 'Invest (Credit)';
      case InvestmentType.debit:
        return 'Debit';
    }
  }

  String get shortLabel {
    switch (this) {
      case InvestmentType.credit:
        return 'Credit';
      case InvestmentType.debit:
        return 'Debit';
    }
  }
}

class InvestmentTransaction {
  const InvestmentTransaction({
    required this.id,
    required this.title,
    required this.amount,
    required this.type,
    required this.paymentMode,
    required this.dateTime,
    this.note = '',
  });

  final String id;
  final String title;
  final double amount;
  final InvestmentType type;
  final PaymentMode paymentMode;
  final DateTime dateTime;
  final String note;

  factory InvestmentTransaction.fromJson(Map<String, dynamic> json) {
    return InvestmentTransaction(
      id: json['id'] as String? ?? '',
      title: json['title'] as String? ?? '',
      amount: (json['amount'] as num?)?.toDouble() ?? 0,
      type: InvestmentType.values.firstWhere(
        (e) => e.name == json['type'],
        orElse: () => InvestmentType.credit,
      ),
      paymentMode: PaymentMode.values.firstWhere(
        (mode) => mode.name == json['paymentMode'],
        orElse: () => PaymentMode.cash,
      ),
      dateTime: DateTime.tryParse(json['dateTime'] as String? ?? '') ??
          DateTime.now(),
      note: json['note'] as String? ?? '',
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'title': title,
      'amount': amount,
      'type': type.name,
      'paymentMode': paymentMode.name,
      'dateTime': dateTime.toIso8601String(),
      'note': note,
    };
  }

  InvestmentTransaction copyWith({
    String? id,
    String? title,
    double? amount,
    InvestmentType? type,
    PaymentMode? paymentMode,
    DateTime? dateTime,
    String? note,
  }) {
    return InvestmentTransaction(
      id: id ?? this.id,
      title: title ?? this.title,
      amount: amount ?? this.amount,
      type: type ?? this.type,
      paymentMode: paymentMode ?? this.paymentMode,
      dateTime: dateTime ?? this.dateTime,
      note: note ?? this.note,
    );
  }
}

enum BankTransactionType {
  credit,
  debit;

  String get label => this == BankTransactionType.credit ? 'Credit (જમા)' : 'Debit (ઉપાડ)';
}

class BankTransaction {
  const BankTransaction({
    required this.id,
    required this.type,
    required this.amount,
    required this.title,
    this.note = '',
    required this.dateTime,
  });

  final String id;
  final BankTransactionType type;
  final double amount;
  final String title;
  final String note;
  final DateTime dateTime;

  factory BankTransaction.fromJson(Map<String, dynamic> json) {
    return BankTransaction(
      id: json['id'] as String? ?? '',
      type: (json['type'] as String?) == 'debit'
          ? BankTransactionType.debit
          : BankTransactionType.credit,
      amount: (json['amount'] as num?)?.toDouble() ?? 0.0,
      title: json['title'] as String? ?? '',
      note: json['note'] as String? ?? '',
      dateTime: DateTime.tryParse(json['dateTime'] as String? ?? '') ?? DateTime.now(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'type': type.name,
      'amount': amount,
      'title': title,
      'note': note,
      'dateTime': dateTime.toIso8601String(),
    };
  }

  BankTransaction copyWith({
    String? id,
    BankTransactionType? type,
    double? amount,
    String? title,
    String? note,
    DateTime? dateTime,
  }) {
    return BankTransaction(
      id: id ?? this.id,
      type: type ?? this.type,
      amount: amount ?? this.amount,
      title: title ?? this.title,
      note: note ?? this.note,
      dateTime: dateTime ?? this.dateTime,
    );
  }
}

class BankAccount {
  const BankAccount({
    required this.id,
    required this.bankName,
    this.openingBalance = 0.0,
    this.accountNumber = '',
    this.note = '',
    required this.updatedAt,
    this.transactions = const [],
  });

  final String id;
  final String bankName;
  final double openingBalance;
  final String accountNumber;
  final String note;
  final DateTime updatedAt;
  final List<BankTransaction> transactions;

  double get totalCredit => transactions
      .where((t) => t.type == BankTransactionType.credit)
      .fold(0.0, (sum, t) => sum + t.amount);

  double get totalDebit => transactions
      .where((t) => t.type == BankTransactionType.debit)
      .fold(0.0, (sum, t) => sum + t.amount);

  double get balance => openingBalance + totalCredit - totalDebit;

  factory BankAccount.fromJson(Map<String, dynamic> json) {
    final rawTx = json['transactions'] as List? ?? [];
    final txList = rawTx
        .whereType<Map>()
        .map((e) => BankTransaction.fromJson(Map<String, dynamic>.from(e)))
        .toList();

    return BankAccount(
      id: json['id'] as String? ?? '',
      bankName: json['bankName'] as String? ?? '',
      openingBalance: (json['openingBalance'] ?? json['balance'] as num?)?.toDouble() ?? 0.0,
      accountNumber: json['accountNumber'] as String? ?? '',
      note: json['note'] as String? ?? '',
      updatedAt: DateTime.tryParse(json['updatedAt'] as String? ?? '') ?? DateTime.now(),
      transactions: txList,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'bankName': bankName,
      'openingBalance': openingBalance,
      'balance': balance,
      'accountNumber': accountNumber,
      'note': note,
      'updatedAt': updatedAt.toIso8601String(),
      'transactions': transactions.map((t) => t.toJson()).toList(),
    };
  }

  BankAccount copyWith({
    String? id,
    String? bankName,
    double? openingBalance,
    String? accountNumber,
    String? note,
    DateTime? updatedAt,
    List<BankTransaction>? transactions,
  }) {
    return BankAccount(
      id: id ?? this.id,
      bankName: bankName ?? this.bankName,
      openingBalance: openingBalance ?? this.openingBalance,
      accountNumber: accountNumber ?? this.accountNumber,
      note: note ?? this.note,
      updatedAt: updatedAt ?? this.updatedAt,
      transactions: transactions ?? this.transactions,
    );
  }
}



class Bill {
  const Bill(
    this.id,
    this.customerName,
    this.services,
    this.total,
    this.date, [
    this.paymentMode = PaymentMode.cash,
    this.servicePrices = const {},
    this.isCancelled = false,
    this.cancelReason = '',
    this.cancelledAt,
    this.cancelledBy = '',
    this.auditLog = const [],
  ]);

  final String id;
  final String customerName;
  final List<String> services;
  final double total;
  final DateTime date;
  final PaymentMode paymentMode;
  final Map<String, double> servicePrices; // service name → price
  final bool isCancelled;
  final String cancelReason;
  final DateTime? cancelledAt;
  final String cancelledBy;
  final List<Map<String, dynamic>> auditLog;

  Bill copyWith({
    String? id,
    String? customerName,
    List<String>? services,
    double? total,
    DateTime? date,
    PaymentMode? paymentMode,
    Map<String, double>? servicePrices,
    bool? isCancelled,
    String? cancelReason,
    DateTime? cancelledAt,
    String? cancelledBy,
    List<Map<String, dynamic>>? auditLog,
  }) {
    return Bill(
      id ?? this.id,
      customerName ?? this.customerName,
      services ?? this.services,
      total ?? this.total,
      date ?? this.date,
      paymentMode ?? this.paymentMode,
      servicePrices ?? this.servicePrices,
      isCancelled ?? this.isCancelled,
      cancelReason ?? this.cancelReason,
      cancelledAt ?? this.cancelledAt,
      cancelledBy ?? this.cancelledBy,
      auditLog ?? this.auditLog,
    );
  }

  factory Bill.fromJson(Map<String, dynamic> json) {
    final pricesRaw = json['servicePrices'];
    final Map<String, double> prices = {};
    if (pricesRaw is Map) {
      pricesRaw.forEach((k, v) {
        if (v is num) prices[k.toString()] = v.toDouble();
      });
    }
    final auditRaw = json['auditLog'];
    final audit = <Map<String, dynamic>>[];
    if (auditRaw is List) {
      for (final e in auditRaw) {
        if (e is Map) audit.add(Map<String, dynamic>.from(e));
      }
    }
    return Bill(
      json['id'] as String? ?? '',
      json['customerName'] as String? ?? '',
      (json['services'] as List? ?? []).whereType<String>().toList(),
      (json['total'] as num?)?.toDouble() ?? 0,
      DateTime.tryParse(json['date'] as String? ?? '') ?? DateTime.now(),
      PaymentMode.values.firstWhere(
        (mode) => mode.name == json['paymentMode'],
        orElse: () => PaymentMode.cash,
      ),
      prices,
      json['isCancelled'] as bool? ?? false,
      json['cancelReason'] as String? ?? '',
      json['cancelledAt'] is String
          ? DateTime.tryParse(json['cancelledAt'] as String)
          : null,
      json['cancelledBy'] as String? ?? '',
      audit,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'customerName': customerName,
      'services': services,
      'total': total,
      'date': date.toIso8601String(),
      'paymentMode': paymentMode.name,
      'servicePrices': servicePrices,
      'isCancelled': isCancelled,
      'cancelReason': cancelReason,
      'cancelledAt': cancelledAt?.toIso8601String(),
      'cancelledBy': cancelledBy,
      'auditLog': auditLog,
    };
  }
}
