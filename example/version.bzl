load("//mull:defs.bzl", "mull_test")

def mull_tests_with_versions(name, versions):
    for version in versions:
        mull_test(
            name = name + "_" + version,
            size = "small",
            srcs = ["foo_lib_test.cpp"],
            library = ":foo_lib",
            llvm = version,
            deps = ["@googletest//:gtest_main"],
        )
