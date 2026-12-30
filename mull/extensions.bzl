"""Selects the LLVMs that Mull is built with.

    mull = use_extension("@bazel_mull//mull:extensions.bzl", "mull")
    mull.llvm(version = "22")
    mull.llvm(version = "21")

The first version that is registered is the default of mull_test.
"""

load("@bazel_tools//tools/build_defs/repo:http.bzl", "http_archive")
load("@llvm//private:llvm_project_archive.bzl", "llvm_project_archive")
load("//third_party:generated_repository.bzl", "generated_repository")
load("//third_party/llvm:llvm_repository.bzl", "PROVIDERS", "llvm_repository")

_DEFAULT_VERSION = "22"

# Same archive as in mull_deps.bzl of Mull.
_IRM_BUILD = """
load("@rules_cc//cc:defs.bzl", "cc_library")

cc_library(
    name = "irm",
    srcs = glob(["lib/**/*.cpp"]),
    hdrs = glob(["include/**/*.h"]),
    includes = ["include"],
    visibility = ["//visibility:public"],
    deps = ["@llvm_{version}//:libllvm"],
)
"""

def _registered(mctx):
    """Returns {version: providers}, a module closer to the root wins."""
    registered = {}
    for module in mctx.modules:
        for tag in module.tags.llvm:
            if not tag.version.isdigit():
                fail("mull.llvm(version = \"%s\"): expected a major version, e.g. \"22\"" % tag.version)
            for provider in tag.providers:
                if provider not in PROVIDERS:
                    fail("mull.llvm(providers): unknown \"%s\", expected some of %s" % (provider, PROVIDERS))
            registered.setdefault(tag.version, tag.providers)
    return registered or {_DEFAULT_VERSION: PROVIDERS}

def _source_releases(mctx):
    """Returns {major: release}, the latest of each major that the llvm module can build."""
    latest = {}
    for release in json.decode(mctx.read(Label("@llvm//:llvm_versions.json"))):
        if "-" in release:
            continue  # A release candidate.
        number = [int(n) for n in release.split(".")]
        major = str(number[0])
        if major not in latest or number > latest[major]:
            latest[major] = number
    return {major: ".".join([str(n) for n in number]) for major, number in latest.items()}

def _source_patches(mctx, release):
    """Returns the patches that the extension of the llvm module applies to a release, in its order.

    They are private to the extension, in lists such as

        _LLVM_23_SOURCE_PATCHES = [
            "//3rd_party/llvm-project/23.x/patches:name.patch",
        ] + _DEFAULT_SOURCE_PATCHES
    """
    lists = {}
    name = None
    for line in mctx.read(Label("@llvm//extensions:llvm.bzl")).splitlines():
        if line.startswith("_") and line.endswith("_SOURCE_PATCHES = ["):
            name = line.split(" ")[0]
            lists[name] = []
        elif name and line.startswith("]"):
            lists[name] += [word for word in line.split(" ") if word.startswith("_")]
            name = None
        elif name and line.strip().startswith("\"//"):
            lists[name].append(line.strip().split("\"")[1])

    major, minor, patch = [int(n) for n in release.split(".")]
    patches = ["_LLVM_%d_SOURCE_PATCHES" % major]
    for _ in range(len(lists)):  # Lists of lists, there is no recursion in Starlark.
        flat = []
        for item in patches:
            if item.startswith("_") and item not in lists:
                fail("The llvm module has no list %s, mull/extensions.bzl must follow its extension" % item)
            flat += lists[item] if item.startswith("_") else [item]
        patches = flat

    # The extension has the same exception, these releases include the patch.
    if major == 23 and (minor, patch) >= (1, 3):
        patches = [p for p in patches if not p.endswith(":llvm-macho-arm64e-x1.patch")]
    return [Label("@llvm" + p) for p in patches]

def _source_repository(mctx, name, release):
    # The extension of the llvm module builds a single version, so use the rule below it.
    source = json.decode(mctx.read(Label("@llvm//:llvm_versions.json")))[release]
    llvm_project_archive(
        name = name,
        # Build files for the runtimes, e.g. libc. They need the repository to be named llvm-project, and
        # the ones of LLVM are enough here.
        overlay_files = {},
        patch_args = ["-p1"],
        patches = _source_patches(mctx, release),
        sha256 = source["sha256"],
        strip_prefix = source.get("strip_prefix", "llvm-project-%s.src" % release),
        targets = ["AArch64", "X86"],
        url = source["url"],
    )

def _mull_impl(mctx):
    registered = _registered(mctx)
    releases = _source_releases(mctx)

    for version, providers in registered.items():
        source = ""
        if version in releases:
            source = "llvm_project_" + version
            _source_repository(mctx, source, releases[version])
        llvm_repository(
            name = "llvm_" + version,
            providers = providers,
            source = source,
            version = version,
        )
        http_archive(
            name = "mull_irm_" + version,
            build_file_content = _IRM_BUILD.format(version = version),
            integrity = "sha256-Q55R01pg/rlks1RY5VKsfRAD0MHvGMSAPlcwKLoUjtE=",
            strip_prefix = "libirm-e45f8332108f4e2f9ed33bc42a32e5cd0cffa789",
            urls = ["https://github.com/mull-project/libirm/archive/e45f8332108f4e2f9ed33bc42a32e5cd0cffa789.zip"],
        )

    # Mull looks for LLVM in system directories by itself, and lists what it found in this repository.
    generated_repository(
        name = "available_llvm_versions",
        files = {
            "BUILD.bazel": "",
            "mull_llvm_versions.bzl": "AVAILABLE_LLVM_VERSIONS = %r\n" % registered.keys(),
        },
    )

    # An archive and not a bazel_dep: only the root module can patch or override a bazel_dep, so every
    # user would have to repeat that.
    http_archive(
        name = "mull",
        build_file = Label("//third_party/mull:mull.BUILD"),
        integrity = "sha256-EDnIXcRnT3qN1PSgy1Y60hJYdVKijffcrMy44xiZSTM=",
        patch_args = ["-p1"],
        patches = [Label("//third_party/mull:external_use.patch")],
        strip_prefix = "mull-0.41.0",
        url = "https://github.com/mull-project/mull/archive/refs/tags/0.41.0.tar.gz",
    )
    return mctx.extension_metadata(reproducible = True)

mull = module_extension(
    implementation = _mull_impl,
    tag_classes = {
        "llvm": tag_class(
            attrs = {
                "providers": attr.string_list(
                    default = PROVIDERS,
                    doc = "Where to look for this LLVM, the first that has it is used.",
                ),
                "version": attr.string(doc = "The major version, e.g. \"22\".", mandatory = True),
            },
            doc = "Registers an LLVM for mull_test.",
        ),
    },
)
