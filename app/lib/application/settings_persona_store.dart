import '../data/repository/settings_repository.dart';
import '../domain/rules/time_policy.dart';
import '../plugins/persona/persona_catalog.dart';

/// 基于 `app_meta` 的人格配置存储：应用装配时把设置仓接入插件层接口。
final class SettingsPersonaStore implements PersonaStore {
  const SettingsPersonaStore(this._settings, this._clock);

  final SettingsRepository _settings;
  final Clock _clock;

  @override
  Future<String?> read(String key) => _settings.metadata(key);

  @override
  Future<void> write(String key, String value) =>
      _settings.setMetadata(key, value, _clock());
}
