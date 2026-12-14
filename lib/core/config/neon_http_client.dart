import 'package:http/http.dart' as http;

/// Retains the Supabase Auth session while moving all PostgREST traffic to Neon.
class NeonHttpClient extends http.BaseClient {
  NeonHttpClient({
    required Uri authProject,
    required Uri gateway,
    required String publishableKey,
    http.Client? client,
  })  : _authProject = authProject,
        _gateway = gateway,
        _publishableKey = publishableKey,
        _client = client ?? http.Client();

  final Uri _authProject;
  final Uri _gateway;
  final String _publishableKey;
  final http.Client _client;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final url = request.url;
    final isDatabaseRequest = url.origin == _authProject.origin &&
        url.path.startsWith('/rest/v1/');
    if (!isDatabaseRequest) return _client.send(request);

    final destination = _gateway.replace(
      pathSegments: [
        ..._gateway.pathSegments.where((segment) => segment.isNotEmpty),
        ...url.pathSegments,
      ],
      query: url.hasQuery ? url.query : null,
    );
    final forwarded = _NeonRequest(request, destination);
    forwarded.headers.remove('apikey');
    if (forwarded.headers['authorization'] == 'Bearer $_publishableKey') {
      forwarded.headers.remove('authorization');
    }
    return _client.send(forwarded);
  }

  @override
  void close() => _client.close();
}

class _NeonRequest extends http.BaseRequest {
  _NeonRequest(this._source, Uri destination) : super(_source.method, destination) {
    headers.addAll(_source.headers);
    contentLength = _source.contentLength;
    persistentConnection = _source.persistentConnection;
    followRedirects = false;
  }

  final http.BaseRequest _source;

  @override
  http.ByteStream finalize() {
    super.finalize();
    return _source.finalize();
  }
}
