import 'dart:math';

import 'classroom_materials.dart';
import 'storage.dart';

class ClassroomAccount {
  final CoursePlatform platform;
  final String id;
  final String label;

  const ClassroomAccount(this.platform, this.id, this.label);

  String get profileName => 'hfut_${platform.name}_$id';

  static ClassroomAccount? fromJson(Object? value) {
    if (value case {
      'platform': String name,
      'id': String id,
      'label': String label,
    }) {
      final platform = CoursePlatform.values
          .where((item) => item.name == name)
          .firstOrNull;
      if (platform != null &&
          RegExp(r'^[0-9a-f]{32}$').hasMatch(id) &&
          label.trim().isNotEmpty &&
          label.length <= 40) {
        return ClassroomAccount(platform, id, label);
      }
    }
    return null;
  }

  Map<String, String> toJson() => {
    'platform': platform.name,
    'id': id,
    'label': label,
  };
}

class ClassroomAccounts {
  final List<ClassroomAccount> accounts;
  final Map<String, String> active;

  const ClassroomAccounts({this.accounts = const [], this.active = const {}});

  ClassroomAccount? selected(CoursePlatform platform) {
    final id = active[platform.name];
    return accounts
        .where((item) => item.platform == platform && item.id == id)
        .firstOrNull;
  }

  static ClassroomAccounts fromJson(Object? value) {
    if (value is! Map) return const ClassroomAccounts();
    final accounts = value['accounts'];
    final active = value['active'];
    return ClassroomAccounts(
      accounts: [
        if (accounts is List)
          ...accounts
              .map(ClassroomAccount.fromJson)
              .whereType<ClassroomAccount>(),
      ],
      active: {
        if (active is Map)
          for (final platform in CoursePlatform.values)
            if (active[platform.name] case final String id) platform.name: id,
      },
    );
  }

  Map<String, Object> toJson() => {
    'accounts': accounts.map((item) => item.toJson()).toList(),
    'active': active,
  };
}

class ClassroomAccountStore {
  static const _file = 'classroom_accounts.json';
  final AppStorage storage;

  ClassroomAccountStore(this.storage);

  Future<ClassroomAccounts> load() async =>
      ClassroomAccounts.fromJson(await storage.readJson(_file));

  Future<ClassroomAccounts> add(CoursePlatform platform, String name) {
    final label = name.trim();
    if (label.isEmpty || label.length > 40) {
      throw StateError('请输入 1 到 40 个字符的账号备注。');
    }
    return _update((current) {
      if (current.accounts.any(
        (item) => item.platform == platform && item.label == label,
      )) {
        throw StateError('该平台已有同名账号备注。');
      }
      final random = Random.secure();
      final id = List.generate(
        16,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
      return ClassroomAccounts(
        accounts: [...current.accounts, ClassroomAccount(platform, id, label)],
        active: {...current.active, platform.name: id},
      );
    });
  }

  Future<ClassroomAccounts> select(CoursePlatform platform, String? id) =>
      _update((current) {
        if (id != null &&
            !current.accounts.any(
              (item) => item.platform == platform && item.id == id,
            )) {
          throw StateError('该账号会话已不可用。');
        }
        return ClassroomAccounts(
          accounts: current.accounts,
          active: {...current.active, if (id != null) platform.name: id}
            ..removeWhere((key, _) => key == platform.name && id == null),
        );
      });

  Future<ClassroomAccounts> _update(
    ClassroomAccounts Function(ClassroomAccounts) change,
  ) => storage.exclusive('classroom_accounts:update', () async {
    final updated = change(await load());
    await storage.writeJson(_file, updated.toJson());
    return updated;
  });
}
