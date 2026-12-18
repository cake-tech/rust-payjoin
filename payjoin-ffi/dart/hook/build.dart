import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:native_toolchain_rust/native_toolchain_rust.dart';

const _assetName = 'uniffi:payjoin_ffi';

void main(List<String> args) async {
  await build(args, (input, output) async {
    // Consumers build from source; only the repository's own pubspec selects
    // the workspace build, which compiles payjoin-ffi from the checkout.
    final mode = input.userDefines['build'] ?? 'source';
    if (mode != 'source' && mode != 'workspace') {
      throw BuildError(
        message:
            'payjoin: unknown build mode "$mode". Set '
            'hooks.user_defines.payjoin.build to source or workspace.',
      );
    }

    final environment = Platform.environment;
    final separator = Platform.pathSeparator;
    String? nonEmpty(String? value) =>
        value == null || value.isEmpty ? null : value;
    // Directory URIs render with a trailing separator, and rustc substitutes
    // the prefix literally: without this, <packageRoot>/native/src/lib.rs
    // would remap to /payjoin/packagenative/src/lib.rs.
    String strip(String path) => path.length > 1 && path.endsWith(separator)
        ? path.substring(0, path.length - separator.length)
        : path;
    final home = nonEmpty(environment['HOME'] ?? environment['USERPROFILE']);
    final cargoHome =
        nonEmpty(environment['CARGO_HOME']) ??
        (home == null ? null : '${strip(home)}$separator.cargo');
    final rustupHome =
        nonEmpty(environment['RUSTUP_HOME']) ??
        (home == null ? null : '${strip(home)}$separator.rustup');
    // rustc's post-link strip leaves the Mach-O __LINKEDIT string pool 4-byte
    // aligned on Apple targets, and dyld on macOS 27 rejects such a dylib
    // with "mis-aligned LINKEDIT string pool" (rust-lang/rust#157750, fixed
    // in rustc 1.98). The source build gets `strip = "none"` from
    // native/Cargo.toml, but the workspace build's root manifest is the
    // repository's and does not carry that profile, so set it here too.
    final targetOS = input.config.code.targetOS;
    final isAppleTarget = targetOS == OS.iOS || targetOS == OS.macOS;
    // Encoded rather than RUSTFLAGS, which Cargo splits on whitespace: the
    // output directory lives under the consumer's project, whose path may
    // contain spaces. hooks_runner never passes RUSTFLAGS to a build hook,
    // so only the encoded variable is inherited.
    final rustFlags = [
      ...?environment['CARGO_ENCODED_RUSTFLAGS']
          ?.split('\x1f')
          .where((flag) => flag.isNotEmpty),
      if (isAppleTarget) '-Cstrip=none',
      for (final (from, to) in [
        (input.packageRoot.toFilePath(), '/payjoin/package'),
        (input.outputDirectory.toFilePath(), '/payjoin/output'),
        if (cargoHome != null) (cargoHome, '/cargo'),
        if (rustupHome != null) (rustupHome, '/rustup'),
      ])
        '--remap-path-prefix=${strip(from)}=$to',
    ].join('\x1f');

    // The repository's own pubspec selects the workspace build, which
    // builds payjoin-ffi from the checkout through this path overlay.
    // `.pubignore` withholds `.cargo/` from the archive.
    final localCargoConfig = File.fromUri(
      input.packageRoot.resolve('.cargo/config.local.toml'),
    );
    final isWorkspaceBuild = mode == 'workspace';

    await RustBuilder(
      assetName: _assetName,
      features: isWorkspaceBuild ? const ['_test-utils'] : const [],
      extraCargoBuildArgs: [
        // Cargo does not discover this file name on its own, and it
        // resolves a relative --config path against its own working
        // directory, so pass the absolute one.
        if (isWorkspaceBuild) ...['--config', localCargoConfig.path],
        // A published package ships the native/Cargo.lock its release was
        // staged with, so consumers build that graph instead of resolving
        // their own. The workspace overlay redirects `payjoin-ffi` to local
        // paths, which changes the graph, so development builds run unlocked.
        if (!isWorkspaceBuild) '--locked',
      ],
      extraCargoEnvironmentVariables: {
        // Cargo takes rustflags from the first source that sets any, and
        // this variable comes before every Cargo config file. It therefore
        // replaces `build.rustflags`, `target.<triple>.rustflags` and
        // `target.<cfg>.rustflags` from the consumer's config, rather than
        // adding to them.
        'CARGO_ENCODED_RUSTFLAGS': rustFlags,
      },
    ).run(input: input, output: output);
  });
}
