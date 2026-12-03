// Montage links: label derived from a picked folder/file path.

import 'package:flutter_test/flutter_test.dart';
import 'package:task_ora/features/tasks/montage/montage_links.dart';

void main() {
  test('folder on a shared server → folder name', () {
    expect(montagePathLabel(r'\\server\share\Clients\Zainab\'), 'Zainab');
  });

  test('local file → file name', () {
    expect(montagePathLabel(r'D:\Reels\R6.mp4'), 'R6.mp4');
  });

  test('forward slashes (macOS / Linux)', () {
    expect(montagePathLabel('/Volumes/Montage/TK R1'), 'TK R1');
  });

  test('drive root keeps the drive', () {
    expect(montagePathLabel(r'E:\'), 'E:');
  });
}
