# bazel-mull

Bazel rules for mutation testing of C++ with [Mull](https://github.com/mull-project/mull).

Mull makes small changes to your code, such as `<` to `<=`, and runs your test against each change. Each changed version is a mutant. If the test still passes, the mutant survives, and your test does not check that behavior.

`mull_test` builds and runs all of this as one Bazel test. You do not have to install Mull or LLVM. Bazel builds Mull from source. It gets LLVM from nix or your system, and compiles it if neither has it.

## Use it

You need Bazel 9 and a C++ toolchain. On macOS, install Xcode. On Linux, we recommend that you install `lld`. Bazel uses it if it finds it, and the deprecated `gold` linker if not. The root directory of your workspace must have a `BUILD.bazel` file, which can be empty.

1. Add the module to your `MODULE.bazel`. It is not in the Bazel Central Registry, so you also need the `git_override`. Set `commit` to the commit that you want to use.

   ```starlark
   bazel_dep(name = "bazel_mull", version = "0.1.0")
   git_override(
       module_name = "bazel_mull",
       commit = "<commit>",
       remote = "https://github.com/mattpaletta/bazel-mull.git",
   )
   ```

2. Add a `mull_test` next to your `cc_test`. Give it the library to mutate and the sources of the test.

   ```starlark
   load("@bazel_mull//mull:defs.bzl", "mull_test")

   mull_test(
       name = "foo_lib_mull",
       srcs = ["foo_lib_test.cpp"],
       library = ":foo_lib",
       deps = ["@googletest//:gtest_main"],
   )
   ```

3. Run it.

   ```bash
   bazelisk test //path/to:foo_lib_mull --test_output=all
   ```

To hide the warnings from LLVM headers, add `common --features=external_include_paths` to your `.bazelrc`.

### Read the result

The test fails if a mutant survives. The log shows each mutant and its location:

```text
example/foo_lib.cpp:6:16: warning: Killed: Replaced >= with > [cxx_ge_to_gt]
  return value >= low && value <= high;
               ^
[info] Mutation score: 100%
```

Bazel also keeps the reports in the `test.outputs` directory of the test, below `bazel-testlogs`. `mull.txt` has the text above. `mull.json` is a report in the Mutation Testing Elements format.

Some mutants do not change what the program does, so no test can kill them. For example, `if (x < low) return low; return x;` gives the same result with `<=`. To accept some survivors, set a lower score:

```starlark
runner_args = ["--mutation-score-threshold=80"],
```

### Options

| Attribute | Meaning |
|---|---|
| `library` | The `cc_library` to mutate. |
| `srcs`, `deps` | The sources and dependencies of the test. Leave `library` out of `deps`. |
| `config` | A [Mull configuration file](https://github.com/mull-project/mull/blob/0.41.0/docs/MullConfig.rst). The default enables all C++ mutators (`cxx_all`). |
| `llvm` | The LLVM version, for example `"21"`. The default is the first version that you registered. |
| `runner_args` | More options for `mull-runner`. |

`mull_test` passes other attributes, such as `size`, to the test.

### Choose the LLVM version

By default, Mull uses LLVM 22. To use other versions, register them in your `MODULE.bazel`:

```starlark
mull = use_extension("@bazel_mull//mull:extensions.bzl", "mull")
mull.llvm(version = "22")
mull.llvm(version = "21")
```

The first version is the default. To use another one, set it on the target:

```starlark
mull_test(
    name = "foo_lib_mull",
    llvm = "21",
    ...
)
```

For each version, Bazel uses the first of these providers that has it:

1. `nix`: the package from nixpkgs, if nix is installed. Bazel runs `nix build` for you, so you do not need a flake or a nix shell.
2. `system`: the directory in `MULL_LLVM_PATH_<version>`, if you set this variable. Otherwise, Bazel looks for the Homebrew package `llvm@<version>` on macOS and for `/usr/lib/llvm-<version>` on Linux.
3. `source`: LLVM 21 or 22, compiled by Bazel. This took 17 minutes for one version on a 10-core Apple silicon Mac.

Bazel prints its choice, for example `Mull uses LLVM 22 from nix`. Bazel gets only the versions that your targets use.

To change the providers or their order, set `providers`:

```starlark
mull.llvm(version = "22", providers = ["nix", "system", "source"])
```

To use other providers for one run, set the `MULL_LLVM_PROVIDERS` variable, for example `MULL_LLVM_PROVIDERS=source`. It applies to all versions.

If several modules register the same version, the `providers` of your root module win.

## Try the example

[example/](example) has a small library with these targets:

| Target | Contents |
|---|---|
| `//example:foo_lib` | The library |
| `//example:foo_cli` | A program that uses the library |
| `//example:foo_lib_test` | A GoogleTest test |
| `//example:foo_lib_mull` | The mutation test, with LLVM 23 |
| `//example:foo_lib_mull_22` | The same mutation test, with LLVM 22 |

```bash
bazelisk test //...
```

The nix shell of this repository (`nix develop`) has Bazelisk and Buildifier, and `lld` on Linux. You do not need it to run the tests.

## How it works

Mull normally runs as a Clang plugin. The Clang that Bazel compiles from source is a static binary and cannot load the plugin. `mull_test` uses two other Mull tools instead, `mull-instrument` and `mull-rewriter`:

1. Clang compiles each source of the library to LLVM bitcode.
2. `mull-instrument` adds the mutants to the bitcode.
3. `mull-runner --dry-run` lists the mutants in a SQLite report.
4. `mull-rewriter` reads the report and writes the mutants into a copy of the source. An environment variable turns each mutant on.
5. Your C++ toolchain compiles the copy and links it with the test.
6. `mull-runner` runs the test once for each mutant.

[rewrite.sh](mull/private/rewrite.sh) does steps 1 to 4 in one Bazel action. [defs.bzl](mull/defs.bzl) has the rule and the macro.

### Where Mull and LLVM come from

- [extensions.bzl](mull/extensions.bzl) creates all the repositories. For each version that you register, it creates one repository for LLVM and one for the LLVM sources.
- [llvm_repository.bzl](third_party/llvm/llvm_repository.bzl) selects the provider when Bazel first needs that LLVM. The choice is not in `MODULE.bazel.lock`, so the lockfile is the same on each machine.
- The `nix` provider builds the `llvm-<version>` package of [flake.nix](flake.nix), so `flake.lock` sets the exact LLVM release. On Linux, the Mull tools also run with the glibc from nix, because the LLVM libraries need it. Your library and test use the glibc of your system.
- The `source` provider uses the build files and patches of the [`llvm`](https://registry.bazel.build/modules/llvm) module. That module can build only one version for each workspace, so `extensions.bzl` calls its internal repository rule once for each version.
- Mull 0.41.0 is an `http_archive`, although Mull has its own `MODULE.bazel`. Only the root module can patch or override a `bazel_dep`, so you would have to repeat that setup in your project.
- Mull looks for LLVM in system directories. `extensions.bzl` replaces the repositories that Mull creates for this, so Mull needs no patch to find LLVM.
- [external_use.patch](third_party/mull/external_use.patch) sets the Rust edition on Mull's Rust targets and fixes the version string. Mull sets both in ways that work only in its own workspace.

## Rough edges

- We tested macOS on Apple silicon with Xcode 27.3, and Ubuntu 24.04 on arm64 with GCC. Both used Bazel 9.3.0. On Linux, we tested only the `nix` provider.
- `mull_test` does not test mutants in headers. This includes templates and inline functions. The build log lists each header that has mutants.
- The mutation actions and tests do not use remote execution or the remote cache. Mull names each mutant after the absolute path of its source file.
- The Clang of the selected LLVM must be able to parse your library, even if you compile it with a different compiler. Clang gets the `copts`, defines and include paths of the library, and `--cxxopt`. It does not get flags from the toolchain or from `BAZEL_CXXOPTS`. If the library needs a C++ standard, set it in `copts`.
- `copts` and `local_defines` with Make variables, such as `$(location ...)`, do not work.
- `mull-rewriter` cannot write every mutant, for example a mutant in a macro. It prints the mutants that it skips in the build log.
- Bazel compiles `mull-runner` twice, once as a build tool and once for the test.
- Two machines can use different providers, and so different releases of the same LLVM version. The mutants can then differ. To prevent this, set one provider.
- If you install nix after Bazel selected another provider, run `bazelisk fetch --force //...` to select again.
- The `source` provider reads internal files of the `llvm` module. A new version of that module can break it. We tested 0.8.16.
- We support LLVM 19 to 23. nixpkgs removed the older versions, and the `llvm` module cannot build them.
- We tested LLVM 19 to 23 from nix, and 21 and 22 from source. For the `system` provider, we tested only `MULL_LLVM_PATH_21`.

## Update Mull

1. Change the version, URL and hash of `mull` in `mull/extensions.bzl`.
2. Change the version in `external_use.patch`.
3. Compare the hash of `mull_irm` with `mull_deps.bzl` in Mull.
4. Update the lockfile of the Rust crates:

   ```bash
   CARGO_BAZEL_REPIN=1 bazelisk build --nobuild @crates//:all
   ```

5. Run the tests of the example.
