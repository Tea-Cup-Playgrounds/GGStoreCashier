import 'sales.dart' show ShiftSettings;

class Branch {
  final int id;
  final String name;
  final String? address;
  final String? phone;

  /// The whole locations.settings object. The API replaces it as a whole on update, so edits
  /// must merge into this instead of sending only the changed key.
  final Map<String, dynamic> settings;

  const Branch({
    required this.id,
    required this.name,
    this.address,
    this.phone,
    this.settings = const {},
  });

  ShiftSettings get shiftSettings =>
      ShiftSettings.fromJson(settings['shift'] is Map ? Map<String, dynamic>.from(settings['shift'] as Map) : null);

  factory Branch.fromJson(Map<String, dynamic> json) {
    return Branch(
      id: json['id'] is int ? json['id'] : int.tryParse(json['id'].toString()) ?? 0,
      name: json['name']?.toString() ?? '',
      address: json['address']?.toString(),
      phone: json['phone']?.toString(),
      settings: json['settings'] is Map ? Map<String, dynamic>.from(json['settings'] as Map) : const {},
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'address': address,
        'phone': phone,
        'settings': settings,
      };

  Branch copyWith({String? name, String? address, String? phone, Map<String, dynamic>? settings}) => Branch(
        id: id,
        name: name ?? this.name,
        address: address ?? this.address,
        phone: phone ?? this.phone,
        settings: settings ?? this.settings,
      );
}
