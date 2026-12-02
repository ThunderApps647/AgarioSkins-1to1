#pragma once

#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>

static inline BOOL AgarSwizzleInstance(Class cls, SEL origSel, IMP newImp, IMP *outOrigImp) {
    if (!cls || !origSel || !newImp) return NO;
    Method m = class_getInstanceMethod(cls, origSel);
    if (!m) return NO;
    IMP oldImp = method_getImplementation(m);
    if (outOrigImp) *outOrigImp = oldImp;
    const char *types = method_getTypeEncoding(m);
    if (!class_addMethod(cls, origSel, newImp, types)) {
        method_setImplementation(m, newImp);
    }
    return YES;
}

static inline BOOL AgarSwizzleClass(Class cls, SEL origSel, IMP newImp, IMP *outOrigImp) {
    if (!cls) return NO;
    Class meta = object_getClass((id)cls);
    return AgarSwizzleInstance(meta, origSel, newImp, outOrigImp);
}
