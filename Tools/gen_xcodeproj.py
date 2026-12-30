#!/usr/bin/env python3
"""重新生成 OrbitScan.xcodeproj/project.pbxproj。

新增或删除 App/、Shared/ 下的 Swift 文件后运行：

    python3 Tools/gen_xcodeproj.py

工程只有一个 iOS App target；Shared/ 里的纯逻辑同时由 Package.swift 编成 ScanCore 供单元测试使用。
ID 按文件路径顺序生成，结果是确定的，方便看 diff。
"""
import pathlib

ROOT = pathlib.Path(__file__).resolve().parent.parent
NAME = "OrbitScan"

counter = 0


def new_id():
    global counter
    counter += 1
    return "B0%022X" % counter


def q(value):
    return '"' + str(value).replace("\\", "\\\\").replace('"', '\\"') + '"'


def render(obj, indent):
    pad = "\t" * indent
    if isinstance(obj, dict):
        lines = ["{"]
        for k, v in obj.items():
            lines.append(f"{pad}\t{k} = {render(v, indent + 1)};")
        lines.append(pad + "}")
        return "\n".join(lines)
    if isinstance(obj, list):
        return "(" + "".join(f"{render(v, indent)}, " for v in obj) + ")"
    if isinstance(obj, int):
        return str(obj)
    if isinstance(obj, str) and len(obj) == 24 and obj.startswith("B0"):
        return obj
    return q(obj)


objects = {}


def add(obj):
    oid = new_id()
    objects[oid] = obj
    return oid


def file_type(path):
    return {
        ".swift": "sourcecode.swift",
        ".plist": "text.plist.xml",
        ".xcconfig": "text.xcconfig",
        ".xcassets": "folder.assetcatalog",
        ".md": "net.daringfireball.markdown",
    }[pathlib.Path(path).suffix]


def ref(path):
    return add({"isa": "PBXFileReference", "lastKnownFileType": file_type(path), "path": path, "sourceTree": "<group>"})


swift_files = sorted(str(p.relative_to(ROOT)) for d in ("App", "Shared") for p in (ROOT / d).rglob("*.swift"))

xcconfig = ref("Support/Signing.xcconfig")
readme = ref("README.md")
info_plist = ref("App/Info.plist")
assets = ref("App/Assets.xcassets")
source_refs = {path: ref(path) for path in swift_files}

product = add({"isa": "PBXFileReference", "explicitFileType": "wrapper.application", "includeInIndex": 0,
               "path": f"{NAME}.app", "sourceTree": "BUILT_PRODUCTS_DIR"})


def group(name, children):
    return add({"isa": "PBXGroup", "name": name, "children": children, "sourceTree": "<group>"})


app_group = group("App", [source_refs[p] for p in swift_files if p.startswith("App/")] + [assets, info_plist])
shared_group = group("Shared", [source_refs[p] for p in swift_files if p.startswith("Shared/")])
support_group = group("Support", [xcconfig])
products_group = group("Products", [product])
main_group = add({"isa": "PBXGroup", "children": [app_group, shared_group, support_group, readme, products_group],
                  "sourceTree": "<group>"})

build_files = [add({"isa": "PBXBuildFile", "fileRef": source_refs[p]}) for p in swift_files]
sources_phase = add({"isa": "PBXSourcesBuildPhase", "buildActionMask": 2147483647, "files": build_files,
                     "runOnlyForDeploymentPostprocessing": 0})
frameworks_phase = add({"isa": "PBXFrameworksBuildPhase", "buildActionMask": 2147483647, "files": [],
                        "runOnlyForDeploymentPostprocessing": 0})
resources_phase = add({"isa": "PBXResourcesBuildPhase", "buildActionMask": 2147483647,
                       "files": [add({"isa": "PBXBuildFile", "fileRef": assets})],
                       "runOnlyForDeploymentPostprocessing": 0})


