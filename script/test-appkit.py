#!/usr/bin/env python3
"""Run existing foreground XCTest cases in isolated AppKit host processes."""

import argparse
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile

TESTS = (
    ('EligoTests.BrowserSettingsIntegrationTests',
     'testRecoveryFocusesRuleSearchWithoutChangingTheSettingsSection'),
    ('EligoTests.BrowserSettingsIntegrationTests',
     'testMenuRecallsTheFrontmostNestedPasteSheetAndPreservesItsDraft'),
    ('EligoTests.ChooserKeyboardFocusTests',
     'testReopenedForegroundPanelStartsAtChooserAndTabsToCopy'),
    ('EligoTests.ChooserKeyboardFocusTests',
     'testOutsideClickFadeWithoutSuccessorDoesNotPromoteSettings'),
)

HOST = r'''
#import <AppKit/AppKit.h>
#import <XCTest/XCTest.h>

@interface AppKitTestHost : NSObject <NSApplicationDelegate, XCTestObservation>
@end

@implementation AppKitTestHost
- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    [self performSelector:@selector(runTests) withObject:nil afterDelay:0];
}

- (void)runTests {
    NSError *error = nil;
    NSString *path = NSProcessInfo.processInfo.environment[@"ELIGO_APPKIT_TEST_BUNDLE"];
    NSBundle *bundle = [NSBundle bundleWithPath:path];
    if (!bundle) {
        fprintf(stderr, "Invalid test bundle: %s\n", path.UTF8String);
        exit(2);
    }
    if (![bundle loadAndReturnError:&error]) {
        NSLog(@"Cannot load test bundle %@: %@", path, error);
        exit(2);
    }
    [NSApp activateIgnoringOtherApps:YES];
    [XCTestObservationCenter.sharedTestObservationCenter addTestObserver:self];
    NSString *className = NSProcessInfo.processInfo.environment[@"ELIGO_APPKIT_TEST_CLASS"];
    NSString *methodName = NSProcessInfo.processInfo.environment[@"ELIGO_APPKIT_TEST_METHOD"];
    XCTestSuite *suite = [NSClassFromString(className) defaultTestSuite];
    NSString *shortClassName = [className componentsSeparatedByString:@"."].lastObject;
    NSString *testName = [NSString stringWithFormat:@"-[%@ %@]", shortClassName, methodName];
    NSPredicate *matches = [NSPredicate predicateWithFormat:@"name == %@", testName];
    NSArray<XCTest *> *cases = [suite.tests filteredArrayUsingPredicate:matches];
    if (cases.count != 1) {
        fprintf(stderr, "Found %lu tests for %s/%s\n", (unsigned long)cases.count,
                className.UTF8String, methodName.UTF8String);
        NSLog(@"Available test names: %@", [suite.tests valueForKey:@"name"]);
        exit(2);
    }
    printf("ELIGO_APPKIT_START method=%s/%s pid=%d policy=%ld\n", className.UTF8String,
           methodName.UTF8String, NSProcessInfo.processInfo.processIdentifier, (long)NSApp.activationPolicy);
    fflush(stdout);
    XCTest *test = cases.firstObject;
    [test runTest];
    XCTestRun *run = test.testRun;
    BOOL passed = run.executionCount == 1 && run.skipCount == 0 && run.hasSucceeded;
    printf("ELIGO_APPKIT_TEST method=%s/%s executed=%lu skipped=%lu failures=%lu passed=%s\n",
           className.UTF8String, methodName.UTF8String, (unsigned long)run.executionCount,
           (unsigned long)run.skipCount, (unsigned long)run.totalFailureCount,
           passed ? "true" : "false");
    fflush(stdout);
    exit(passed ? 0 : 1);
}

- (void)testCase:(XCTestCase *)testCase didRecordIssue:(XCTIssue *)issue {
    fprintf(stderr, "ELIGO_APPKIT_ASSERT %s\n", issue.compactDescription.UTF8String);
    fprintf(stderr, "ELIGO_APPKIT_STATE active=%d running=%d policy=%ld key=%ld\n",
            NSApp.isActive, NSApp.isRunning, (long)NSApp.activationPolicy, (long)NSApp.keyWindow.windowNumber);
    for (NSWindow *window in NSApp.windows) {
        fprintf(stderr, "ELIGO_APPKIT_WINDOW number=%ld class=%s visible=%d key=%d space=%d sheet=%ld\n",
                (long)window.windowNumber, NSStringFromClass(window.class).UTF8String,
                window.isVisible, window.isKeyWindow, window.isOnActiveSpace,
                (long)window.attachedSheet.windowNumber);
    }
}
@end

int main(void) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        __attribute__((objc_precise_lifetime)) AppKitTestHost *host = [[AppKitTestHost alloc] init];
        app.delegate = host;
        [app run];
        return 2;
    }
}
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('bundle', type=Path, help='compiled EligoPackageTests.xctest bundle')
    args = parser.parse_args()
    bundle = args.bundle.resolve()
    if not bundle.is_dir():
        parser.error(f'Test bundle directory does not exist: {bundle}')
    platform = Path(subprocess.check_output(['xcrun', '--show-sdk-platform-path'], text=True).strip())
    developer = platform / 'Developer'
    frameworks = developer / 'Library/Frameworks'
    with tempfile.TemporaryDirectory(prefix='eligo-appkit-') as temporary:
        root = Path(temporary)
        source = root / 'AppKitTestHost.m'
        source.write_text(HOST)
        app = root / 'AppKitTestHost.app'
        contents = app / 'Contents'
        binary = contents / 'MacOS/AppKitTestHost'
        binary.parent.mkdir(parents=True)
        (contents / 'Info.plist').write_bytes(plistlib.dumps({
            'CFBundleExecutable': binary.name,
            'CFBundleIdentifier': 'io.github.xwaynedx.eligo.appkittests',
            'CFBundleName': 'Eligo AppKit Tests',
            'CFBundlePackageType': 'APPL',
            'CFBundleVersion': '1',
            'LSUIElement': True,
        }))
        subprocess.run([
            'xcrun', 'clang', '-fobjc-arc', str(source), '-F', str(frameworks),
            '-framework', 'AppKit', '-framework', 'XCTest',
            *[f'-Wl,-rpath,{path}' for path in (
                frameworks, developer / 'Library/PrivateFrameworks', developer / 'usr/lib')],
            '-o', str(binary),
        ], check=True)
        subprocess.run(['codesign', '--sign', '-', str(app)], check=True)
        try:
            for class_name, method_name in TESTS:
                environment = {
                    **os.environ, 'ELIGO_APPKIT_TEST_BUNDLE': str(bundle),
                    'ELIGO_APPKIT_TEST_CLASS': class_name, 'ELIGO_APPKIT_TEST_METHOD': method_name,
                }
                subprocess.run([str(binary)], env=environment, timeout=90, check=True)
        finally:
            lsregister = ('/System/Library/Frameworks/CoreServices.framework/Frameworks/'
                          'LaunchServices.framework/Support/lsregister')
            subprocess.run([lsregister, '-u', str(app)], check=True)


if __name__ == '__main__':
    main()
