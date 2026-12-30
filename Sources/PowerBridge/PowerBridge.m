#import "PowerBridge.h"
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#import <sys/sysctl.h>
#import <IOKit/IOKitLib.h>

// Signatures observed locally, rechecked before every use. No private headers,
// dylib search paths, special entitlements, arbitrary selector or shell input.
@protocol CareClient <NSObject>
- (instancetype)initWithClientName:(NSString *)name;
- (BOOL)isMCLSupported;
- (NSUInteger)isMCLCurrentlyEnabled:(NSError **)error;
- (uint8_t)getMCLLimitWithError:(NSError **)error;
- (NSArray *)availableChargeLimitsWithError:(NSError **)error;
- (BOOL)setMCLLimit:(uint8_t)value error:(NSError **)error;
- (BOOL)temporarilyDisableMCL:(NSError **)error;
@end

static BOOL exact(Class cls, SEL selector, const char *encoding) {
    Method method = class_getInstanceMethod(cls, selector);
    const char *actual = method ? method_getTypeEncoding(method) : NULL;
    return actual && strcmp(actual, encoding) == 0;
}

static BOOL matches(const char *key, const char *expected) {
    char buffer[128] = {0};
    size_t length = sizeof(buffer);
    return sysctlbyname(key, buffer, &length, NULL, 0) == 0 &&
           length == strlen(expected) + 1 && strcmp(buffer, expected) == 0;
}

static BOOL firmwareMatches(void) {
    io_registry_entry_t node = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/chosen");
    if (!node) return NO;
    CFTypeRef value = IORegistryEntryCreateCFProperty(node, CFSTR("system-firmware-version"), NULL, 0);
    IOObjectRelease(node);
    if (!value) return NO;
    const char version[] = "mBoot-20457.61.4";
    BOOL ok = CFGetTypeID(value) == CFDataGetTypeID() &&
              CFDataGetLength(value) >= sizeof(version) &&
              memcmp(CFDataGetBytePtr(value), version, sizeof(version)) == 0;
    CFRelease(value);
    return ok;
}

static id<CareClient> makeClient(void) {
#if defined(__arm64__)
    // Narrow allowlist applies even to callers outside the Swift UI.
    if (!matches("hw.model", "Mac15,6") || !matches("kern.osversion", "26C91") ||
        !matches("machdep.cpu.brand_string", "Apple M3 Pro") || !firmwareMatches()) return nil;
    static void *framework;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        framework = dlopen("/System/Library/PrivateFrameworks/PowerUI.framework/PowerUI",
                           RTLD_LOCAL | RTLD_LAZY);
    });
    if (!framework) return nil;
    Class cls = NSClassFromString(@"PowerUISmartChargeClient");
    if (!cls ||
        !exact(cls, @selector(initWithClientName:), "@24@0:8@16") ||
        !exact(cls, @selector(isMCLSupported), "B16@0:8") ||
        !exact(cls, @selector(isMCLCurrentlyEnabled:), "Q24@0:8^@16") ||
        !exact(cls, @selector(getMCLLimitWithError:), "C24@0:8^@16") ||
        !exact(cls, @selector(availableChargeLimitsWithError:), "@24@0:8^@16")) return nil;
    id<CareClient> client = [(id<CareClient>)[cls alloc] initWithClientName:@"ChargeCare"];
    return object_getClass(client) == cls ? client : nil;
#else
    return nil;
#endif
}

static uint8_t bit(int level) {
    if (level < 80 || level > 100 || level % 5 != 0) return 0;
    return (uint8_t)(1 << ((level - 80) / 5));
}

static CareReading snapshot(id<CareClient> client) {
    CareReading empty = {0};
    if (!client || ![client isMCLSupported]) return empty;
    NSError *error = nil;
    NSArray *available = [client availableChargeLimitsWithError:&error];
    if (error || ![available isKindOfClass:NSArray.class]) return empty;
    uint8_t options = 0;
    uint64_t low = 0, high = 0;
    for (NSNumber *value in available) {
        if (![value isKindOfClass:NSNumber.class] || value.doubleValue != value.intValue) return empty;
        if (CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID() ||
            value.intValue < 0 || value.intValue > 100) return empty;
        int level = value.intValue;
        if (level < 64) low |= UINT64_C(1) << level;
        else high |= UINT64_C(1) << (level - 64);
        options |= bit(level);
    }
    NSUInteger mode = [client isMCLCurrentlyEnabled:&error];
    if (error) return empty;
    uint8_t limit = [client getMCLLimitWithError:&error];
    if (error || !(options & bit(limit))) return empty;
    Class cls = object_getClass(client);
    BOOL writer = exact(cls, @selector(setMCLLimit:error:), "B28@0:8C16^@20") &&
                  exact(cls, @selector(temporarilyDisableMCL:), "B24@0:8^@16");
    return (CareReading){mode, limit, options, writer, true, low, high};
}

CareReading CareRead(void) {
    @autoreleasepool {
        @try { return snapshot(makeClient()); }
        @catch (NSException *exception) { return (CareReading){0}; }
    }
}

int CareChange(CareReading expected, bool temporary, uint8_t daily) {
    @autoreleasepool {
        @try {
            id<CareClient> client = makeClient();
            CareReading live = snapshot(client);
            if (!live.valid || !live.hasWriter || !expected.valid || !expected.hasWriter ||
                live.limit != expected.limit || live.mode != expected.mode ||
                live.choices != expected.choices || live.levelsLow != expected.levelsLow ||
                live.levelsHigh != expected.levelsHigh) return -1;
            NSError *error = nil;
            BOOL normal = live.mode == 1 && live.limit < 100;
            BOOL override = live.mode == 3 && live.limit == 100;
            if (temporary) {
                if (!normal || daily != 0 || !(live.choices & bit(100))) return -1;
                return [client temporarilyDisableMCL:&error] && !error;
            }
            if (!(normal || override) || daily >= 100 || !(live.choices & bit(daily))) return -1;
            return [client setMCLLimit:daily error:&error] && !error;
        } @catch (NSException *exception) {
            return false;
        }
    }
}
