// Copyright 2026 Workiva Inc.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import 'package:http/http.dart' as http;
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf_proxy/shelf_proxy.dart' as shelf_proxy;

// shelf_proxy sets `Host` to the upstream authority after it copies the
// request headers, so the client's `Host` travels in this header instead.
const _clientHostHeader = 'x-webdev-proxy-client-host';

/// Returns a handler that proxies requests to [url], like
/// `shelf_proxy.proxyHandler`, but keeps the client's `Host` header.
///
/// dwds builds the URL of its dev handler from the `Host` of the request for
/// the bootstrap script, so the injected client then connects to the proxy
/// rather than to the webdev port behind it.
///
/// Event-stream responses, such as that connection, aren't buffered, so each
/// event reaches the client as the upstream sends it.
shelf.Handler hostForwardingProxyHandler(Uri url, {String? proxyName}) {
  final proxy = shelf_proxy.proxyHandler(url,
      client: _HostForwardingClient(), proxyName: proxyName);
  return (request) async {
    final response = await proxy(
        request.change(headers: {_clientHostHeader: request.headers['host']}));
    final contentType = response.headers['content-type'] ?? '';
    return contentType.startsWith('text/event-stream')
        ? response.change(context: {'shelf.io.buffer_output': false})
        : response;
  };
}

class _HostForwardingClient extends http.BaseClient {
  final _inner = http.Client();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final host = request.headers.remove(_clientHostHeader);
    if (host != null) request.headers['host'] = host;
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}
