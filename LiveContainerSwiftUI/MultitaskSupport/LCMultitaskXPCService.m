//
//  LCMultitaskXPCService.m
//  LiveContainer
//
//  Created by Duy Tran on 29/4/26
//
//  The endpoint injector drives FrontBoardServices / RunningBoardServices
//  private classes. Their headers were never part of this tree, so the calls go
//  through the runtime and the frontboard namespace the injector expects lives
//  in FBSSystemService — no private framework headers required.
//

#import <Foundation/Foundation.h>
#import "utils.h"
#import <objc/message.h>
#import "LCMultitaskXPCService.h"

static NSString *const kLCEndpointsNamespace = @"com.apple.frontboard.systemappservices";

@implementation LCMultitaskXPCServiceHandler

- (instancetype)initWithConnection:(NSXPCConnection *)connection {
    self = [super init];
    if (self) {
        _connection = connection;
    }
    return self;
}

// LCMultitaskXPCServiceProtocol
- (void)createEndpointInjectorWithSelfToken:(NSString *)selfEnv sourceToken:(NSString *)sourceEnv {
    if (self.injector) {
        return;
    }

    Class injectorClass = PrivClass(BSServiceConnectionEndpointInjector);
    if (!injectorClass) {
        NSLog(@"[LCMultitaskXPCService] BSServiceConnectionEndpointInjector unavailable");
        return;
    }

    __weak typeof(self) weakSelf = self;
    id injector = [injectorClass performSelector:@selector(injectorWithConfigurator:)
                                     withObject:^void (id config) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) {
            return;
        }
        pid_t pid = self.connection.processIdentifier;

        Class targetClass = PrivClass(RBSTarget);
        id target = nil;
        if (targetClass) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
            target = [targetClass performSelector:@selector(targetWithPid:environmentIdentifier:)
                                       withObject:(__bridge id)(void *)(intptr_t)pid
                                       withObject:selfEnv];
#pragma clang diagnostic pop
        }

        Class grantClass = PrivClass(RBSHereditaryGrant);
        id grant = nil;
        if (grantClass) {
            SEL grantSel = NSSelectorFromString(@"grantWithNamespace:sourceEnvironment:attributes:");
            if ([grantClass respondsToSelector:grantSel]) {
                id (*grantFn)(id, SEL, NSString *, NSString *, id) =
                    (id (*)(id, SEL, NSString *, NSString *, id))(void *)objc_msgSend;
                grant = grantFn(grantClass, grantSel, kLCEndpointsNamespace, sourceEnv, nil);
            }
        }

        if (target) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
            [config performSelector:@selector(setTarget:) withObject:target];
#pragma clang diagnostic pop
        }
        if (sourceEnv) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
            [config performSelector:@selector(setInheritingEnvironment:) withObject:sourceEnv];
#pragma clang diagnostic pop
        }
        if (grant) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
            [config performSelector:@selector(setAdditionalAttributes:) withObject:@[grant]];
#pragma clang diagnostic pop
        }
    }];
    self.injector = injector;
}

- (void)destroyEndpointInjector {
    if (!self.injector) {
        return;
    }
    Class injectorClass = [self.injector class];
    SEL invalidate = NSSelectorFromString(@"invalidate");
    if (injectorClass && [self.injector respondsToSelector:invalidate]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
        [self.injector performSelector:invalidate];
#pragma clang diagnostic pop
    }
    self.injector = nil;
}

- (void)dealloc {
    [self destroyEndpointInjector];
}

@end

@implementation LCMultitaskXPCService

+ (instancetype)sharedInstance {
    static LCMultitaskXPCService *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[LCMultitaskXPCService alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _listener = [NSXPCListener anonymousListener];
        _listener.delegate = self;
        [_listener resume];
    }
    return self;
}

- (BOOL)listener:(NSXPCListener *)listener shouldAcceptNewConnection:(NSXPCConnection *)newConnection {
    newConnection.exportedInterface = [NSXPCInterface interfaceWithProtocol:@protocol(LCMultitaskXPCServiceProtocol)];
    newConnection.exportedObject = [[LCMultitaskXPCServiceHandler alloc] initWithConnection:newConnection];
    [newConnection resume];
    return YES;
}

@end
