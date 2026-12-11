import 'package:flutter_test/flutter_test.dart';

import 'package:lolremote_connector/lcu/lcu_credentials.dart';

void main() {
  test('auth header is basic auth with user riot', () {
    const c = LcuCredentials(port: 1234, password: 'abc');
    expect(c.authHeader, 'Basic cmlvdDphYmM='); // base64("riot:abc")
  });
}
