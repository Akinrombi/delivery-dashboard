import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:vendor/main.dart';

void main() {
  test('Zenzora Vendor uses the shared Zenzora green brand color', () {
    expect(green, const Color(0xFF0E9F6E));
  });
}
