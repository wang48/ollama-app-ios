import 'package:shared_preferences/shared_preferences.dart';

/// Fail one platform write after its eager cache mutation.
class FailingPreferences implements SharedPreferences {
  FailingPreferences(this.delegate, this.failKey);
  final SharedPreferences delegate;
  String? failKey;

  @override
  Object? get(String key) => delegate.get(key);
  @override
  bool containsKey(String key) => delegate.containsKey(key);
  @override
  String? getString(String key) => delegate.getString(key);
  @override
  bool? getBool(String key) => delegate.getBool(key);
  @override
  double? getDouble(String key) => delegate.getDouble(key);
  @override
  List<String>? getStringList(String key) => delegate.getStringList(key);
  @override
  Future<bool> setString(String key, String value) async {
    await delegate.setString(key, value);
    if (failKey == key) {
      failKey = null;
      return false;
    }
    return true;
  }

  @override
  Future<bool> setBool(String key, bool value) => delegate.setBool(key, value);
  @override
  Future<bool> remove(String key) => delegate.remove(key);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
