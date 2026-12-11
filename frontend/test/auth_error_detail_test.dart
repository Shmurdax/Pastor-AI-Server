import 'package:flutter_application_1/services/auth_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('register field errors are shown instead of a generic login failure', () {
    expect(
      authErrorDetail({
        'password': ['This password is too common.'],
      }),
      'This password is too common.',
    );
    expect(
      authErrorDetail({
        'email': ['An account with this email already exists.'],
      }),
      'An account with this email already exists.',
    );
  });

  test('a detail string still wins over field errors', () {
    expect(
      authErrorDetail({
        'detail': 'An account with this email already exists. Sign in to continue.',
        'email': ['An account with this email already exists.'],
      }),
      'An account with this email already exists. Sign in to continue.',
    );
  });
}
