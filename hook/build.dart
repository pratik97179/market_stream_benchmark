import 'package:hooks/hooks.dart';
import 'package:native_toolchain_rust/native_toolchain_rust.dart';

/// Builds `rust/` and bundles it as the code asset that
/// `lib/features/sahi/data/sahi_engine_ffi.dart` binds to.
void main(List<String> args) async {
  await build(args, (input, output) async {
    await const RustBuilder(
      assetName: 'features/sahi/data/sahi_engine_ffi.dart',
    ).run(input: input, output: output);
  });
}
