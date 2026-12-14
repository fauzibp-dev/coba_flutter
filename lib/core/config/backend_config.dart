class BackendConfig {
  static const appVersion = '1.5.5';
  static const _gatewayUrl = String.fromEnvironment(
    'KKMP_API_URL',
    defaultValue: 'https://br-sweet-shape-bi72hleh-kkmpgateway.compute.c-5.ap-southeast-1.aws.neon.tech',
  );

  static Uri get gateway {
    final uri = Uri.tryParse(_gatewayUrl);
    if (uri == null || uri.scheme != 'https' ||
        uri.host.isEmpty || uri.hasQuery || uri.hasFragment || uri.userInfo.isNotEmpty) {
      throw StateError('Alamat backend KKMP Kerten belum dikonfigurasi.');
    }
    return uri;
  }

  static Uri endpoint(List<String> segments) => gateway.replace(
        pathSegments: [
          ...gateway.pathSegments.where((segment) => segment.isNotEmpty),
          ...segments,
        ],
      );
}
