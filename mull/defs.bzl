"""Mutation testing with Mull.

mull_test writes the mutants into copies of the sources of a library:

    clang -> mull-instrument -> mull-runner --dry-run -> mull-rewriter

The first three steps find the mutants and the last one writes them. Your C++ toolchain compiles the
result, so the tested program does not depend on the LLVM that Mull uses.
"""

load("@available_llvm_versions//:mull_llvm_versions.bzl", "AVAILABLE_LLVM_VERSIONS")
load("@bazel_tools//tools/cpp:toolchain_utils.bzl", "find_cpp_toolchain", "use_cpp_toolchain")
load("@rules_cc//cc:defs.bzl", "cc_test")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("@rules_shell//shell:sh_test.bzl", "sh_test")

_RUNNER = Label("@mull//rust/mull-tools:mull-runner")

_LibraryInfo = provider(
    "How a cc_library is built.",
    fields = ["srcs", "private_hdrs", "copts", "local_defines", "linkopts", "deps"],
)

def _library_aspect_impl(_target, ctx):
    attr = ctx.rule.attr
    srcs = [f for f in ctx.rule.files.srcs if f.extension in ["cc", "cpp", "cxx"]]
    return [_LibraryInfo(
        srcs = srcs,
        private_hdrs = [f for f in ctx.rule.files.srcs if f not in srcs],
        copts = attr.copts,
        local_defines = attr.local_defines,
        linkopts = attr.linkopts,
        deps = [d[CcInfo] for d in attr.deps + getattr(attr, "implementation_deps", [])],
    )]

_library_aspect = aspect(implementation = _library_aspect_impl)

def _rewrite(ctx, library, context):
    """Declares the action that writes the mutants, returns the rewritten sources."""
    outs = [ctx.actions.declare_file(ctx.label.name + "/" + f.path) for f in library.srcs]

    args = ctx.actions.args()
    args.add(outs[0].path.removesuffix("/" + library.srcs[0].path))
    args.add_all(library.srcs)
    args.add("--")
    args.add_all(ctx.fragments.cpp.cxxopts)
    args.add_all(library.copts)
    args.add_all(context.defines, before_each = "-D")
    args.add_all(library.local_defines, before_each = "-D")
    args.add_all(context.quote_includes, before_each = "-iquote")
    args.add_all(context.includes, before_each = "-I")
    args.add_all(context.system_includes, before_each = "-isystem")
    args.add_all(context.external_includes, before_each = "-isystem")

    stddef = [f for f in ctx.files.resource_headers if f.path.endswith("/include/stddef.h")]
    ctx.actions.run(
        executable = ctx.executable._rewrite,
        arguments = [args],
        inputs = depset(
            library.srcs + library.private_hdrs + ctx.files.resource_headers + [ctx.file.config],
            transitive = [context.headers],
        ),
        outputs = outs,
        tools = [
            ctx.attr.clang[DefaultInfo].files_to_run,
            ctx.attr.instrument[DefaultInfo].files_to_run,
            ctx.attr.rewriter[DefaultInfo].files_to_run,
            ctx.attr.runner[DefaultInfo].files_to_run,
        ],
        env = {
            "CLANG": ctx.executable.clang.path,
            "INSTRUMENT": ctx.executable.instrument.path,
            "MULL_CONFIG": ctx.file.config.path,
            "PATH": "/usr/bin:/bin",
            "RESOURCE_HEADER": stddef[0].path,
            "REWRITER": ctx.executable.rewriter.path,
            "RUNNER": ctx.executable.runner.path,
        },
        # Mull names the mutants after the absolute path of the source.
        execution_requirements = {"no-remote": "1"},
        mnemonic = "MullRewrite",
        progress_message = "Mutating %{label}",
    )
    return outs

