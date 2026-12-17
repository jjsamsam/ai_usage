#!/usr/bin/env python3
"""Regenerate the checked-in Xcode project without external tools."""
from hashlib import sha256
from pathlib import Path
import json

root = Path(__file__).resolve().parents[1]
project = root / "AIUsage.xcodeproj"
project.mkdir(exist_ok=True)
objects = {}

def ref(name):
    return sha256(name.encode()).hexdigest()[:24].upper()

def q(value):
    return json.dumps(value, ensure_ascii=False)

def obj(name, content):
    ident = ref(name)
    if ident in objects:
        raise ValueError(f"duplicate object {name}")
    objects[ident] = content
    return ident

def ids(entries):
    return "(" + "".join(value + "," for value in entries) + ")"

def props(values):
    return "{ " + " ".join(f"{key} = {value};" for key, value in values.items()) + " }"

sources = {
    "Core": ["Sources/Core/UsageTypes.swift", "Sources/Core/UsageDisk.swift"],
    "Shared UI": ["SharedUI/DashboardViews.swift", "SharedUI/Usage.entitlements"],
    "App": ["App/AIUsageApp.swift", "App/UsageModel.swift", "App/ManageTargets.swift", "App/ManualEntry.swift"],
    "Widget": ["Widget/AIUsageWidget.swift", "Widget/Info.plist"],
    "UI Tests": ["UITests/UsageUITests.swift"],
}
types = {".swift": "sourcecode.swift", ".plist": "text.plist.xml", ".entitlements": "text.plist.entitlements"}
groups, files = [], {}
for group, paths in sources.items():
    children = []
    for path in paths:
        files[path] = obj(f"ref:{path}", f"isa = PBXFileReference; lastKnownFileType = {types[Path(path).suffix]}; name = {q(Path(path).name)}; path = {q(path)}; sourceTree = SOURCE_ROOT;")
        children.append(files[path])
    groups.append(obj(f"group:{group}", f"isa = PBXGroup; children = {ids(children)}; name = {q(group)}; sourceTree = \"<group>\";"))
products = {}
for target, ext, kind in (
    ("AIUsage", ".app", "wrapper.application"),
    ("AIUsageWidget", ".appex", "wrapper.app-extension"),
    ("AIUsageUITests", ".xctest", "wrapper.cfbundle"),
):
    products[target] = obj(f"product:{target}", f"isa = PBXFileReference; explicitFileType = {q(kind)}; includeInIndex = 0; path = {q(target+ext)}; sourceTree = BUILT_PRODUCTS_DIR;")
product_group = obj("products", f"isa = PBXGroup; children = {ids(products.values())}; name = Products; sourceTree = \"<group>\";")
signing_ref = obj("ref:Config/Signing.xcconfig", 'isa = PBXFileReference; lastKnownFileType = text.xcconfig; path = Config/Signing.xcconfig; sourceTree = SOURCE_ROOT;')
main_group = obj("main", f"isa = PBXGroup; children = {ids(groups+[signing_ref, product_group])}; sourceTree = \"<group>\";")

def dependency(owner, target):
    pair = f"{owner}:{target}"
    proxy = obj(f"proxy:{pair}", f"isa = PBXContainerItemProxy; containerPortal = {ref('project')}; proxyType = 1; remoteGlobalIDString = {ref('target:'+target)}; remoteInfo = {target};")
    return obj(f"dep:{pair}", f"isa = PBXTargetDependency; target = {ref('target:'+target)}; targetProxy = {proxy};")

embed_build = obj("embed:build", f"isa = PBXBuildFile; fileRef = {products['AIUsageWidget']}; settings = {{ ATTRIBUTES = (RemoveHeadersOnCopy, CodeSignOnCopy,); }};")
embed_phase = obj("embed:phase", f"isa = PBXCopyFilesBuildPhase; buildActionMask = 2147483647; dstPath = \"\"; dstSubfolderSpec = 13; files = ({embed_build},); name = \"Embed App Extensions\"; runOnlyForDeploymentPostprocessing = 0;")

def configs(owner, settings_fn):
    children = []
    signing = f"baseConfigurationReference = {signing_ref}; " if owner in ("AIUsage", "AIUsageWidget") else ""
    for mode in ("Debug", "Release"):
        settings = props(settings_fn(mode))
        children.append(obj(f"config:{owner}:{mode}", f"isa = XCBuildConfiguration; {signing}buildSettings = {settings}; name = {mode};"))
    return obj(f"configlist:{owner}", f"isa = XCConfigurationList; buildConfigurations = {ids(children)}; defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;")

def base_settings(mode):
    base = {
        "SDKROOT": "iphoneos", "IPHONEOS_DEPLOYMENT_TARGET": "17.0", "SWIFT_VERSION": "5.0",
        "CLANG_ENABLE_MODULES":"YES", "DEBUG_INFORMATION_FORMAT": q("dwarf-with-dsym"), "ENABLE_USER_SCRIPT_SANDBOXING": "YES",
        "DEVELOPMENT_LANGUAGE": "ko", "ONLY_ACTIVE_ARCH": "YES" if mode == "Debug" else "NO",
    }
    if mode == "Debug":
        base.update({"SWIFT_OPTIMIZATION_LEVEL": q("-Onone"), "SWIFT_ACTIVE_COMPILATION_CONDITIONS": q("DEBUG $(inherited)")})
    else:
        base.update({"SWIFT_COMPILATION_MODE": "wholemodule", "VALIDATE_PRODUCT": "YES"})
    return base

