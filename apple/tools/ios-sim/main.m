#import <arpa/inet.h>
#import <stdatomic.h>
// D1V simulator bridge, macOS direct distribution only.
// Xcode owns every device. Keep unstable CoreSimulator APIs outside the GUI process.
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <Accelerate/Accelerate.h>
#import <dlfcn.h>
#import <xpc/xpc.h>

@protocol SimRuntime
+ (id)sharedServiceContextForDeveloperDir:(NSString *)path error:(NSError **)error;
- (id)defaultDeviceSetWithError:(NSError **)error;
- (NSDictionary *)devicesByUDID;
- (id)runtime;
- (NSString *)identifier;
- (NSString *)name;
- (NSUInteger)state;
- (mach_port_t)lookup:(NSString *)name error:(NSError **)error;
- (id)io;
- (NSArray *)ioPorts;
- (id)descriptor;
- (unsigned short)displayClass;
- (id)framebufferSurface;
@end

static id device;
static atomic_bool inputPending, rotated, compactMode, checkingOrientation;
static atomic_int observedRotation;
static dispatch_semaphore_t wake;
static NSString *udid;
static const char *digitizer = "com.apple.coredevice.feature.remote.hid.digitizer";
static xpc_connection_t connectService(const char *name) {
    xpc_endpoint_t (*endpoint)(mach_port_t, uint64_t, uint64_t) = dlsym(RTLD_DEFAULT, "xpc_endpoint_create_mach_port_4sim");
    void (*enable)(xpc_connection_t) = dlsym(RTLD_DEFAULT, "xpc_connection_enable_sim2host_4sim");
    if (!endpoint || !enable) return nil;
    mach_port_t port = [device lookup:@(name) error:NULL];
    if (!port) return nil;
    xpc_endpoint_t ep = endpoint(port,0,0);
    if (!ep) return nil;
    xpc_connection_t connection = xpc_connection_create_from_endpoint(ep);
    if (!connection) return nil;
    enable(connection);
    xpc_connection_set_event_handler(connection, ^(xpc_object_t event) {});
    xpc_connection_resume(connection);
    return connection;
}

static xpc_object_t request(xpc_connection_t conn, xpc_object_t message) {
    if (!conn) return nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block xpc_object_t answer;
    xpc_connection_send_message_with_reply(conn,message,dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^(xpc_object_t value) {
        if (xpc_get_type(value) == XPC_TYPE_DICTIONARY) answer = value;
        dispatch_semaphore_signal(done);
    });
    if (dispatch_semaphore_wait(done,dispatch_time(DISPATCH_TIME_NOW, 2*NSEC_PER_SEC))) return nil;
    return answer;
}

static xpc_object_t envelope(const char *service, const char *type, xpc_object_t payload, bool barrier) {
    xpc_object_t msg = xpc_dictionary_create_empty();
    xpc_dictionary_set_string(msg,"featureIdentifier",service);
    xpc_dictionary_set_string(msg,"messageType",type);
    xpc_dictionary_set_bool(msg,"isBarrier",barrier);
    xpc_dictionary_set_value(msg,"payload",payload);
    return msg;
}

static bool syncInput(xpc_connection_t connection, const char *service) {
    xpc_object_t key = xpc_dictionary_create_empty();
    xpc_dictionary_set_uint64(key,"usageCode",0);
    xpc_dictionary_set_uint64(key,"state",2);
    return request(connection,envelope(service,"IndigoKeyboardButtonEvent",key,true)) != nil;
}

static void contact(xpc_connection_t connection, int phase, double x, double y) {
    xpc_object_t point = xpc_dictionary_create_empty(), payload = xpc_dictionary_create_empty();
    xpc_dictionary_set_double(point,"x",x);
    xpc_dictionary_set_double(point,"y",y);
    xpc_dictionary_set_value(payload,"pointOne",point);
    xpc_dictionary_set_uint64(payload,"edge",0);
    xpc_dictionary_set_uint64(payload,"target",0);
    xpc_dictionary_set_uint64(payload,"eventType",phase);
    xpc_connection_send_message(connection,envelope(digitizer,"IndigoDigitizerEvent",payload,false));
}


