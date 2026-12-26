// The speech models take over 1 GB. After they are freed the C library may keep the pages for later
// (six short recordings left 3 GB behind on Linux, and 0.3 GB with this call), so ask for them back.
import 'dart:ffi';
import 'dart:io';

void giveBackMemory() {
  try {
    if (Platform.isLinux) {
      DynamicLibrary.process().lookupFunction<Int32 Function(Size), int Function(int)>('malloc_trim')(0);
    } else if (Platform.isMacOS || Platform.isIOS) {
      DynamicLibrary.process().lookupFunction<Size Function(Pointer<Void>, Size), int Function(Pointer<Void>, int)>(
          'malloc_zone_pressure_relief')(nullptr, 0);
    }
  } catch (_) {} // not this C library: nothing to do
}