def _mutated_library_impl(ctx):
    library = ctx.attr.library[_LibraryInfo]
    if not library.srcs:
        fail("%s has no C++ sources to mutate" % ctx.attr.library.label)
    original = ctx.attr.library[CcInfo].compilation_context
    context = cc_common.merge_cc_infos(
        cc_infos = [CcInfo(compilation_context = original)] + library.deps,
    ).compilation_context
    srcs = _rewrite(ctx, library, context)

    cc_toolchain = find_cpp_toolchain(ctx)
    features = cc_common.configure_features(
        ctx = ctx,
        cc_toolchain = cc_toolchain,
        requested_features = ctx.features,
        unsupported_features = ctx.disabled_features,
    )
    _, objects = cc_common.compile(
        actions = ctx.actions,
        name = ctx.label.name,
        cc_toolchain = cc_toolchain,
        compilation_contexts = [context],
        feature_configuration = features,
        local_defines = library.local_defines,
        private_hdrs = library.private_hdrs,
        # For includes relative to the original source.
        quote_includes = {f.dirname or ".": None for f in library.srcs}.keys(),
        srcs = srcs,
        user_compile_flags = library.copts,
    )
    linking_context, _ = cc_common.create_linking_context_from_compilation_outputs(
        actions = ctx.actions,
        name = ctx.label.name,
        alwayslink = True,
        cc_toolchain = cc_toolchain,
        compilation_outputs = objects,
        disallow_dynamic_library = True,
        feature_configuration = features,
        linking_contexts = [d.linking_context for d in library.deps],
        user_link_flags = library.linkopts,
    )
    return [
        CcInfo(compilation_context = original, linking_context = linking_context),
        DefaultInfo(files = depset(srcs)),
    ]

def _tool():
    return attr.label(allow_files = True, cfg = "exec", executable = True, mandatory = True)

_mutated_library = rule(
    implementation = _mutated_library_impl,
    attrs = {
        "clang": _tool(),
        "config": attr.label(allow_single_file = True, mandatory = True),
        "instrument": _tool(),
        "library": attr.label(aspects = [_library_aspect], mandatory = True, providers = [CcInfo]),
        "resource_headers": attr.label(cfg = "exec", mandatory = True),
        "rewriter": _tool(),
        "runner": _tool(),
        "_rewrite": attr.label(
            allow_single_file = True,
            cfg = "exec",
            default = "//mull/private:rewrite.sh",
            executable = True,
        ),
    },
    fragments = ["cpp"],
    toolchains = use_cpp_toolchain(),
)

def mull_test(name, library, srcs, deps = [], config = None, llvm = None, runner_args = [], tags = [], **kwargs):
    """Fails if a mutant of the library survives the test.

    Args:
        name: Name of the test.
        library: The cc_library to mutate. Its sources are mutated, its headers are not.
        srcs: Sources of the test.
        deps: Dependencies of the test, without the library.
        config: Mull configuration, all the C++ mutators by default.
        llvm: The LLVM version that Mull uses, one that is registered with mull.llvm. The first by default.
        runner_args: More options of mull-runner, e.g. ["--mutation-score-threshold=80"].
        tags: Tags of the test.
        **kwargs: Other attributes of the test, e.g. size.
    """
    config = config or Label("//mull:mull.yml")
    llvm = llvm or AVAILABLE_LLVM_VERSIONS[0]
    if llvm not in AVAILABLE_LLVM_VERSIONS:
        fail("LLVM %s is not registered, add mull.llvm(version = \"%s\") to MODULE.bazel. Registered: %s" % (
            llvm,
            llvm,
            ", ".join(AVAILABLE_LLVM_VERSIONS),
        ))
    _mutated_library(
        name = name + ".mutated",
        testonly = True,
        clang = Label("@mull//:clangxx-%s" % llvm),
        config = config,
        instrument = Label("@mull//:mull-instrument-%s" % llvm),
        library = library,
        resource_headers = Label("@mull//:resource_headers-%s" % llvm),
        rewriter = Label("@mull//:mull-rewriter-%s" % llvm),
        runner = _RUNNER,
        tags = ["manual"],
    )
    cc_test(
        name = name + ".bin",
        srcs = srcs,
        linkstatic = True,
        tags = ["manual"],
        deps = [name + ".mutated"] + deps,
    )
    sh_test(
        name = name,
        srcs = [Label("//mull/private:run.sh")],
        args = [
            "$(rootpath %s)" % label
            for label in [_RUNNER, config, ":%s.bin" % name]
        ] + runner_args,
        data = [
            config,
            name + ".bin",
            _RUNNER,
        ],
        # The report quotes the sources by their absolute path.
        tags = tags + ["no-remote"],
        **kwargs
    )
