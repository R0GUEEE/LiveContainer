//
//  LCMultitaskXPCService.h
//  LiveContainer
//
//  Created by Duy Tran on 29/4/26.
//

#import <Foundation/Foundation.h>
#import "UIKitPrivate+MultitaskSupport.h"

// Private FrontBoardServices types. Declared here (rather than imported) so the
// plain-C consumers of this header — LiveProcess/LiveProcessHandler.h — can see
// them without pulling in the whole private UIKit surface. The implementation
// resolves them at runtime via PrivClass().
@interface BSServiceConnectionEndpointInjector : NSObject
+ (instancetype)injectorWithConfigurator:(void (^)(id configurator))configurator;
- (void)invalidate;
@end

@protocol LCMultitaskXPCServiceProtocol <NSObject>
- (void)createEndpointInjectorWithSelfToken:(NSString *)selfEnv sourceToken:(NSString *)sourceEnv;
- (void)destroyEndpointInjector;
@end

@interface LCMultitaskXPCServiceHandler : NSObject<LCMultitaskXPCServiceProtocol>
@property(nonatomic) NSXPCConnection *connection;
@property(nonatomic) BSServiceConnectionEndpointInjector *injector;
- (instancetype)initWithConnection:(NSXPCConnection *)connection;
@end

@interface LCMultitaskXPCService : NSObject<NSXPCListenerDelegate>
@property(nonatomic) NSXPCListener *listener;
+ (instancetype)sharedInstance;
@end
