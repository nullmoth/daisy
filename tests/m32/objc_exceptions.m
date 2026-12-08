/* Objective-C exceptions in a rewritten 32-bit Mac program (m32/objc.m, m32/core.c, m32/glue32.s): the program's own
   setjmp-based @try, exceptions Foundation raises, @finally, a @catch that does not match, a throw from a method
   Foundation calls back, and @synchronized. Prints "done: 9 of 9" and exits 0.

   Current Xcode still compiles i386 but has no i386 libraries to link with; a stub libSystem (libSystem.tbd here)
   is enough, since DAISY binds every import by name:
     clang -arch i386 -mmacosx-version-min=10.6 -fobjc-runtime=macosx-fragile-10.6 -fobjc-exceptions -O1 -c objc_exceptions.m
     clang -arch i386 -nostdlib -L. -lSystem -Wl,-undefined,dynamic_lookup -Wl,-e,_main -Wl,-w objc_exceptions.o -o objc_exceptions
     python3 tools/build_m32.py tests/m32/objc_exceptions out && out/program */
#import <Foundation/Foundation.h>
#include <stdio.h>
@interface Thrower : NSObject
- (NSComparisonResult)cmp:(id)o;
@end
@implementation Thrower
- (NSComparisonResult)cmp:(id)o { @throw [NSException exceptionWithName:@"InCallback" reason:@"from a method Foundation called" userInfo:nil]; }
@end
static int inner(void) { @throw [NSException exceptionWithName:@"Deep" reason:@"two calls down" userInfo:nil]; return 0; }
int main(int argc, char **argv) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    int ok = 0;
    @try { @throw [NSException exceptionWithName:@"Simple" reason:@"program throws" userInfo:nil]; }
    @catch (NSException *e) { printf("1 caught %s\n", [[e name] UTF8String]); ok++; }
    @try { [[NSArray array] objectAtIndex:5]; printf("2 NOT THROWN\n"); }
    @catch (NSException *e) { printf("2 caught native %s\n", [[e name] UTF8String]); ok++; }
    @try { @try { inner(); } @finally { printf("3 finally ran\n"); ok++; } }
    @catch (id e) { printf("3 outer caught %s\n", [[e name] UTF8String]); ok++; }
    @try { @try { inner(); } @catch (NSString *s) { printf("4 WRONG CATCH\n"); } }
    @catch (NSException *e) { printf("4 passed outward to %s handler\n", [[e name] UTF8String]); ok++; }
    @try {
        NSArray *a = [NSArray arrayWithObjects:[[Thrower new] autorelease], [[Thrower new] autorelease], nil];
        [a sortedArrayUsingSelector:@selector(cmp:)]; printf("5 NOT THROWN\n");
    } @catch (NSException *e) { printf("5 caught across Foundation %s\n", [[e name] UTF8String]); ok++; }
    NSObject *lock = [[NSObject alloc] init];
    @synchronized (lock) { ok++; printf("6 synchronized\n"); }
    @try { ok++; } @finally { printf("7 finally without throw\n"); ok++; }
    printf("done: %d of 9\n", ok);
    [pool release];
    return ok == 9 ? 0 : 1;
}