configs_root = configs("project", base_settings)

def target_configs(target, mode):
    base = {
        "PRODUCT_NAME": q("$(TARGET_NAME)"), "MARKETING_VERSION": "1.0", "CURRENT_PROJECT_VERSION": "1",
        "TARGETED_DEVICE_FAMILY": q("1"), "CODE_SIGN_STYLE": "Automatic",
        "PRODUCT_BUNDLE_IDENTIFIER": q("local.jongho.aiusage" + {"AIUsage": "", "AIUsageWidget": ".widget", "AIUsageUITests": ".uitests"}[target]),
        "GENERATE_INFOPLIST_FILE": "YES",
    }
    if target != "AIUsageUITests":
        base["CODE_SIGN_ENTITLEMENTS"] = q("SharedUI/Usage.entitlements")
    if target == "AIUsage":
        base.update({"INFOPLIST_KEY_CFBundleDisplayName": q("AI 사용량"),
                     "INFOPLIST_KEY_UIApplicationSceneManifest_Generation": "YES",
                     "INFOPLIST_KEY_UILaunchScreen_Generation": "YES",
                     "INFOPLIST_KEY_UISupportedInterfaceOrientations": q("UIInterfaceOrientationPortrait"),
                     "LD_RUNPATH_SEARCH_PATHS": q("$(inherited) @executable_path/Frameworks")})
    elif target == "AIUsageWidget":
        base.update({"INFOPLIST_FILE": q("Widget/Info.plist"), "APPLICATION_EXTENSION_API_ONLY": "YES", "SKIP_INSTALL": "YES",
                     "LD_RUNPATH_SEARCH_PATHS": q("$(inherited) @executable_path/Frameworks @executable_path/../../Frameworks")})
    else:
        base["TEST_TARGET_NAME"] = "AIUsage"
    return base

specs = (
    ("AIUsage", "application", sources["App"] + sources["Core"] + sources["Shared UI"], [embed_phase], ["AIUsageWidget"]),
    ("AIUsageWidget", "app-extension", sources["Widget"] + sources["Core"] + sources["Shared UI"], [], []),
    ("AIUsageUITests", "bundle.ui-testing", sources["UI Tests"], [], ["AIUsage"]),
)

for target, kind, paths, extra, linked in specs:
    buildfiles = [obj(f"{target}:build:{path}", f"isa = PBXBuildFile; fileRef = {files[path]};") for path in paths if path.endswith(".swift")]
    src = obj(f"{target}:sources", f"isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = {ids(buildfiles)}; runOnlyForDeploymentPostprocessing = 0;")
    deps = [dependency(target, other) for other in linked]
    cc = configs(target, lambda mode: target_configs(target, mode))
    obj(f"target:{target}", f"isa = PBXNativeTarget; buildConfigurationList = {cc}; buildPhases = {ids([src]+extra)}; buildRules = (); dependencies = {ids(deps)}; name = {target}; productName = {target}; productReference = {products[target]}; productType = {q('com.apple.product-type.'+kind)};")

attrs = "{" + "".join(f"{ref('target:'+s)} = {{CreatedOnToolsVersion = 16.0; {'TestTargetID = '+ref('target:AIUsage')+';' if s.endswith('UITests') else 'SystemCapabilities = {com.apple.ApplicationGroups.iOS = {enabled = 1;};};'} }};" for s, *_ in specs) + "}"
rootid = obj("project", f"isa = PBXProject; attributes = {{ BuildIndependentTargetsInParallel = 1; LastSwiftUpdateCheck = 1600; LastUpgradeCheck = 1600; TargetAttributes = {attrs}; }}; buildConfigurationList = {configs_root}; compatibilityVersion = \"Xcode 14.0\"; developmentRegion = ko; hasScannedForEncodings = 0; knownRegions = (ko,en,Base,); mainGroup = {main_group}; productRefGroup = {product_group}; projectDirPath = \"\"; projectRoot = \"\"; targets = {ids(ref('target:'+s) for s, *_ in specs)};")
output = "// !$*UTF8*$!\n{ archiveVersion = 1; classes = {}; objectVersion = 56; objects = {\n"
output += "".join(f"\t{ident} = {{ {content} }};\n" for ident, content in objects.items())
output += f"}}; rootObject = {rootid}; }}\n"
(project / "project.pbxproj").write_text(output)
schemes = project / "xcshareddata/xcschemes"
schemes.mkdir(parents=True, exist_ok=True)

def build_ref(target, file):
    return f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{ref("target:"+target)}" BuildableName="{file}" BlueprintName="{target}" ReferencedContainer="container:AIUsage.xcodeproj"/>'

app = build_ref("AIUsage", "AIUsage.app")
test = build_ref("AIUsageUITests", "AIUsageUITests.xctest")
(schemes / "AIUsage.xcscheme").write_text(f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="1600" version="1.7">
<BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES">
<BuildActionEntries><BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">{app}</BuildActionEntry></BuildActionEntries>
</BuildAction>
<TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB"><Testables><TestableReference skipped="NO">{test}</TestableReference></Testables></TestAction>
<LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO"><BuildableProductRunnable runnableDebuggingMode="0">{app}</BuildableProductRunnable></LaunchAction>
<ProfileAction buildConfiguration="Release"><BuildableProductRunnable runnableDebuggingMode="0">{app}</BuildableProductRunnable></ProfileAction>
<AnalyzeAction buildConfiguration="Debug"/>
<ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>
""")
