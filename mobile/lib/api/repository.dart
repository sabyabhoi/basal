import 'api.dart';
import 'models.dart';

/// One method per endpoint in docs/openapi.yaml that the app uses (auth lives in `Session`).
class Repository {
  Repository(this._api);

  final Api _api;

  Future<Connection> connection() async =>
      Connection.fromJson((await _api.get('/api/connection'))! as Json);

  /// The Google consent URL (`authorize_url`). A 503 means the server has no Google client.
  Future<String> googleConnect() async =>
      ((await _api.post('/api/google/connect'))! as Json)['authorize_url']
          as String;

  /// Finishes the link with the callback's single-use `ticket`. Errors carry a `reason`:
  /// 404 `invalid_state`; 400 `account_not_linked`, `missing_scopes` or `exchange_failed`.
  Future<Connection> googleComplete(String ticket) async => Connection.fromJson(
    (await _api.post('/api/google/complete', {'ticket': ticket}))! as Json,
  );

  Future<void> disconnect({required bool deleteData}) => _api.delete(
    '/api/google/connection',
    {'delete_data': deleteData.toString()},
  );

  /// Starts a sync; returns `started` or `already_running`.
  Future<String> sync() async =>
      ((await _api.post('/api/sync'))! as Json)['status'] as String;

  Future<Settings> settings() async =>
      Settings.fromJson((await _api.get('/api/settings'))! as Json);

  Future<Settings> putSettings(Settings s) async =>
      Settings.fromJson((await _api.put('/api/settings', s.toJson()))! as Json);

  Future<Today> today(DateTime date) async => Today.fromJson(
    (await _api.get('/api/today', {'date': formatDate(date)}))! as Json,
  );

  Future<SleepDetail> sleep(DateTime date) async => SleepDetail.fromJson(
    (await _api.get('/api/sleep', {'date': formatDate(date)}))! as Json,
  );

  Future<StepsDay> steps(DateTime date) async => StepsDay.fromJson(
    (await _api.get('/api/steps', {'date': formatDate(date)}))! as Json,
  );

  Future<HeartRateDay> heartRate(DateTime date) async => HeartRateDay.fromJson(
    (await _api.get('/api/heart-rate', {'date': formatDate(date)}))! as Json,
  );

  Future<Series> series(
    SeriesMetric metric,
    DateTime from,
    DateTime to,
  ) async => Series.fromJson(
    (await _api.get('/api/series/${metric.wire}', {
          'from': formatDate(from),
          'to': formatDate(to),
        }))!
        as Json,
    requested: metric,
  );
}
