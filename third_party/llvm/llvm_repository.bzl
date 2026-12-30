"""An LLVM from nix, the system or source, in the shape of the repositories Mull expects."""

PROVIDERS = ["nix", "system", "source"]

_PREBUILT_BUILD = """
load("@bazel_skylib//rules:native_binary.bzl", "native_binary")
load("@rules_cc//cc:defs.bzl", "cc_import", "cc_library")

package(default_visibility = ["//visibility:public"])

[cc_import(
    name = name + "_import",
    hdrs = glob(["include/%s/**" % d for d in dirs]),
    shared_library = "lib/" + dylib,
) for name, dirs, dylib in [
    ("libllvm", ["llvm", "llvm-c"], "{libllvm}"),
    ("libclang", ["clang", "clang-c"], "{libclang}"),
]]

[cc_library(
    name = name,
    includes = ["include"],
    linkopts = {linkopts},
    deps = [name + "_import"],
) for name in ["libllvm", "libclang"]]

[native_binary(
    name = name,
    src = "bin/" + src,
    out = name,
) for name, src in [("clang", "clang"), ("clangxx", "clang++")]]

# The headers of Clang itself, e.g. stddef.h.
filegroup(
    name = "resource_headers",
    srcs = glob(["resource/include/**"]),
)
"""

_SOURCE_BUILD = """
load("@rules_cc//cc:defs.bzl", "cc_library")

package(default_visibility = ["//visibility:public"])

cc_library(
    name = "libllvm",
    deps = ["@{source}//llvm:" + lib for lib in {llvm_libs}],
)

cc_library(
    name = "libclang",
    deps = [":libllvm"] + ["@{source}//clang:" + lib for lib in {clang_libs}],
)

# The same binary takes C++ by the extension of the source, nothing is linked with it.
[alias(
    name = name,
    actual = "@{source}//clang:clang",
) for name in ["clang", "clangxx"]]

# The headers of Clang itself, e.g. stddef.h.
alias(
    name = "resource_headers",
    actual = "@{source}//clang:builtin_headers_gen",
)
"""

_LLVM_LIBS = [
    "BitWriter",
    "Core",
    "Coverage",
    "Demangle",
    "IRReader",
    "Passes",
    "ProfileData",
    "Support",
    "TransformUtils",
]

_CLANG_LIBS = [
    "ast",
    "ast_matchers",
    "basic",
    "driver",
    "frontend",
    "lex",
    "rewrite",
    "sema",
    "tooling",
]

def _shared_library(ctx, prefix, name):
    """Returns the file name of a shared library, None if there is none."""
    extension = "dylib" if ctx.os.name.startswith("mac") else "so"
    lib = prefix.get_child("lib")
    if not lib.exists:
        return None
    files = [f.basename for f in lib.readdir()]
    for start in ["%s.%s" % (name, extension), "%s-%s.%s" % (name, ctx.attr.version, extension)]:
        # On Linux, programs look for the name with the version, e.g. libLLVM.so.22.1.
        versioned = sorted([f for f in files if f.startswith(start + ".")])
        if versioned:
            return versioned[-1]
        if start in files:
            return start
    return None

def _linkopts(prefix):
    """Returns the options to run with the glibc of nix, which its libraries need."""
    runtime = prefix.get_child("runtime")
    if not runtime.exists:
        return []
    return [
        "-Wl,--dynamic-linker=%s" % runtime.get_child("loader").realpath,
        "-Wl,-rpath,%s" % runtime.get_child("lib").realpath,
    ]

