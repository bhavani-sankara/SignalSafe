// A contact the phone accepts must be one the database accepts too.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:signalsafe/features/sos/sos_logic.dart';

void main() {
  test('the rule is the same one the database uses', () {
    final sql = File('supabase/migrations/20261129000100_accounts.sql')
        .readAsStringSync();
    expect(sql, contains("phone ~ '$contactPhonePattern'"));
    expect(sql, contains('char_length(name) between 1 and $contactNameMax'));
  });

  test('messy phone-book numbers are tidied', () {
    const cases = {
      '+91 98490 11223': '+91 98490 11223',
      '  +91 98490-11223 ': '+91 98490-11223',
      '98490.11223': '98490 11223',
      '+44 20/7946/0958': '+44 20 7946 0958',
      '+1 (555) 010-9999 ext. 12': '+1 (555) 010-9999',
      '+1 555 010 9999 x12': '+1 555 010 9999',
      '0401234567,,1234': '0401234567',
      '+33\u00A01\u00A023\u00A045\u00A067\u00A089': '+33 1 23 45 67 89',
      '\u202A+91 98490 11223\u202C': '+91 98490 11223',
      '+49 30 – 123456': '+49 30 - 123456',
      '+91   98490    11223    00   11': '+9198490112230011', // squeezed
      '112': '112',
    };
    for (final MapEntry(:key, :value) in cases.entries) {
      final out = cleanPhone(key);
      expect(out, value, reason: key);
      expect(RegExp(contactPhonePattern).hasMatch(out!), isTrue, reason: key);
    }
  });

  test('things that aren\'t phone numbers are refused', () {
    for (final bad in [
      '',
      '12',
      'call me',
      '*123#',
      '+91 98490 11223 11223 11223',
      '++91 98490',
    ]) {
      expect(cleanPhone(bad), isNull, reason: bad);
      expect(phoneProblem(bad), isNotNull, reason: bad);
    }
  });

  test('the form says what\'s wrong in plain words', () {
    expect(phoneProblem(''), 'Enter a number.');
    expect(phoneProblem('12'), 'That number is too short.');
    expect(phoneProblem('1234567890123456789012'), 'That number is too long.');
    expect(phoneProblem('98490 CALL'), 'Use digits, spaces, +, ( ) or -.');
    expect(phoneProblem('+91 98490 11223'), isNull);
    expect(nameProblem('  '), 'Enter a name.');
    expect(nameProblem('x' * 81), isNotNull);
    expect(nameProblem('Amma'), isNull);
  });

  test('names are tidied and fall back to the number', () {
    expect(cleanContactName('  Ravi   Kumar ', phone: '100'), 'Ravi Kumar');
    expect(cleanContactName('', phone: '+91 98490 11223'), '+91 98490 11223');
    expect(cleanContactName('y' * 100, phone: '1').length, contactNameMax);
  });
}
