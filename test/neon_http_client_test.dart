import 'package:coba_flutter/core/config/neon_http_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  const source = 'https://legacy.example';
  const gateway = 'https://gateway.example';
  const publicKey = 'example-publishable-key';
  late List<http.Request> requests;
  late NeonHttpClient client;

  setUp(() {
    requests = [];
    client = NeonHttpClient(
      authProject: Uri.parse(source),
      gateway: Uri.parse(gateway),
      publishableKey: publicKey,
      client: MockClient((request) async {
        requests.add(request);
        return http.Response('{}', 200);
      }),
    );
  });

  tearDown(() => client.close());

  test('reroutes guest catalog queries with their filters and no source key', () async {
    await client.get(
      Uri.parse('$source/rest/v1/products?select=id%2Cname&status=eq.active'),
      headers: {'apikey': publicKey, 'Authorization': 'Bearer $publicKey'},
    );
    final request = requests.single;
    expect(request.url.origin, gateway);
    expect(request.url.path, '/rest/v1/products');
    expect(request.url.queryParameters, {'select': 'id,name', 'status': 'eq.active'});
    expect(request.headers['apikey'], isNull);
    expect(request.headers['authorization'], isNull);
  });

  test('retains the signed user bearer and checkout RPC body', () async {
    const body = '{"p_payment_method":"cod"}';
    await client.post(
      Uri.parse('$source/rest/v1/rpc/create_checkout_v2'),
      headers: {
        'authorization': 'Bearer signed-session',
        'apikey': publicKey,
        'content-type': 'application/json',
      },
      body: body,
    );
    final request = requests.single;
    expect(request.method, 'POST');
    expect(request.body, body);
    expect(request.url.origin, gateway);
    expect(request.headers['authorization'], 'Bearer signed-session');
    expect(request.headers['apikey'], isNull);
    expect(request.followRedirects, isFalse);
  });

  test('keeps account emails and legacy signed media with the Auth project', () async {
    const redirect = 'redirect_to=com.fauzibondanp.shopmart%3A%2F%2Fauth-callback';
    for (final path in [
      '/auth/v1/token?grant_type=password',
      '/auth/v1/signup?$redirect',
      '/auth/v1/recover?$redirect',
      '/storage/v1/object/sign/chat-attachments/old-attachment.jpg',
    ]) {
      await client.post(Uri.parse(source + path), headers: {'apikey': publicKey});
    }
    expect(requests.map((request) => request.url.origin), everyElement(source));
    expect(requests.map((request) => request.headers['apikey']), everyElement(publicKey));
  });
}