def _use_prebuilt(ctx, prefix):
    """Uses the LLVM in a directory, returns what is wrong with it or None."""
    clang = prefix.get_child("bin", "clang++")
    if not clang.exists:
        return "no %s" % clang
    for header in ["llvm/IR/Module.h", "clang/AST/AST.h"]:
        if not prefix.get_child("include", *header.split("/")).exists:
            return "no %s in %s/include" % (header, prefix)
    libllvm = _shared_library(ctx, prefix, "libLLVM")
    libclang = _shared_library(ctx, prefix, "libclang-cpp")
    if not libllvm or not libclang:
        return "no shared libLLVM and libclang-cpp in %s/lib" % prefix
    result = ctx.execute([clang, "-dumpversion"])
    if result.stdout.split(".")[0].strip() != ctx.attr.version:
        return "%s is version %s" % (clang, result.stdout.strip() or result.stderr.strip())
    resource_dir = ctx.execute([clang, "-print-resource-dir"]).stdout.strip()

    for directory in ["bin", "include", "lib"]:
        ctx.symlink(prefix.get_child(directory), directory)
    ctx.symlink(resource_dir, "resource")
    ctx.file("BUILD.bazel", _PREBUILT_BUILD.format(
        libclang = libclang,
        libllvm = libllvm,
        linkopts = _linkopts(prefix),
    ))
    return None

def _nix(ctx):
    nix = ctx.which("nix") or ctx.path("/nix/var/nix/profiles/default/bin/nix")
    if not nix.exists:
        return "nix is not installed"

    # Only these files, so that nix does not copy the whole repository to its store.
    for name in ["flake.nix", "flake.lock"]:
        ctx.file("flake/" + name, ctx.read(ctx.attr._flake.relative(":" + name)))
    ctx.report_progress("Getting LLVM %s from nix" % ctx.attr.version)
    result = ctx.execute([
        nix,
        "--extra-experimental-features",
        "nix-command flakes",
        "build",
        "path:%s#llvm-%s" % (ctx.path("flake"), ctx.attr.version),
        # The link also protects the package from the garbage collector.
        "--out-link",
        ctx.path("nix"),
    ], timeout = 3600)
    if result.return_code:
        return "nix build failed: " + result.stderr.strip()[-500:]
    return _use_prebuilt(ctx, ctx.path("nix"))

def _system(ctx):
    version = ctx.attr.version
    prefix = ctx.getenv("MULL_LLVM_PATH_" + version)
    if prefix:
        return _use_prebuilt(ctx, ctx.path(prefix))
    problems = []
    for prefix in {
        "linux": ["/usr/lib/llvm-" + version],
        "mac os x": ["/opt/homebrew/opt/llvm@" + version, "/usr/local/opt/llvm@" + version],
    }.get(ctx.os.name, []):
        # To notice when this LLVM is installed or removed.
        ctx.watch(ctx.path(prefix).get_child("bin", "clang++"))
        problem = _use_prebuilt(ctx, ctx.path(prefix))
        if not problem:
            return None
        problems.append(problem)
    return ", ".join(problems) or "unknown system " + ctx.os.name

def _source(ctx):
    if not ctx.attr.source:
        return "the llvm module cannot build this version"
    new = int(ctx.attr.version) >= 22
    ctx.file("BUILD.bazel", _SOURCE_BUILD.format(
        clang_libs = _CLANG_LIBS + (["options"] if new else []),
        llvm_libs = _LLVM_LIBS + (["Plugins"] if new else []),
        source = ctx.attr.source,
    ))
    return None

def _llvm_repository_impl(ctx):
    problems = []
    override = ctx.getenv("MULL_LLVM_PROVIDERS")
    for provider in override.split(",") if override else ctx.attr.providers:
        if provider not in PROVIDERS:
            fail("Unknown LLVM provider \"%s\", expected some of %s" % (provider, PROVIDERS))
        problem = {"nix": _nix, "source": _source, "system": _system}[provider](ctx)
        if not problem:
            # buildifier: disable=print
            print("Mull uses LLVM %s from %s%s" % (
                ctx.attr.version,
                provider,
                " (%s)" % "; ".join(problems) if problems else "",
            ))
            return
        problems.append("%s: %s" % (provider, problem))
    fail("LLVM %s not found\n  %s" % (ctx.attr.version, "\n  ".join(problems)))

llvm_repository = repository_rule(
    implementation = _llvm_repository_impl,
    attrs = {
        "providers": attr.string_list(mandatory = True),
        "source": attr.string(doc = "The repository with the sources, empty if there is none."),
        "version": attr.string(mandatory = True),
        "_flake": attr.label(default = "//:flake.nix"),
    },
)