static xpc_object_t displayInfo(void) {

    xpc_object_t msg = xpc_dictionary_create_empty(), version = xpc_dictionary_create_empty(), parts = xpc_array_create_empty();
    NSString *v = [[NSBundle bundleWithPath:@"/Library/Developer/PrivateFrameworks/CoreDevice.framework"] objectForInfoDictionaryKey:@"CFBundleVersion"];
    if (!v) return nil;
    for (NSString *part in [v componentsSeparatedByString:@"."]) xpc_array_set_uint64(parts,XPC_ARRAY_APPEND,part.integerValue);
    xpc_dictionary_set_value(version,"components",parts);
    xpc_dictionary_set_int64(version,"originalComponentsCount",xpc_array_get_count(parts));
    xpc_dictionary_set_string(version,"stringValue",v.UTF8String);
    xpc_dictionary_set_string(msg,"CoreDevice.deviceIdentifier",udid.UTF8String);
    xpc_dictionary_set_string(msg,"CoreDevice.invocationIdentifier",NSUUID.UUID.UUIDString.UTF8String);
    xpc_dictionary_set_string(msg,"CoreDevice.actionIdentifier","com.apple.coredevice.action.displayinfo");
    xpc_dictionary_set_value(msg,"CoreDevice.coreDeviceVersion",version);
    xpc_dictionary_set_int64(msg,"CoreDevice.CoreDeviceDDIProtocolVersion",1);
    xpc_dictionary_set_value(msg,"CoreDevice.input",xpc_dictionary_create_empty());
    xpc_connection_t conn = connectService("com.apple.coredevice.feature.getdisplayinfo");
    if (!conn) return nil;
    xpc_object_t reply = request(conn,msg);
    xpc_connection_cancel(conn);
    return reply;
}

// The display service reports clockwise quarter-turns from the native surface.
static int orientation(void) {
    xpc_object_t reply = displayInfo();
    xpc_object_t output = reply ? xpc_dictionary_get_dictionary(reply,"CoreDevice.output") : nil;
    xpc_object_t screens = output ? xpc_dictionary_get_array(output,"displays") : nil;
    if (!screens) return -1;
    for (size_t i = 0; i < xpc_array_get_count(screens); i++) {
        xpc_object_t screen = xpc_array_get_dictionary(screens,i);
        if (!screen || !xpc_dictionary_get_bool(screen,"primary")) continue;
        const char *name = xpc_dictionary_get_string(screen,"currentOrientation");
        if (!name) continue;
        for (int j = 0; j < 4; j++) if ([@(name) isEqualToString:[NSString stringWithFormat:@"rot%d",90*j]]) return j;
    }
    return -1;
}

static bool turn(int rotation) {
    mach_port_t port = [device lookup:@"PurpleWorkspacePort" error:NULL];
    if (!port) return false;
    // SpringBoard workspace orientation notification. Alternate landscape and portrait
    // because most iPhone apps disallow upside-down portrait.
    uint32_t body[27] = {MACH_MSG_TYPE_COPY_SEND,sizeof(body),port,0,0,123,0x20032};
    body[18] = 4;
    body[19] = rotation % 2 ? 1 : 3;
    kern_return_t result = mach_msg((void *)body,MACH_SEND_MSG|MACH_SEND_TIMEOUT,sizeof(body),0,0,500,0);
    mach_port_deallocate(mach_task_self(), port);
    if (result == KERN_SUCCESS) {
        atomic_store(&rotated,true);
        dispatch_semaphore_signal(wake);
    }
    return result == KERN_SUCCESS;
}

