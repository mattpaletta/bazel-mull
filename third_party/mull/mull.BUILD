# Replaces the root package of Mull, which also builds release packages.
load("@available_llvm_versions//:mull_llvm_versions.bzl", "AVAILABLE_LLVM_VERSIONS")
load("//:mull_build.bzl", "mull_build")

package(default_visibility = ["//visibility:public"])

mull_build(name = "mull")

# For mull_test, which cannot see the repositories of the versions.
[alias(
    name = "%s-%s" % (name, version),
    actual = "@llvm_%s//:%s" % (version, name),
) for name in [
    "clangxx",
    "resource_headers",
] for version in AVAILABLE_LLVM_VERSIONS]