def project_config(name):
    debug = name == "Debug"
    return add({"isa": "XCBuildConfiguration", "name": name, "baseConfigurationReference": xcconfig, "buildSettings": {
        "CLANG_ENABLE_MODULES": "YES",
        "SWIFT_OPTIMIZATION_LEVEL": "-Onone" if debug else "-O",
        "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "DEBUG" if debug else "",
        "SWIFT_COMPILATION_MODE": "singlefile" if debug else "wholemodule",
        "ONLY_ACTIVE_ARCH": "YES" if debug else "NO",
        "DEBUG_INFORMATION_FORMAT": "dwarf" if debug else "dwarf-with-dsym",
        "ENABLE_TESTABILITY": "YES" if debug else "NO",
        "VALIDATE_PRODUCT": "NO" if debug else "YES",
    }})


def target_config(name):
    return add({"isa": "XCBuildConfiguration", "name": name, "buildSettings": {
        "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon",
        "ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME": "AccentColor",
        "INFOPLIST_FILE": "App/Info.plist",
        "GENERATE_INFOPLIST_FILE": "NO",
        "PRODUCT_NAME": NAME,
        "PRODUCT_MODULE_NAME": NAME,
        "PRODUCT_BUNDLE_IDENTIFIER": "$(SCAN_BUNDLE_ID)",
        "LD_RUNPATH_SEARCH_PATHS": "$(inherited) @executable_path/Frameworks",
        "ENABLE_PREVIEWS": "YES",
        "SKIP_INSTALL": "NO",
    }})


project_configs = add({"isa": "XCConfigurationList", "buildConfigurations": [project_config("Debug"), project_config("Release")],
                       "defaultConfigurationIsVisible": 0, "defaultConfigurationName": "Release"})
target_configs = add({"isa": "XCConfigurationList", "buildConfigurations": [target_config("Debug"), target_config("Release")],
                      "defaultConfigurationIsVisible": 0, "defaultConfigurationName": "Release"})

TARGET_ID = add({"isa": "PBXNativeTarget", "name": NAME, "buildConfigurationList": target_configs,
                 "buildPhases": [sources_phase, frameworks_phase, resources_phase], "buildRules": [],
                 "dependencies": [], "productName": NAME, "productReference": product,
                 "productType": "com.apple.product-type.application"})

project = add({"isa": "PBXProject", "attributes": {"BuildIndependentTargetsInParallel": "YES", "LastUpgradeCheck": "1600"},
               "buildConfigurationList": project_configs, "compatibilityVersion": "Xcode 14.0",
               "developmentRegion": "zh_CN", "hasScannedForEncodings": 0, "knownRegions": ["zh_CN", "en", "Base"],
               "mainGroup": main_group, "productRefGroup": products_group, "projectDirPath": "", "projectRoot": "",
               "targets": [TARGET_ID]})

body = "\n".join(f"\t\t{oid} = {render(obj, 2)};" for oid, obj in objects.items())
text = f"""// !$*UTF8*$!
{{
\tarchiveVersion = 1;
\tclasses = {{
\t}};
\tobjectVersion = 56;
\tobjects = {{
{body}
\t}};
\trootObject = {project};
}}
"""
out = ROOT / f"{NAME}.xcodeproj" / "project.pbxproj"
out.parent.mkdir(parents=True, exist_ok=True)
out.write_text(text, encoding="utf-8")

scheme = ROOT / f"{NAME}.xcodeproj" / "xcshareddata" / "xcschemes" / f"{NAME}.xcscheme"
scheme.parent.mkdir(parents=True, exist_ok=True)
buildable = (f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{TARGET_ID}" '
             f'BuildableName="{NAME}.app" BlueprintName="{NAME}" ReferencedContainer="container:{NAME}.xcodeproj"/>')
scheme.write_text(f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="1600" version="1.7">
  <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES">
    <BuildActionEntries><BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">
      {buildable}
    </BuildActionEntry></BuildActionEntries>
  </BuildAction>
  <TestAction buildConfiguration="Debug"/>
  <LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO">
    <BuildableProductRunnable runnableDebuggingMode="0">{buildable}</BuildableProductRunnable>
  </LaunchAction>
  <ProfileAction buildConfiguration="Release"><BuildableProductRunnable runnableDebuggingMode="0">{buildable}</BuildableProductRunnable></ProfileAction>
  <AnalyzeAction buildConfiguration="Debug"/>
  <ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>
""", encoding="utf-8")
print(f"wrote {out.relative_to(ROOT)} ({len(swift_files)} Swift files)")