static bool performCommand(const char *line) {
    char action[12];
    int expected;
    double x, y, endX, endY;
    int count = sscanf(line,"%11s %d %lf %lf %lf %lf",action,&expected,&x,&y,&endX,&endY);
    if (count < 2 || expected < 0 || expected > 3) return false;
    int current = orientation();
    if (current < 0) return false;
    // A tap made while a rotation is settling belongs to the old frame.
    if (current != expected) { atomic_store(&rotated,true); return true; }
    if (!strcmp(action,"rotate")) return turn(expected);
    atomic_store(&inputPending,true);
    dispatch_semaphore_signal(wake);
    static xpc_connection_t input;
    if (!input) {
        input = connectService(digitizer);
        if (!input || !syncInput(input,digitizer)) return false;
        usleep(80000);
    }
    if (!strcmp(action,"home")) {
        for (int state = 1; state <= 2; state++) {
            xpc_object_t key = xpc_dictionary_create_empty();
            xpc_dictionary_set_uint64(key,"usagePage",12);
            xpc_dictionary_set_uint64(key,"usageCode",64);
            xpc_dictionary_set_uint64(key,"state",state);
            xpc_connection_send_message(input,envelope(digitizer,"IndigoButtonEvent",key,false));
            usleep(50000);
        }
        return true;
    }
    bool swipe = !strcmp(action,"swipe");
    if (swipe ? count != 6 : (count != 4 || strcmp(action,"tap"))) return false;
    if (!swipe) { endX = x; endY = y; }
    if (!isfinite(x+y+endX+endY) || fmin(fmin(x,y),fmin(endX,endY)) < 0 ||
        fmax(fmax(x,y),fmax(endX,endY)) > 1) return false;
    int steps = swipe ? 15 : 1;
    for (int i = 0; i <= steps; i++) {
        double u = x+(endX-x)*i/steps, v = y+(endY-y)*i/steps;
        for (int j = 0; j < expected; j++) { double t = u; u = v; v = 1-t; }
        contact(input,i == 0 ? 0 : i == steps ? 2 : 1,u,v);
        if (i != steps) usleep(swipe ? 14500 : 55000);
    }
    return true;
}

// Read the native BGRA surface once, release its lock before writing to the pipe.
// Frame payload: quarter turns, big-endian width and height, packed BGRA8 pixels.
static void writeFrame(IOSurfaceRef surface, int rotation, bool compact) {
    size_t w = IOSurfaceGetWidth(surface), h = IOSurfaceGetHeight(surface);
    if (!w || !h || IOSurfaceGetPixelFormat(surface) != 'BGRA') exit(8);
    double scale = MIN(1, (compact ? 480.0 : 1440.0) / MAX(w,h));
    size_t width = MAX(1,lround(w*scale)), height = MAX(1,lround(h*scale));
    size_t bytes = width*height*4;
    void *pixels = malloc(bytes);
    if (!pixels || IOSurfaceLock(surface,kIOSurfaceLockReadOnly,NULL)) exit(8);
    vImage_Buffer src = {IOSurfaceGetBaseAddress(surface),h,w,IOSurfaceGetBytesPerRow(surface)};
    vImage_Buffer dst = {pixels,height,width,width*4};
    vImage_Error error = vImageScale_ARGB8888(&src,&dst,NULL,kvImageNoFlags);
    IOSurfaceUnlock(surface,kIOSurfaceLockReadOnly,NULL);
    if (error) exit(8);
    if (rotation) {
        if (rotation % 2) { size_t tmp = width; width = height; height = tmp; }
        void *turned = malloc(bytes);
        vImage_Buffer out = {turned,height,width,width*4};
        Pixel_8888 black = {0,0,0,255};
        if (!turned || vImageRotate90_ARGB8888(&dst,&out,4-rotation,black,kvImageNoFlags)) exit(8);
        free(pixels);
        pixels = turned;
    }
    uint32_t length = htonl((uint32_t)bytes + 5);
    uint16_t size[] = {htons(width),htons(height)};
    fwrite(&length,4,1,stdout);
    fputc(rotation,stdout);
    fwrite(size,2,2,stdout);
    fwrite(pixels,1,bytes,stdout);
    free(pixels);
    if (fflush(stdout)) exit(9);
}

static void streamFrames(id display) {
    int initial = orientation();
    if (initial < 0) exit(6);
    atomic_store(&observedRotation,initial);
    int rotation = -1;
    bool compact = false;
    uint32_t seed = 0, identity = 0;
    double nextCheck = NSProcessInfo.processInfo.systemUptime + 2;
    double burstUntil = 0, pollUntil = 0, activeUntil = 0;
    while (true) @autoreleasepool {
        double now = NSProcessInfo.processInfo.systemUptime;
        if (atomic_exchange(&inputPending,false)) activeUntil = now + 1;
        if (atomic_exchange(&rotated,false)) {
            pollUntil = now + 4;
            burstUntil = now + 0.55;
            nextCheck = 0;
        }
        int previous = rotation;
        rotation = atomic_load(&observedRotation);
        if (previous >= 0 && rotation != previous) {
            pollUntil = 0;
            burstUntil = now + 0.45;
            nextCheck = now + 2;
        }
        // A busy SpringBoard may take several frames to acknowledge the turn.
        // Keep rendering during XPC waits and never queue concurrent probes.
        if (now >= nextCheck && !atomic_exchange(&checkingOrientation,true)) {
            nextCheck = now + (now < pollUntil ? 0.05 : 2);
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
                @autoreleasepool {
                    int value = orientation();
                    if (value >= 0 && atomic_exchange(&observedRotation,value) != value)
                        dispatch_semaphore_signal(wake);
                    atomic_store(&checkingOrientation,false);
                }
            });
        }
        __attribute__((objc_precise_lifetime)) id buffer = [display framebufferSurface];
        IOSurfaceRef surface = (__bridge IOSurfaceRef)buffer;
        if (!surface) exit(7);
        bool small = atomic_load(&compactMode);
        if (small != compact || rotation != previous || identity != IOSurfaceGetID(surface) || seed != IOSurfaceGetSeed(surface)) {
            compact = small;
            identity = IOSurfaceGetID(surface);
            seed = IOSurfaceGetSeed(surface);
            activeUntil = now + 1;
            writeFrame(surface,rotation,compact);
        }
        // Back off on static screens. Input and presentation changes wake us immediately.
        int64_t interval = compact ? 333334 : now < burstUntil ? 33334 : now < activeUntil ? 83334 : 166667;
        int64_t elapsed = (NSProcessInfo.processInfo.systemUptime - now) * 1e6;
        int64_t delay = MAX(1000,interval - elapsed);
        dispatch_semaphore_wait(wake,dispatch_time(DISPATCH_TIME_NOW,delay*NSEC_PER_USEC));
    }
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc != 4) return 2;
        udid = @(argv[1]);
        if (!dlopen("/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator",RTLD_NOW)) return 3;
        Class<SimRuntime> sim = NSClassFromString(@"SimServiceContext");
        id context = [sim sharedServiceContextForDeveloperDir:@(argv[2]) error:NULL];
        id set = [context defaultDeviceSetWithError:NULL];
        // Avoid launching simctl just to rediscover the same device set.
        // Only auto-select a unique booted iOS device. An explicit UDID is binding.
        NSDictionary *devices = [set devicesByUDID];
        bool automatic = [udid isEqualToString:@"auto"];
        for (NSUUID *key in devices) {
            if (!automatic && ![key.UUIDString isEqualToString:udid]) continue;
            id<SimRuntime> candidate = devices[key];
            if (candidate.state != 3 || ![[[candidate runtime] identifier] containsString:@".iOS-"]) continue;
            if (device) return 4;
            device = candidate;
            udid = key.UUIDString;
        }
        if (!device) return 4;
        id display = nil;
        for (id port in [[device io] ioPorts]) {
            id desc = [port descriptor];
            if (![desc conformsToProtocol:NSProtocolFromString(@"SimDisplayIOSurfaceRenderable")]) continue;
            id state = [desc performSelector:@selector(state)];
            if ([state displayClass] == 0) { display = desc; break; }
        }
        if (!display) return 4;
        // A length-prefixed device record precedes the stream of raw frames.
        NSData *info = [NSJSONSerialization dataWithJSONObject:@{@"udid":udid, @"name":[device name], @"state":@"Booted"}
                                                       options:0 error:NULL];
        uint32_t size = htonl((uint32_t)info.length);
        fwrite(&size,4,1,stdout);
        fwrite(info.bytes,1,info.length,stdout);
        fflush(stdout);
        wake = dispatch_semaphore_create(0);
        atomic_store(&compactMode,!strcmp(argv[3],"compact"));
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{ streamFrames(display); });
        char line[160];
        while (fgets(line,sizeof(line),stdin)) @autoreleasepool {
            if (!strcmp(line,"compact\n") || !strcmp(line,"full\n")) {
                atomic_store(&compactMode,line[0] == 'c');
                dispatch_semaphore_signal(wake);
            } else if (!atomic_load(&compactMode) && !performCommand(line)) return 5;
        }
    }
    return 0;
}
